import SwiftUI
import Photos
import LocalAuthentication

// MARK: - Giao diện iOS 26/27: bo góc mượt + Liquid Glass

enum Radius {
    static let card: CGFloat = 26
    static let big: CGFloat = 36
    static func thumb(_ side: CGFloat) -> CGFloat { min(16, max(8, side * 0.18)) }
}

extension View {
    /// Nền kính Liquid Glass (iOS 26+), máy cũ dùng kính mờ.
    @ViewBuilder
    func glassBackground<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
        #else
        self.background(.regularMaterial, in: shape)
        #endif
    }

    /// Nút kính hình viên thuốc.
    @ViewBuilder
    func glassButton(prominent: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
            else { self.buttonStyle(.bordered).buttonBorderShape(.capsule) }
        }
        #else
        if prominent { self.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
        else { self.buttonStyle(.bordered).buttonBorderShape(.capsule) }
        #endif
    }

    /// Thanh tab thu nhỏ khi cuộn (iOS 26+).
    @ViewBuilder
    func minimizeTabBarOnScroll() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

func fmtSize(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}

func fmtDuration(_ d: Double) -> String {
    let s = Int(d.rounded())
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

private let dateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "vi_VN")
    f.dateFormat = "dd/MM/yyyy"
    return f
}()

func fmtDate(_ d: Date?) -> String {
    guard let d else { return "" }
    return dateFormatter.string(from: d)
}

/// Bộ nhớ đệm ảnh thu nhỏ, cuộn lại không phải tải lại.
let thumbCache: NSCache<NSString, UIImage> = {
    let c = NSCache<NSString, UIImage>()
    c.countLimit = 600
    return c
}()

struct MediaItem: Identifiable, Hashable {
    let asset: PHAsset
    let size: Int64
    // Lưu sẵn để lọc/sắp xếp nhanh, không phải hỏi Photos mỗi lần
    let id: String
    let key: String
    let isVideo: Bool
    let isScreenshot: Bool
    let isLive: Bool
    let date: Date?
    let duration: Double
    let pixels: Int
    let landscape: Bool

    init(asset: PHAsset, size: Int64) {
        self.asset = asset
        self.size = size
        id = asset.localIdentifier
        key = MediaItem.cacheKey(asset)
        isVideo = asset.mediaType == .video
        let sub = asset.mediaSubtypes
        isScreenshot = sub.contains(.photoScreenshot)
        isLive = sub.contains(.photoLive)
        date = asset.creationDate
        duration = asset.duration
        pixels = asset.pixelWidth * asset.pixelHeight
        landscape = asset.pixelWidth >= asset.pixelHeight
    }

    static func cacheKey(_ a: PHAsset) -> String {
        a.localIdentifier + "|" + String(Int(a.modificationDate?.timeIntervalSince1970 ?? 0))
    }

    var kindLabel: String {
        if isVideo { return "Video" }
        if isScreenshot { return "Chụp màn hình" }
        if isLive { return "Live Photo" }
        return "Ảnh"
    }

    var detail: String {
        var parts: [String] = [kindLabel]
        if isVideo { parts.append(fmtDuration(duration)) }
        parts.append("\(asset.pixelWidth)×\(asset.pixelHeight)")
        let d = fmtDate(date)
        if !d.isEmpty { parts.append(d) }
        return parts.joined(separator: " · ")
    }

    static func == (a: MediaItem, b: MediaItem) -> Bool { a.id == b.id && a.size == b.size }
    func hash(into h: inout Hasher) { h.combine(id) }
}

func loadImage(_ asset: PHAsset, side: CGFloat, network: Bool = true) async -> UIImage? {
    await withCheckedContinuation { (c: CheckedContinuation<UIImage?, Never>) in
        let o = PHImageRequestOptions()
        o.deliveryMode = .highQualityFormat
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = network
        PHImageManager.default().requestImage(for: asset,
                                              targetSize: CGSize(width: side, height: side),
                                              contentMode: .aspectFill,
                                              options: o) { img, _ in
            c.resume(returning: img)
        }
    }
}

