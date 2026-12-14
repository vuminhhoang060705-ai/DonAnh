import SwiftUI
import Photos

struct Feature: Codable {
    var h: UInt64      // dHash 64 bit
    var s: Double      // độ nét (phương sai Laplacian)
    var b: Double? = nil  // độ sáng trung bình 0...255
}

enum CompressMode { case compress, live }

enum DiskCache {
    static func url(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }
    static func load<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        guard let d = try? Data(contentsOf: url(name)) else { return nil }
        return try? PropertyListDecoder().decode(T.self, from: d)
    }
    static func save<T: Encodable>(_ name: String, _ value: T) {
        let e = PropertyListEncoder()
        e.outputFormat = .binary
        if let d = try? e.encode(value) { try? d.write(to: url(name), options: .atomic) }
    }
}

/// Thống kê tính sẵn mỗi khi danh sách ảnh thay đổi (để giao diện không phải tính lại).
struct LibraryStats {
    struct Stat { var count = 0; var bytes: Int64 = 0 }
    var total = Stat(), photo = Stat(), live = Stat(), screenshot = Stat(), video = Stat()
    var bigVideo = Stat(), shortVideo = Stat(), old = Stat()

    init() {}
    init(_ items: [MediaItem]) {
        let oldDate = Date().addingTimeInterval(-3 * 365 * 86400)
        for m in items {
            total.count += 1; total.bytes += m.size
            if m.isVideo {
                video.count += 1; video.bytes += m.size
                if m.size >= 100_000_000 { bigVideo.count += 1; bigVideo.bytes += m.size }
                if m.duration < 3 { shortVideo.count += 1; shortVideo.bytes += m.size }
            } else if m.isScreenshot {
                screenshot.count += 1; screenshot.bytes += m.size
            } else if m.isLive {
                live.count += 1; live.bytes += m.size
            } else {
                photo.count += 1; photo.bytes += m.size
            }
            if let d = m.date, d < oldDate { old.count += 1; old.bytes += m.size }
        }
    }
}

struct AlbumInfo: Identifiable {
    let id: String
    let title: String
    let ids: Set<String>
    let count: Int
    let bytes: Int64
}

