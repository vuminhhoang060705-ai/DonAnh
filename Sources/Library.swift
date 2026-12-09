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

@MainActor
final class PhotoLibrary: ObservableObject {
    @Published var status: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var items: [MediaItem] = []
    @Published var scanning = false
    @Published var progress: Double = 0
    @Published var scannedOnce = false

    @Published var analyzing = false
    @Published var analyzeProgress: Double = 0
    @Published var analyzed = false
    @Published var duplicateGroups: [[MediaItem]] = []
    @Published var similarGroups: [[MediaItem]] = []
    @Published var sharpness: [String: Double] = [:]
    @Published var brightness: [String: Double] = [:]

    /// Thùng rác trong app (chờ xoá thật)
    @Published var pending: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "pending") ?? []) {
        didSet { UserDefaults.standard.set(Array(pending), forKey: "pending") }
    }
    /// Ảnh đã chọn "Giữ" khi lướt dọn
    @Published var kept: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "kept") ?? []) {
        didSet { UserDefaults.standard.set(Array(kept), forKey: "kept") }
    }
    /// Tổng dung lượng đã dọn được
    @Published var savedBytes: Int64 = Int64(UserDefaults.standard.integer(forKey: "savedBytes")) {
        didSet { UserDefaults.standard.set(Int(savedBytes), forKey: "savedBytes") }
    }
    @Published var compressMode: CompressMode = .compress

    var pendingItems: [MediaItem] { items.filter { pending.contains($0.id) } }

    @Published var tab = 0
    @Published var compressQueue: [MediaItem] = []

    var hasAccess: Bool { status == .authorized || status == .limited }

    func requestAccess() async {
        let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        status = s
        if hasAccess { await scan() }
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
        guard hasAccess, !scanning else { return }
        scanning = true
        progress = 0
        let result: [MediaItem] = await Task.detached(priority: .userInitiated) { [weak self] in
            var cache = DiskCache.load("sizes.plist", [String: Int64].self) ?? [:]
            var newCache: [String: Int64] = [:]
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let fetch = PHAsset.fetchAssets(with: opts)
            let n = fetch.count
            var out: [MediaItem] = []
            out.reserveCapacity(n)
            for i in 0..<n {
                let a = fetch.object(at: i)
                if a.mediaType != .image && a.mediaType != .video { continue }
                let key = a.localIdentifier + "|" + String(Int(a.modificationDate?.timeIntervalSince1970 ?? 0))
                let size: Int64
                if let c = cache[key] { size = c } else { size = PhotoLibrary.sizeOf(a) }
                newCache[key] = size
                out.append(MediaItem(asset: a, size: size))
                if i % 250 == 0 {
                    let p = Double(i) / Double(max(n, 1))
                    await MainActor.run { self?.progress = p }
                }
            }
            cache = newCache
            DiskCache.save("sizes.plist", cache)
            return out
        }.value
        items = result
        if !result.isEmpty && status == .authorized {
            let ids = Set(result.map(\.id))
            let p = pending.intersection(ids)
            if p.count != pending.count { pending = p }
            let k = kept.intersection(ids)
            if k.count != kept.count { kept = k }
        }
        scanning = false
        scannedOnce = true
        progress = 1
        if analyzed { await regroup() }
    }

    // MARK: Phân tích ảnh trùng / mờ

    func analyze() async {
        guard !analyzing else { return }
        if items.isEmpty { await scan() }
        analyzing = true
        analyzeProgress = 0
        let photos = items.filter { !$0.isVideo }
        let feats: [String: Feature] = await Task.detached(priority: .userInitiated) { [weak self] in
            let cache = DiskCache.load("features.plist", [String: Feature].self) ?? [:]
            var out: [String: Feature] = [:]
            let mgr = PHImageManager.default()
            let o = PHImageRequestOptions()
            o.isSynchronous = true
            o.deliveryMode = .highQualityFormat
            o.resizeMode = .fast
            o.isNetworkAccessAllowed = false
            let n = photos.count
            for (i, it) in photos.enumerated() {
                let key = it.id + "|" + String(Int(it.asset.modificationDate?.timeIntervalSince1970 ?? 0))
                if let f = cache[key], f.b != nil {
                    out[key] = f
                } else {
                    autoreleasepool {
                        var img: UIImage?
                        mgr.requestImage(for: it.asset, targetSize: CGSize(width: 256, height: 256),
                                         contentMode: .aspectFit, options: o) { im, _ in img = im }
                        if let cg = img?.cgImage, let f = Analyzer.features(cg) { out[key] = f }
                    }
                }
                if i % 50 == 0 {
                    let p = Double(i) / Double(max(n, 1))
                    await MainActor.run { self?.analyzeProgress = p }
                }
            }
            DiskCache.save("features.plist", out)
            return out
        }.value
        var hashes: [String: Double] = [:]
        var bright: [String: Double] = [:]
        featureByID = [:]
        for it in photos {
            let key = it.id + "|" + String(Int(it.asset.modificationDate?.timeIntervalSince1970 ?? 0))
            if let f = feats[key] {
                featureByID[it.id] = f
                hashes[it.id] = f.s
                bright[it.id] = f.b ?? 128
            }
        }
        sharpness = hashes
        brightness = bright
        await regroup()
        analyzing = false
        analyzed = true
        analyzeProgress = 1
    }

    private var featureByID: [String: Feature] = [:]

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
        pending.subtract(ids)
        kept.subtract(ids)
        items.removeAll { ids.contains($0.id) }
        compressQueue.removeAll { ids.contains($0.id) }
        duplicateGroups = duplicateGroups.map { $0.filter { !ids.contains($0.id) } }.filter { $0.count > 1 }
        similarGroups = similarGroups.map { $0.filter { !ids.contains($0.id) } }.filter { $0.count > 1 }
        for id in ids {
            sharpness.removeValue(forKey: id)
            brightness.removeValue(forKey: id)
            featureByID.removeValue(forKey: id)
        }
        return true
    }

    // MARK: Thống kê

    struct Stat { var count = 0; var bytes: Int64 = 0 }

    var total: Stat { items.reduce(into: Stat()) { $0.count += 1; $0.bytes += $1.size } }
    func stat(_ f: (MediaItem) -> Bool) -> Stat {
        items.reduce(into: Stat()) { if f($1) { $0.count += 1; $0.bytes += $1.size } }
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
        let land = photos.map { $0.asset.pixelWidth >= $0.asset.pixelHeight }

        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }
            return x
        }
        func union(_ a: Int, _ b: Int) { let ra = find(a), rb = find(b); if ra != rb { parent[rb] = ra } }

        // Trùng lặp: gần như giống hệt, so trên toàn thư viện
        if n > 1 {
            for i in 0..<(n - 1) {
                let hi = hashes[i], li = land[i]
                for j in (i + 1)..<n where land[j] == li {
                    if (hi ^ hashes[j]).nonzeroBitCount <= 3 { union(i, j) }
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
            (photos[$0].asset.creationDate ?? .distantPast) < (photos[$1].asset.creationDate ?? .distantPast)
        }
        for a in 0..<order.count {
            let i = order[a]
            if inDup.contains(i) { continue }
            guard let di = photos[i].asset.creationDate else { continue }
            var b = a + 1
            while b < order.count {
                let j = order[b]
                guard let dj = photos[j].asset.creationDate, dj.timeIntervalSince(di) <= 180 else { break }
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
        sims.sort { ($0.first?.asset.creationDate ?? .distantPast) > ($1.first?.asset.creationDate ?? .distantPast) }
        return (dups, sims)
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