struct Thumb: View {
    let asset: PHAsset
    var side: CGFloat = 60
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(Color.gray.opacity(0.2))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: side, height: side)
            }
            if asset.mediaType == .video {
                Text(fmtDuration(asset.duration))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(3)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: Radius.thumb(side), style: .continuous))
        .task(id: asset.localIdentifier) {
            let key = "\(asset.localIdentifier)|\(Int(side))" as NSString
            if let c = thumbCache.object(forKey: key) { image = c; return }
            if let img = await loadImage(asset, side: side * 3, network: false) {
                thumbCache.setObject(img, forKey: key)
                image = img
            }
        }
    }
}

/// Ô ảnh có thể chọn, dùng trong lưới và nhóm ảnh.
struct SelectableThumb: View {
    let item: MediaItem
    var side: CGFloat
    var selected: Bool
    var badge: String? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Thumb(asset: item.asset, side: side)
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.thumb(side), style: .continuous)
                            .stroke(selected ? Color.red : Color.clear, lineWidth: 3)
                    )
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.9), selected ? Color.red : Color.black.opacity(0.3))
                    .padding(4)
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 2) {
                    if let badge {
                        Text(badge).font(.system(size: 9, weight: .bold)).foregroundColor(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Color.green, in: Capsule())
                    }
                    Text(fmtSize(item.size)).font(.system(size: 10, weight: .semibold)).foregroundColor(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.black.opacity(0.55), in: Capsule())
                }
                .padding(.bottom, 4)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                action()
            } label: {
                Label(selected ? "Bỏ chọn" : "Chọn", systemImage: selected ? "circle" : "checkmark.circle")
            }
        } preview: {
            PreviewImage(item: item)
        }
    }
}

/// Ảnh lớn khi nhấn giữ để xem trước khi xoá.
struct PreviewImage: View {
    let item: MediaItem
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                ProgressView().frame(width: 300, height: 300)
            }
            Text("\(fmtSize(item.size)) · \(item.detail)")
                .font(.caption.weight(.semibold)).foregroundColor(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.black.opacity(0.55), in: Capsule())
                .padding(10)
        }
        .frame(minWidth: 300, minHeight: 300)
        .task { image = await loadImage(item.asset, side: 900) }
    }
}

struct AccessView: View {
    @EnvironmentObject var lib: PhotoLibrary

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 64)).foregroundStyle(.tint)
            Text("Cho phép truy cập Ảnh").font(.title2.bold())
            Text("Dọn Ảnh cần quyền truy cập toàn bộ thư viện để quét dung lượng, tìm ảnh trùng và nén ảnh/video. Mọi thứ được xử lý ngay trên máy, không tải lên đâu cả.")
                .multilineTextAlignment(.center).foregroundColor(.secondary)
                .padding(.horizontal, 30)
            if lib.status == .notDetermined {
                Button("Cho phép") { Task { await lib.requestAccess() } }
                    .glassButton(prominent: true).controlSize(.large)
            } else {
                Text("Bạn đã từ chối quyền truy cập. Vào Cài đặt › Dọn Ảnh › Ảnh và chọn \"Truy cập đầy đủ\".")
                    .font(.footnote).multilineTextAlignment(.center).foregroundColor(.secondary)
                    .padding(.horizontal, 30)
                Button("Mở Cài đặt") {
                    if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                }
                .glassButton(prominent: true).controlSize(.large)
            }
        }
        .padding()
    }
}

/// Thanh nút xoá ở dưới màn hình.
struct DeleteBar: View {
    let count: Int
    let bytes: Int64
    var action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            HStack {
                Image(systemName: "trash")
                Text(count == 0 ? "Chưa chọn mục nào" : "Xoá \(count) mục · giải phóng \(fmtSize(bytes))")
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .glassButton(prominent: true)
        .controlSize(.large)
        .tint(.red)
        .disabled(count == 0)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

struct DeletedNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mục đã xoá được chuyển vào album \"Đã xoá gần đây\" trong app Ảnh. Muốn giải phóng dung lượng ngay, hãy vào đó và chọn Xoá tất cả.")
                .font(.footnote).foregroundColor(.secondary)
            if let u = URL(string: "photos-redirect://") {
                Link(destination: u) {
                    Label("Mở app Ảnh", systemImage: "arrow.up.forward.app").font(.footnote.weight(.semibold))
                }
            }
        }
    }
}

func authenticate(_ reason: String) async -> Bool {
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return false }
    return (try? await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
}