@MainActor
final class PhotoLibrary: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var items: [MediaItem] = [] {
        didSet { stats = LibraryStats(items); version += 1 }
    }
    @Published private(set) var stats = LibraryStats()
    /// Tăng mỗi khi danh sách đổi, để các màn hình biết cần tính lại.
    @Published private(set) var version = 0
    @Published var scanning = false
    @Published var progress: Double = 0
    @Published var scannedOnce = false
    @Published var lastScan: Date?

    @Published var analyzing = false
    @Published var analyzeProgress: Double = 0
    @Published var analyzed = false
    @Published var duplicateGroups: [[MediaItem]] = []
    @Published var similarGroups: [[MediaItem]] = []
    @Published var sharpness: [String: Double] = [:]
    @Published var brightness: [String: Double] = [:]
    @Published var videoDupGroups: [[MediaItem]] = []
    @Published var albums: [AlbumInfo] = []

    /// Tổng dung lượng đã dọn được
    @Published var savedBytes: Int64 = Int64(UserDefaults.standard.integer(forKey: "savedBytes")) {
        didSet { UserDefaults.standard.set(Int(savedBytes), forKey: "savedBytes") }
    }
    @Published var compressMode: CompressMode = .compress

    @Published var tab = 0
    @Published var compressQueue: [MediaItem] = []

    /// Đã từng phân tích → lần sau tự phân tích lại (nhanh vì có bộ nhớ đệm).
    private var analyzedOnce: Bool {
        get { UserDefaults.standard.bool(forKey: "analyzedOnce") }
        set { UserDefaults.standard.set(newValue, forKey: "analyzedOnce") }
    }
    private var observing = false
    private var rescanPending = false
    private var rescanTask: Task<Void, Never>?
    private var featureByID: [String: Feature] = [:]

    var hasAccess: Bool { status == .authorized || status == .limited }

    override init() {
        super.init()
        if hasAccess { startObserving() }
    }

    func requestAccess() async {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        status = s
        if hasAccess {
            startObserving()
            await scan()
        }
    }

    /// Gọi khi app quay lại: người dùng có thể vừa đổi quyền truy cập Ảnh trong Cài đặt.
    func refreshStatus() {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard s != status else { return }
        status = s
        if hasAccess {
            startObserving()
            Task { await scan() }
        } else {
            items = []
        }
    }

    private func startObserving() {
        guard !observing else { return }
        observing = true
        PHPhotoLibrary.shared().register(self)
    }

    /// Thư viện ảnh thay đổi (chụp ảnh mới, xoá, lưu bản nén…) → tự quét lại sau 1 giây.
    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in self.scheduleRescan() }
    }

    private func scheduleRescan() {
        rescanTask?.cancel()
        rescanTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.scan()
        }
    }

    nonisolated static func sizeOf(_ a: PHAsset) -> Int64 {
        var size: Int64 = 0
        for r in PHAssetResource.assetResources(for: a) {
            if let v = r.value(forKey: "fileSize") as? CLong { size += Int64(v) }
        }
        return size
    }

    // MARK: Quét dung lượng

    func scan() async {
        guard hasAccess else { return }
        if scanning || analyzing { rescanPending = true; return }
        scanning = true
        progress = 0
        let result: [MediaItem] = await Task.detached(priority: .userInitiated) { [weak self] in
            let cache = DiskCache.load("sizes.plist", [String: Int64].self) ?? [:]
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.predicate = NSPredicate(format: "mediaType == %d || mediaType == %d",
                                         PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
            let fetch = PHAsset.fetchAssets(with: opts)
            var assets: [PHAsset] = []
            assets.reserveCapacity(fetch.count)
            fetch.enumerateObjects { a, _, _ in assets.append(a) }
            let all = assets
            let n = all.count
            let keys = all.map { MediaItem.cacheKey($0) }

            // Lấy dung lượng đã nhớ, chỉ tính lại ảnh mới/đã sửa
            var sizes = [Int64](repeating: -1, count: n)
            var missing: [Int] = []
            for i in 0..<n {
                if let c = cache[keys[i]] { sizes[i] = c } else { missing.append(i) }
            }
            // Tính song song trên nhiều nhân CPU
            let chunk = 500
            var done = 0
            var start = 0
            while start < missing.count {
                let slice = Array(missing[start..<min(start + chunk, missing.count)])
                sizes.withUnsafeMutableBufferPointer { buf in
                    DispatchQueue.concurrentPerform(iterations: slice.count) { j in
                        let i = slice[j]
                        buf[i] = PhotoLibrary.sizeOf(all[i])
                    }
                }
                done += slice.count
                start += chunk
                let p = Double(done) / Double(max(missing.count, 1))
                await MainActor.run { self?.progress = p }
            }
            if !missing.isEmpty || cache.count != n {
                var newCache: [String: Int64] = [:]
                newCache.reserveCapacity(n)
                for i in 0..<n { newCache[keys[i]] = sizes[i] }
                DiskCache.save("sizes.plist", newCache)
            }
            return (0..<n).map { MediaItem(asset: all[$0], size: max(0, sizes[$0])) }
        }.value
        items = result
        let ids = Set(result.map(\.id))
        compressQueue.removeAll { !ids.contains($0.id) }
        scanning = false
        scannedOnce = true
        lastScan = Date()
        progress = 1
        videoDupGroups = Analyzer.videoDuplicates(result)
        await loadAlbums()

        if analyzedOnce {
            await analyze()
        }
        if rescanPending {
            rescanPending = false
            await scan()
        }
    }

    // MARK: Phân tích ảnh trùng / mờ / tối

    func analyze() async {
        guard !analyzing else { return }
        if items.isEmpty { await scan() }
        analyzing = true
        analyzeProgress = 0
        let photos = items.filter { !$0.isVideo }
        let feats: [String: Feature] = await Task.detached(priority: .userInitiated) { [weak self] in
            let cache = DiskCache.load("features.plist", [String: Feature].self) ?? [:]
            let n = photos.count
            var result = [Feature?](repeating: nil, count: n)
            var missing: [Int] = []
            for i in 0..<n {
                if let f = cache[photos[i].key], f.b != nil { result[i] = f } else { missing.append(i) }
            }
            let mgr = PHImageManager.default()
            let chunk = 120
            var done = 0
            var start = 0
            while start < missing.count {
                let slice = Array(missing[start..<min(start + chunk, missing.count)])
                result.withUnsafeMutableBufferPointer { buf in
                    DispatchQueue.concurrentPerform(iterations: slice.count) { j in
                        let i = slice[j]
                        autoreleasepool {
                            let o = PHImageRequestOptions()
                            o.isSynchronous = true
                            o.deliveryMode = .highQualityFormat
                            o.resizeMode = .fast
                            o.isNetworkAccessAllowed = false
                            var img: UIImage?
                            mgr.requestImage(for: photos[i].asset, targetSize: CGSize(width: 256, height: 256),
                                             contentMode: .aspectFit, options: o) { im, _ in img = im }
                            if let cg = img?.cgImage { buf[i] = Analyzer.features(cg) }
                        }
                    }
                }
                done += slice.count
                start += chunk
                let p = Double(done) / Double(max(missing.count, 1))
                await MainActor.run { self?.analyzeProgress = p }
            }
            var out: [String: Feature] = [:]
            out.reserveCapacity(n)
            for i in 0..<n { if let f = result[i] { out[photos[i].key] = f } }
            if !missing.isEmpty || cache.count != out.count { DiskCache.save("features.plist", out) }
            return out
        }.value
        var sharp: [String: Double] = [:]
        var bright: [String: Double] = [:]
        var byID: [String: Feature] = [:]
        for it in photos {
            if let f = feats[it.key] {
                byID[it.id] = f
                sharp[it.id] = f.s
                bright[it.id] = f.b ?? 128
            }
        }
        featureByID = byID
        sharpness = sharp
        brightness = bright
        await regroup()
        analyzing = false
        analyzed = true
        analyzedOnce = true
        analyzeProgress = 1
        if rescanPending {
            rescanPending = false
            await scan()
        }
    }

    // MARK: Album (Zalo, Messenger, Instagram…)

    func loadAlbums() async {
        let sizeByID = Dictionary(items.map { ($0.id, $0.size) }, uniquingKeysWith: { a, _ in a })
        let list: [AlbumInfo] = await Task.detached(priority: .utility) {
            var out: [AlbumInfo] = []
            let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            cols.enumerateObjects { col, _, _ in
                let assets = PHAsset.fetchAssets(in: col, options: nil)
                guard assets.count > 0 else { return }
                var ids = Set<String>()
                var bytes: Int64 = 0
                assets.enumerateObjects { a, _, _ in
                    ids.insert(a.localIdentifier)
                    bytes += sizeByID[a.localIdentifier] ?? 0
                }
                out.append(AlbumInfo(id: col.localIdentifier, title: col.localizedTitle ?? "Album",
                                     ids: ids, count: ids.count, bytes: bytes))
            }
            return out.sorted { $0.bytes > $1.bytes }
        }.value
        albums = list
    }

    func resetAnalysis() {
        analyzedOnce = false
        analyzed = false
        featureByID = [:]
        duplicateGroups = []
        similarGroups = []
        sharpness = [:]
        brightness = [:]
    }

    func regroup() async {
        let photos = items.filter { !$0.isVideo && featureByID[$0.id] != nil }
        let fmap = featureByID
        let (dups, sims) = await Task.detached(priority: .userInitiated) {
            Analyzer.group(photos, fmap)
        }.value
        duplicateGroups = dups
        similarGroups = sims
    }

    // MARK: Xoá

    @discardableResult
    func delete(_ del: [MediaItem], countSaved: Bool = true) async -> Bool {
        guard !del.isEmpty else { return false }
        let assets = del.map { $0.asset }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
        } catch {
            return false
        }
        let ids = Set(del.map(\.id))
        if countSaved { savedBytes += del.reduce(0) { $0 + $1.size } }
        items.removeAll { ids.contains($0.id) }
        compressQueue.removeAll { ids.contains($0.id) }
        duplicateGroups = duplicateGroups.map { $0.filter { !ids.contains($0.id) } }.filter { $0.count > 1 }
        similarGroups = similarGroups.map { $0.filter { !ids.contains($0.id) } }.filter { $0.count > 1 }
        videoDupGroups = videoDupGroups.map { $0.filter { !ids.contains($0.id) } }.filter { $0.count > 1 }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        for id in ids {
            sharpness.removeValue(forKey: id)
            brightness.removeValue(forKey: id)
            featureByID.removeValue(forKey: id)
        }
        return true
    }
}

