import SwiftUI
import Photos
import PhotosUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum Compressor {
    static func tempURL(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    static func imageData(_ asset: PHAsset) async -> Data? {
        await withCheckedContinuation { (c: CheckedContinuation<Data?, Never>) in
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            o.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: o) { data, _, _, _ in
                c.resume(returning: data)
            }
        }
    }

    /// Nén ảnh, trả về file tạm. maxSide = 0 nghĩa là giữ nguyên kích thước.
    static func compressImage(_ data: Data, quality: Double, maxSide: Int, heic: Bool) -> URL? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var meta = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        let w = meta[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = meta[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(w, h, 1)
        let target = maxSide > 0 ? min(maxSide, longest) : longest
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: target
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }

        let type: UTType = heic ? .heic : .jpeg
        let url = tempURL(heic ? "heic" : "jpg")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return nil }

        // Giữ EXIF, GPS... nhưng ảnh đã xoay đúng chiều nên đặt lại hướng = 1
        meta.removeValue(forKey: kCGImagePropertyPixelWidth)
        meta.removeValue(forKey: kCGImagePropertyPixelHeight)
        meta[kCGImagePropertyOrientation] = 1
        if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            meta[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = meta[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = cg.width
            exif[kCGImagePropertyExifPixelYDimension] = cg.height
            meta[kCGImagePropertyExifDictionary] = exif
        }
        meta[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(dest, cg, meta as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return url
    }

    static func avAsset(_ asset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { (c: CheckedContinuation<AVAsset?, Never>) in
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            o.version = .current
            PHImageManager.default().requestAVAsset(forVideo: asset, options: o) { av, _, _ in
                c.resume(returning: av)
            }
        }
    }

    static func compressVideo(_ av: AVAsset, preset: String, progress: @escaping (Double) -> Void) async -> URL? {
        guard let s = AVAssetExportSession(asset: av, presetName: preset) else { return nil }
        let useMP4 = s.supportedFileTypes.contains(.mp4)
        let url = tempURL(useMP4 ? "mp4" : "mov")
        s.outputURL = url
        s.outputFileType = useMP4 ? .mp4 : .mov
        s.shouldOptimizeForNetworkUse = true
        let ticker = Task {
            while !Task.isCancelled {
                progress(Double(s.progress))
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            s.exportAsynchronously { c.resume() }
        }
        ticker.cancel()
        return s.status == .completed ? url : nil
    }

    static func save(_ url: URL, isVideo: Bool, like original: PHAsset) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            let o = PHAssetResourceCreationOptions()
            o.shouldMoveFile = true
            req.addResource(with: isVideo ? .video : .photo, fileURL: url, options: o)
            req.creationDate = original.creationDate
            req.location = original.location
            req.isFavorite = original.isFavorite
        }
    }
}

struct CompressResult: Identifiable {
    enum Outcome { case saved, skipped, failed }
    let id: String
    let asset: PHAsset
    let before: Int64
    let after: Int64
    let state: Outcome
}

enum MaxSide: Int, CaseIterable, Identifiable {
    case original = 0, s4032 = 4032, s3000 = 3000, s2048 = 2048, s1600 = 1600, s1080 = 1080
    var id: Int { rawValue }
    var label: String { self == .original ? "Giữ nguyên" : "\(rawValue) px" }
}

enum VideoPreset: String, CaseIterable, Identifiable {
    case hevc1080 = "AVAssetExportPresetHEVC1920x1080"
    case p1080 = "AVAssetExportPreset1920x1080"
    case p720 = "AVAssetExportPreset1280x720"
    case p540 = "AVAssetExportPreset960x540"
    case medium = "AVAssetExportPresetMediumQuality"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .hevc1080: return "1080p HEVC (đẹp, nhỏ)"
        case .p1080: return "1080p H.264"
        case .p720: return "720p"
        case .p540: return "540p"
        case .medium: return "Chất lượng trung bình (nhỏ nhất)"
        }
    }
}

@MainActor
final class CompressModel: ObservableObject {
    @Published var running = false
    @Published var current = 0
    @Published var total = 0
    @Published var itemProgress: Double = 0
    @Published var results: [CompressResult] = []
    @Published var message: String?

