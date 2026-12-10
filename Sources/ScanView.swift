import SwiftUI
import Photos
import AVKit

enum KindFilter: String, CaseIterable, Identifiable {
    case all = "Tất cả", photo = "Ảnh", video = "Video", screenshot = "Chụp MH", live = "Live"
    var id: String { rawValue }

    func match(_ m: MediaItem) -> Bool {
        switch self {
        case .all: return true
        case .photo: return !m.isVideo
        case .video: return m.isVideo
        case .screenshot: return m.isScreenshot
        case .live: return m.isLive
        }
    }
}

enum SortOrder: String, CaseIterable, Identifiable {
    case largest = "Lớn nhất", smallest = "Nhỏ nhất", newest = "Mới nhất", oldest = "Cũ nhất", longest = "Video dài nhất"
    var id: String { rawValue }
}

struct ScanView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @State private var kind: KindFilter = .all
    @State private var order: SortOrder = .largest
    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive
    @State private var limit = 200
    @State private var showSettings = false

    @State private var list: [MediaItem] = []
    @State private var listBytes: Int64 = 0

    /// Lọc + sắp xếp chỉ khi dữ liệu hoặc bộ lọc đổi, không tính lại mỗi lần vẽ màn hình.
    func refreshList() {
        var l = lib.items.filter { kind.match($0) }
        switch order {
        case .largest: l.sort { $0.size > $1.size }
        case .smallest: l.sort { $0.size < $1.size }
        case .newest: l.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        case .oldest: l.sort { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        case .longest: l.sort { $0.duration > $1.duration }
        }
        list = l
        listBytes = l.reduce(0) { $0 + $1.size }
        let ids = Set(l.map(\.id))
        selection = selection.filter { ids.contains($0) }
    }

    var selectedItems: [MediaItem] { list.filter { selection.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List(selection: $selection) {
                Section { SummaryCard() }

                if lib.status == .limited {
                    Section {
                        Text("App chỉ được xem một phần thư viện. Vào Cài đặt › Dọn Ảnh › Ảnh › Truy cập đầy đủ để quét hết.")
                            .font(.footnote).foregroundColor(.orange)
                    }
                }

                Section {
                    Picker("Loại", selection: $kind) {
                        ForEach(KindFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                }

                Section {
                    ForEach(list.prefix(limit)) { item in
                        NavigationLink(value: item) { MediaRow(item: item) }
                    }
                    if list.count > limit {
                        Button("Xem thêm (\(list.count - limit) mục nữa)") { limit += 300 }
                    }
                } header: {
                    HStack {
                        Text("\(list.count) mục · \(fmtSize(listBytes))")
                        Spacer()
                        Menu {
                            Picker("Sắp xếp", selection: $order) {
                                ForEach(SortOrder.allCases) { Text($0.rawValue).tag($0) }
                            }
                        } label: {
                            Label(order.rawValue, systemImage: "arrow.up.arrow.down").font(.caption)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .environment(\.editMode, $editMode)
            .navigationTitle("Dung lượng")
            .navigationDestination(for: MediaItem.self) { MediaDetailView(item: $0) }
            .refreshable { await lib.scan() }
            .onChange(of: kind) { _ in limit = 200; refreshList() }
            .onChange(of: order) { _ in refreshList() }
            .onChange(of: lib.version) { _ in refreshList() }
            .onAppear { refreshList() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(editMode.isEditing ? "Xong" : "Chọn") {
                        withAnimation {
                            if editMode.isEditing { selection.removeAll(); editMode = .inactive } else { editMode = .active }
                        }
                    }
                }
                if !editMode.isEditing {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { Task { await lib.scan() } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(lib.scanning)
                    }
                }
                if editMode.isEditing {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button(selection.count == min(list.count, limit) && !list.isEmpty ? "Bỏ chọn" : "Chọn hết") {
                            if selection.count == min(list.count, limit) { selection.removeAll() }
                            else { selection = Set(list.prefix(limit).map(\.id)) }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if editMode.isEditing {
                    let sel = selectedItems
                    HStack(spacing: 10) {
                        Button {
                            lib.compressMode = .compress
                            lib.compressQueue = sel
                            selection.removeAll(); editMode = .inactive
                            lib.tab = 2
                        } label: {
                            Label("Nén \(sel.count)", systemImage: "arrow.down.right.and.arrow.up.left")
                                .frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        .glassButton(prominent: true)
                        .controlSize(.large)
                        .disabled(sel.isEmpty)

                        Button(role: .destructive) {
                            Task {
                                if await lib.delete(sel) { selection.removeAll() }
                            }
                        } label: {
                            Label("Xoá · \(fmtSize(sel.reduce(0) { $0 + $1.size }))", systemImage: "trash")
                                .frame(maxWidth: .infinity).padding(.vertical, 4)
                        }
                        .glassButton(prominent: true).controlSize(.large).tint(.red)
                        .disabled(sel.isEmpty)
                    }
                    .padding(.horizontal).padding(.vertical, 8)
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView().environmentObject(lib) }
            .overlay {
                if lib.scanning && lib.items.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView(value: lib.progress)
                        Text("Đang quét thư viện… \(Int(lib.progress * 100))%").foregroundColor(.secondary)
                    }
                    .padding(30)
                    .glassBackground(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .padding(40)
                }
            }
        }
    }
}

struct SummaryCard: View {
    @EnvironmentObject var lib: PhotoLibrary

    var body: some View {
        let st = lib.stats
        let total = st.total
        let parts: [(String, Color, LibraryStats.Stat)] = [
            ("Ảnh", .blue, st.photo), ("Live Photo", .yellow, st.live),
            ("Chụp màn hình", .purple, st.screenshot), ("Video", .pink, st.video)
        ]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tổng dung lượng").font(.subheadline).foregroundColor(.secondary)
                    Text(fmtSize(total.bytes)).font(.system(size: 34, weight: .bold, design: .rounded))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if lib.scanning {
                        HStack(spacing: 6) {
                            ProgressView()
                            if lib.progress > 0 && lib.progress < 1 {
                                Text("\(Int(lib.progress * 100))%").font(.caption).monospacedDigit()
                            }
                        }
                    } else {
                        Text("\(total.count) mục").font(.subheadline).foregroundColor(.secondary)
                    }
                    if let t = lib.lastScan {
                        Text("Cập nhật \(t.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(parts.indices, id: \.self) { i in
                        let frac = total.bytes > 0 ? CGFloat(parts[i].2.bytes) / CGFloat(total.bytes) : 0
                        if frac > 0 {
                            Rectangle().fill(parts[i].1).frame(width: max(2, (geo.size.width - 6) * frac))
                        }
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 12)
            ForEach(parts.indices, id: \.self) { i in
                HStack {
                    Circle().fill(parts[i].1).frame(width: 10, height: 10)
                    Text(parts[i].0)
                    Text("(\(parts[i].2.count))").foregroundColor(.secondary)
                    Spacer()
                    Text(fmtSize(parts[i].2.bytes)).fontWeight(.semibold)
                }
                .font(.subheadline)
            }
            if lib.savedBytes > 0 {
                Label("Đã dọn được \(fmtSize(lib.savedBytes)) nhờ Dọn Ảnh", systemImage: "leaf.fill")
                    .font(.footnote.weight(.semibold)).foregroundColor(.green)
            }
            if let free = freeSpace() {
                Text("Bộ nhớ máy còn trống: \(fmtSize(free))").font(.footnote).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 6)
    }

    func freeSpace() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }
}

struct MediaRow: View {
    let item: MediaItem

    var body: some View {
        HStack(spacing: 12) {
            Thumb(asset: item.asset, side: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(fmtSize(item.size)).font(.headline)
                Text(item.detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if item.isVideo {
                Image(systemName: "video.fill").foregroundColor(.pink)
            } else if item.isLive {
                Image(systemName: "livephoto").foregroundColor(.yellow)
            }
        }
    }
}

struct MediaDetailView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @Environment(\.dismiss) private var dismiss
    let item: MediaItem
    @State private var image: UIImage?
    @State private var player: AVPlayer?

    var body: some View {
        List {
            Section {
                ZStack {
                    if let player {
                        VideoPlayer(player: player)
                    } else if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 360)
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .listRowInsets(EdgeInsets())
            }
            Section("Thông tin") {
                row("Dung lượng", fmtSize(item.size))
                row("Loại", item.kindLabel)
                row("Kích thước", "\(item.asset.pixelWidth) × \(item.asset.pixelHeight)")
                if item.isVideo { row("Thời lượng", fmtDuration(item.asset.duration)) }
                row("Ngày chụp", fmtDate(item.asset.creationDate))
                let names = PHAssetResource.assetResources(for: item.asset).map(\.originalFilename)
                if let n = names.first { row("Tên tệp", n) }
            }
            Section {
                Button {
                    lib.compressMode = .compress
                    lib.compressQueue = [item]
                    lib.tab = 2
                    dismiss()
                } label: {
                    Label("Nén \(item.isVideo ? "video" : "ảnh") này", systemImage: "arrow.down.right.and.arrow.up.left")
                }
                Button(role: .destructive) {
                    Task { if await lib.delete([item]) { dismiss() } }
                } label: {
                    Label("Xoá", systemImage: "trash")
                }
            }
        }
        .navigationTitle(item.kindLabel)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if item.isVideo {
                let o = PHVideoRequestOptions()
                o.isNetworkAccessAllowed = true
                o.deliveryMode = .automatic
                let pi: AVPlayerItem? = await withCheckedContinuation { c in
                    PHImageManager.default().requestPlayerItem(forVideo: item.asset, options: o) { p, _ in c.resume(returning: p) }
                }
                if let pi { player = AVPlayer(playerItem: pi) }
            } else {
                image = await loadImage(item.asset, side: 1400)
            }
        }
        .onDisappear { player?.pause() }
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundColor(.secondary); Spacer(); Text(v).multilineTextAlignment(.trailing) }
    }
}