enum Analyzer {
    static func gray(_ cg: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: w * h)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }

    static func features(_ cg: CGImage) -> Feature? {
        guard let s = gray(cg, 9, 8) else { return nil }
        var hash: UInt64 = 0
        for y in 0..<8 {
            for x in 0..<8 {
                hash <<= 1
                if s[y * 9 + x] > s[y * 9 + x + 1] { hash |= 1 }
            }
        }
        let longest = max(cg.width, cg.height)
        guard longest > 0 else { return nil }
        let scale = 192.0 / Double(longest)
        let w = max(16, Int(Double(cg.width) * scale))
        let h = max(16, Int(Double(cg.height) * scale))
        guard let g = gray(cg, w, h) else { return Feature(h: hash, s: 1000, b: 128) }
        var total = 0.0
        for v in g { total += Double(v) }
        let bright = total / Double(max(g.count, 1))
        var sum = 0.0, sum2 = 0.0, n = 0.0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let l = Double(g[i - 1]) + Double(g[i + 1]) + Double(g[i - w]) + Double(g[i + w]) - 4 * Double(g[i])
                sum += l; sum2 += l * l; n += 1
            }
        }
        let mean = sum / max(n, 1)
        let variance = sum2 / max(n, 1) - mean * mean
        return Feature(h: hash, s: variance, b: bright)
    }

    /// Trả về (nhóm trùng lặp, nhóm giống nhau). Ảnh tốt nhất đứng đầu mỗi nhóm.
    static func group(_ photos: [MediaItem], _ f: [String: Feature]) -> ([[MediaItem]], [[MediaItem]]) {
        let n = photos.count
        let hashes = photos.map { f[$0.id]?.h ?? 0 }
        let land = photos.map { $0.landscape }

        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func union(_ a: Int, _ b: Int) { let ra = find(a), rb = find(b); if ra != rb { parent[rb] = ra } }

        // Trùng lặp: khác nhau tối đa 3 bit. Chia mã 64 bit thành 4 khúc 16 bit:
        // hai ảnh khác ≤ 3 bit chắc chắn trùng nhau ít nhất 1 khúc → chỉ so trong cùng khúc.
        for block in 0..<4 {
            var bk: [UInt16: [Int]] = [:]
            for i in 0..<n {
                bk[UInt16(truncatingIfNeeded: hashes[i] >> UInt64(16 * block)), default: []].append(i)
            }
            for (_, idx) in bk where idx.count > 1 {
                for x in 0..<(idx.count - 1) {
                    let i = idx[x], hi = hashes[i], li = land[i]
                    for y in (x + 1)..<idx.count {
                        let j = idx[y]
                        if land[j] == li && (hi ^ hashes[j]).nonzeroBitCount <= 3 { union(i, j) }
                    }
                }
            }
        }
        var buckets: [Int: [Int]] = [:]
        for i in 0..<n { buckets[find(i), default: []].append(i) }
        var inDup = Set<Int>()
        var dups: [[MediaItem]] = []
        for (_, idx) in buckets where idx.count > 1 {
            idx.forEach { inDup.insert($0) }
            dups.append(sortBest(idx.map { photos[$0] }, f))
        }

        // Giống nhau: chụp liên tiếp trong vòng 3 phút và khá giống
        parent = Array(0..<n)
        let order = (0..<n).sorted {
            (photos[$0].date ?? .distantPast) < (photos[$1].date ?? .distantPast)
        }
        for a in 0..<order.count {
            let i = order[a]
            if inDup.contains(i) { continue }
            guard let di = photos[i].date else { continue }
            var b = a + 1
            while b < order.count {
                let j = order[b]
                guard let dj = photos[j].date, dj.timeIntervalSince(di) <= 180 else { break }
                if !inDup.contains(j) && land[i] == land[j] && (hashes[i] ^ hashes[j]).nonzeroBitCount <= 12 {
                    union(i, j)
                }
                b += 1
            }
        }
        buckets = [:]
        for i in 0..<n where !inDup.contains(i) { buckets[find(i), default: []].append(i) }
        var sims: [[MediaItem]] = []
        for (_, idx) in buckets where idx.count > 1 {
            sims.append(sortBest(idx.map { photos[$0] }, f))
        }

        func waste(_ g: [MediaItem]) -> Int64 { g.dropFirst().reduce(0) { $0 + $1.size } }
        dups.sort { waste($0) > waste($1) }
        sims.sort { ($0.first?.date ?? .distantPast) > ($1.first?.date ?? .distantPast) }
        return (dups, sims)
    }

    /// Video trùng: cùng độ phân giải, cùng thời lượng và dung lượng gần như bằng nhau.
    static func videoDuplicates(_ items: [MediaItem]) -> [[MediaItem]] {
        let videos = items.filter { $0.isVideo && $0.size > 0 }
        let byShape = Dictionary(grouping: videos) { v in
            "\(v.asset.pixelWidth)x\(v.asset.pixelHeight)|\(Int(v.duration.rounded()))"
        }
        var groups: [[MediaItem]] = []
        for (_, list) in byShape where list.count > 1 {
            let sorted = list.sorted { $0.size < $1.size }
            var cur: [MediaItem] = [sorted[0]]
            for v in sorted.dropFirst() {
                if let last = cur.last, Double(v.size - last.size) <= Double(last.size) * 0.02 {
                    cur.append(v)
                } else {
                    if cur.count > 1 { groups.append(cur) }
                    cur = [v]
                }
            }
            if cur.count > 1 { groups.append(cur) }
        }
        let best = groups.map { g in
            g.sorted { a, b in
                if a.asset.isFavorite != b.asset.isFavorite { return a.asset.isFavorite }
                return (a.date ?? .distantFuture) < (b.date ?? .distantFuture)
            }
        }
        func waste(_ g: [MediaItem]) -> Int64 { g.dropFirst().reduce(0) { $0 + $1.size } }
        return best.sorted { waste($0) > waste($1) }
    }

    static func sortBest(_ g: [MediaItem], _ f: [String: Feature]) -> [MediaItem] {
        g.sorted { a, b in
            if a.asset.isFavorite != b.asset.isFavorite { return a.asset.isFavorite }
            if a.pixels != b.pixels { return a.pixels > b.pixels }
            let sa = f[a.id]?.s ?? 0, sb = f[b.id]?.s ?? 0
            if abs(sa - sb) > 1 { return sa > sb }
            return a.size > b.size
        }
    }
}