    func run(_ items: [MediaItem], quality: Double, maxSide: Int, heic: Bool, preset: String,
             deleteOriginals: Bool, lib: PhotoLibrary) async {
        guard !running, !items.isEmpty else { return }
        running = true
        results = []
        message = nil
        total = items.count
        UIApplication.shared.isIdleTimerDisabled = true
        var toDelete: [MediaItem] = []

        for (i, it) in items.enumerated() {
            current = i + 1
            itemProgress = 0
            let before = it.size > 0 ? it.size : PhotoLibrary.sizeOf(it.asset)
            var out: URL?
            if it.isVideo {
                if let av = await Compressor.avAsset(it.asset) {
                    out = await Compressor.compressVideo(av, preset: preset) { p in
                        Task { @MainActor in self.itemProgress = p }
                    }
                }
            } else if let data = await Compressor.imageData(it.asset) {
                out = await Task.detached(priority: .userInitiated) {
                    Compressor.compressImage(data, quality: quality, maxSide: maxSide, heic: heic)
                }.value
            }
            guard let url = out else {
                results.append(CompressResult(id: it.id, asset: it.asset, before: before, after: 0, state: .failed))
                continue
            }
            let after = Compressor.fileSize(url)
            if after == 0 || Double(after) >= Double(before) * 0.95 {
                try? FileManager.default.removeItem(at: url)
                results.append(CompressResult(id: it.id, asset: it.asset, before: before, after: after, state: .skipped))
                continue
            }
            do {
                try await Compressor.save(url, isVideo: it.isVideo, like: it.asset)
                results.append(CompressResult(id: it.id, asset: it.asset, before: before, after: after, state: .saved))
                toDelete.append(it)
            } catch {
                try? FileManager.default.removeItem(at: url)
                results.append(CompressResult(id: it.id, asset: it.asset, before: before, after: after, state: .failed))
            }
        }
        itemProgress = 1

        let saved = results.filter { $0.state == .saved }
        let gain = saved.reduce(Int64(0)) { $0 + $1.before - $1.after }
        if saved.isEmpty {
            message = "Không có mục nào nhỏ hơn sau khi nén, bản gốc được giữ nguyên."
        } else if deleteOriginals {
            let ok = await lib.delete(toDelete)
            message = ok
                ? "Đã nén \(saved.count) mục và xoá bản gốc, tiết kiệm \(fmtSize(gain))."
                : "Đã lưu \(saved.count) bản nén (tiết kiệm \(fmtSize(gain)) nếu xoá bản gốc). Bản gốc chưa bị xoá."
        } else {
            message = "Đã lưu \(saved.count) bản nén vào thư viện. Xoá bản gốc sẽ tiết kiệm \(fmtSize(gain))."
        }
        lib.compressQueue = []
        UIApplication.shared.isIdleTimerDisabled = false
        running = false
        await lib.scan()
    }
}

struct CompressView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @StateObject private var model = CompressModel()
    @State private var picks: [PhotosPickerItem] = []
    @AppStorage("quality") private var quality = 0.7
    @AppStorage("maxSide") private var maxSide = MaxSide.s3000.rawValue
    @AppStorage("heic") private var heic = true
    @AppStorage("preset") private var preset = VideoPreset.hevc1080.rawValue
    @AppStorage("deleteOriginals") private var deleteOriginals = true

    var queue: [MediaItem] { lib.compressQueue }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    let photos = queue.filter { !$0.isVideo }.count
                    let videos = queue.count - photos
                    HStack {
                        VStack(alignment: .leading) {
                            Text(queue.isEmpty ? "Chưa chọn mục nào" : "\(photos) ảnh · \(videos) video").font(.headline)
                            if !queue.isEmpty {
                                Text("Tổng \(fmtSize(queue.reduce(0) { $0 + $1.size }))").font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        if !queue.isEmpty {
                            Button("Xoá danh sách") { lib.compressQueue = [] }.font(.caption)
                        }
                    }
                    if !queue.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(queue) { it in
                                    ZStack(alignment: .bottom) {
                                        Thumb(asset: it.asset, side: 64)
                                        Text(fmtSize(it.size)).font(.system(size: 9, weight: .semibold)).foregroundColor(.white)
                                            .padding(.horizontal, 3).background(Color.black.opacity(0.55), in: Capsule()).padding(.bottom, 3)
                                    }
                                }
                            }
                        }
                    }
                    PhotosPicker(selection: $picks, matching: .any(of: [.images, .videos]), photoLibrary: .shared()) {
                        Label("Chọn ảnh/video từ thư viện", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        lib.compressQueue = Array(lib.items.filter { !$0.isVideo }.sorted { $0.size > $1.size }.prefix(30))
                    } label: {
                        Label("Lấy 30 ảnh nặng nhất", systemImage: "photo")
                    }
                    Button {
                        lib.compressQueue = Array(lib.items.filter { $0.isVideo }.sorted { $0.size > $1.size }.prefix(10))
                    } label: {
                        Label("Lấy 10 video nặng nhất", systemImage: "video")
                    }
                } header: {
                    Text("Cần nén")
                }

                Section {
                    VStack(alignment: .leading) {
                        HStack { Text("Chất lượng"); Spacer(); Text("\(Int(quality * 100))%").foregroundColor(.secondary) }
                        Slider(value: $quality, in: 0.3...0.95, step: 0.05)
                    }
                    Picker("Cạnh dài tối đa", selection: $maxSide) {
                        ForEach(MaxSide.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Định dạng", selection: $heic) {
                        Text("HEIC (nhỏ hơn)").tag(true)
                        Text("JPEG (dễ chia sẻ)").tag(false)
                    }
                } header: {
                    Text("Ảnh")
                } footer: {
                    Text("Gợi ý: 70% + 3000 px + HEIC thường giảm 60–85% dung lượng mà nhìn bằng mắt gần như không khác. Ngày chụp, vị trí và thông tin máy ảnh được giữ lại.")
                }

                Section {
                    Picker("Chất lượng video", selection: $preset) {
                        ForEach(VideoPreset.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                } header: {
                    Text("Video")
                } footer: {
                    Text("Video 4K hoặc 1080p 60fps thường giảm được 50–80% khi nén về 1080p HEVC.")
                }

                Section {
                    Toggle("Xoá bản gốc sau khi nén", isOn: $deleteOriginals)
                } footer: {
                    Text("iPhone sẽ hỏi lại trước khi xoá. Mục nào nén xong mà không nhỏ hơn thì giữ nguyên bản gốc.")
                }

                Section {
                    if model.running {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Đang nén \(model.current)/\(model.total)…").font(.subheadline)
                            ProgressView(value: (Double(model.current - 1) + model.itemProgress) / Double(max(model.total, 1)))
                            Text("Giữ app mở trong lúc nén.").font(.caption).foregroundColor(.secondary)
                        }
                    } else {
                        Button {
                            let items = queue
                            Task {
                                await model.run(items, quality: quality, maxSide: maxSide, heic: heic, preset: preset,
                                                deleteOriginals: deleteOriginals, lib: lib)
                            }
                        } label: {
                            Label("Bắt đầu nén", systemImage: "bolt.fill").font(.headline).frame(maxWidth: .infinity)
                        }
                        .disabled(queue.isEmpty)
                    }
                }

                if let msg = model.message {
                    Section {
                        Text(msg).font(.subheadline)
                        if deleteOriginals { DeletedNote() }
                    }
                }

                if !model.results.isEmpty {
                    Section("Kết quả") {
                        ForEach(model.results) { r in
                            HStack(spacing: 10) {
                                Thumb(asset: r.asset, side: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    switch r.state {
                                    case .saved:
                                        Text("\(fmtSize(r.before)) → \(fmtSize(r.after))").font(.subheadline.weight(.semibold))
                                        Text("Giảm \(Int(100 - Double(r.after) * 100 / Double(max(r.before, 1))))%").font(.caption).foregroundColor(.green)
                                    case .skipped:
                                        Text(fmtSize(r.before)).font(.subheadline.weight(.semibold))
                                        Text("Đã tối ưu sẵn, giữ nguyên").font(.caption).foregroundColor(.secondary)
                                    case .failed:
                                        Text(fmtSize(r.before)).font(.subheadline.weight(.semibold))
                                        Text("Không nén được").font(.caption).foregroundColor(.red)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Nén ảnh & video")
            .onChange(of: picks) { newPicks in
                let ids = newPicks.compactMap(\.itemIdentifier)
                guard !ids.isEmpty else { return }
                let known = Dictionary(lib.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                var list: [MediaItem] = []
                fetch.enumerateObjects { a, _, _ in
                    list.append(known[a.localIdentifier] ?? MediaItem(asset: a, size: PhotoLibrary.sizeOf(a)))
                }
                lib.compressQueue = list
                picks = []
            }
        }
    }
}
