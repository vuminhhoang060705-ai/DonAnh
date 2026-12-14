import SwiftUI
import Photos

struct FilterView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @AppStorage("blurThreshold") private var blurThreshold = 60.0

    var blurry: [MediaItem] {
        lib.items.filter { !$0.isVideo && !$0.isScreenshot && (lib.sharpness[$0.id] ?? .infinity) < blurThreshold }
    }

    func waste(_ groups: [[MediaItem]]) -> Int64 {
        groups.reduce(0) { $0 + $1.dropFirst().reduce(0) { $0 + $1.size } }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if lib.analyzing {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Đang phân tích ảnh… \(Int(lib.analyzeProgress * 100))%").font(.subheadline)
                            ProgressView(value: lib.analyzeProgress)
                            Text("Lần đầu có thể mất một lúc với thư viện lớn. Kết quả được nhớ lại, lần sau app tự cập nhật trong vài giây.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Button {
                            Task { await lib.analyze() }
                        } label: {
                            Label(lib.analyzed ? "Phân tích lại" : "Bắt đầu phân tích ảnh", systemImage: "wand.and.stars")
                                .font(.headline)
                        }
                        if !lib.analyzed {
                            Text("App sẽ so sánh từng ảnh để tìm ảnh trùng lặp, ảnh chụp liên tiếp giống nhau và ảnh bị mờ. Mọi thứ chạy ngay trên máy.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }

                Section("Cần phân tích") {
                    NavigationLink {
                        GroupsView(title: "Ảnh trùng lặp", groups: lib.duplicateGroups, kind: .duplicate)
                    } label: {
                        FilterRow(icon: "square.on.square", color: .blue, title: "Ảnh trùng lặp",
                                  subtitle: lib.analyzed ? "\(lib.duplicateGroups.count) nhóm · thừa \(fmtSize(waste(lib.duplicateGroups)))" : "Chưa phân tích")
                    }
                    .disabled(!lib.analyzed)
                    NavigationLink {
                        GroupsView(title: "Ảnh giống nhau", groups: lib.similarGroups, kind: .similar)
                    } label: {
                        FilterRow(icon: "photo.stack", color: .teal, title: "Ảnh chụp liên tiếp giống nhau",
                                  subtitle: lib.analyzed ? "\(lib.similarGroups.count) nhóm · \(fmtSize(waste(lib.similarGroups))) có thể dọn" : "Chưa phân tích")
                    }
                    .disabled(!lib.analyzed)
                    NavigationLink {
                        BlurryView()
                    } label: {
                        let b = blurry
                        FilterRow(icon: "camera.metering.unknown", color: .orange, title: "Ảnh có thể bị mờ",
                                  subtitle: lib.analyzed ? "\(b.count) ảnh · \(fmtSize(b.reduce(0) { $0 + $1.size }))" : "Chưa phân tích")
                    }
                    .disabled(!lib.analyzed)
                    let br = lib.brightness
                    let dark = lib.items.filter { !$0.isVideo && (br[$0.id] ?? 255) < 22 }
                    NavigationLink {
                        GridPickView(title: "Ảnh tối / chụp nhầm", source: { !$0.isVideo && (br[$0.id] ?? 255) < 22 })
                    } label: {
                        FilterRow(icon: "moon.fill", color: .indigo, title: "Ảnh tối / chụp nhầm",
                                  subtitle: lib.analyzed ? "\(dark.count) ảnh · \(fmtSize(dark.reduce(0) { $0 + $1.size }))" : "Chưa phân tích")
                    }
                    .disabled(!lib.analyzed)
                }

                Section("Có sẵn") {
                    let st = lib.stats
                    let vd = lib.videoDupGroups
                    NavigationLink {
                        GroupsView(title: "Video trùng lặp", groups: vd, kind: .video)
                    } label: {
                        FilterRow(icon: "film.stack.fill", color: .red, title: "Video trùng lặp",
                                  subtitle: "\(vd.count) nhóm · thừa \(fmtSize(waste(vd)))")
                    }
                    NavigationLink {
                        GridPickView(title: "Ảnh chụp màn hình", source: { $0.isScreenshot })
                    } label: {
                        FilterRow(icon: "iphone", color: .purple, title: "Ảnh chụp màn hình",
                                  subtitle: "\(st.screenshot.count) ảnh · \(fmtSize(st.screenshot.bytes))")
                    }
                    NavigationLink {
                        GridPickView(title: "Video trên 100 MB", source: { $0.isVideo && $0.size >= 100_000_000 }, sortBySize: true)
                    } label: {
                        FilterRow(icon: "film.stack", color: .pink, title: "Video lớn (trên 100 MB)",
                                  subtitle: "\(st.bigVideo.count) video · \(fmtSize(st.bigVideo.bytes))")
                    }
                    NavigationLink {
                        GridPickView(title: "Video dưới 3 giây", source: { $0.isVideo && $0.duration < 3 })
                    } label: {
                        FilterRow(icon: "timer", color: .mint, title: "Video ngắn dưới 3 giây (quay nhầm)",
                                  subtitle: "\(st.shortVideo.count) video · \(fmtSize(st.shortVideo.bytes))")
                    }
                    NavigationLink {
                        GridPickView(title: "Live Photo", source: { $0.isLive }, sortBySize: true, liveAction: true)
                    } label: {
                        FilterRow(icon: "livephoto", color: .yellow, title: "Live Photo",
                                  subtitle: "\(st.live.count) ảnh · \(fmtSize(st.live.bytes)) · có thể chuyển thành ảnh tĩnh")
                    }
                    NavigationLink {
                        GridPickView(title: "Cũ hơn 3 năm", source: { ($0.date ?? .distantFuture) < Date().addingTimeInterval(-3 * 365 * 86400) }, sortBySize: true)
                    } label: {
                        FilterRow(icon: "clock.arrow.circlepath", color: .gray, title: "Ảnh & video cũ hơn 3 năm",
                                  subtitle: "\(st.old.count) mục · \(fmtSize(st.old.bytes))")
                    }
                }

                Section {
                    NavigationLink {
                        AlbumsView()
                    } label: {
                        FilterRow(icon: "rectangle.stack.fill", color: .cyan, title: "Theo album",
                                  subtitle: lib.albums.isEmpty ? "Không có album" : "\(lib.albums.count) album · Zalo, Messenger… nặng nhất lên đầu")
                    }
                } header: {
                    Text("Album")
                }

                Section { DeletedNote() }
            }
            .navigationTitle("Lọc ảnh")
        }
    }
}

struct FilterRow: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 36, height: 36)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                Text(subtitle).font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

enum GroupKind { case duplicate, similar, video }

struct AlbumsView: View {
    @EnvironmentObject var lib: PhotoLibrary

    var body: some View {
        List {
            if lib.albums.isEmpty {
                Text("Không tìm thấy album nào.").foregroundColor(.secondary)
            }
            ForEach(lib.albums) { a in
                NavigationLink {
                    let ids = a.ids
                    GridPickView(title: a.title, source: { ids.contains($0.id) }, sortBySize: true)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(a.title)
                            Text("\(a.count) mục").font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Text(fmtSize(a.bytes)).fontWeight(.semibold)
                    }
                }
            }
            Section {
                Text("Xoá ảnh trong album là xoá khỏi cả thư viện, không chỉ khỏi album.")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .navigationTitle("Theo album")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await lib.loadAlbums() }
    }
}

struct GroupsView: View {
    @EnvironmentObject var lib: PhotoLibrary
    let title: String
    let groups: [[MediaItem]]
    let kind: GroupKind
    @State private var selected = Set<String>()
    @State private var initialized = false

    var live: [[MediaItem]] {
        switch kind {
        case .duplicate: return lib.duplicateGroups
        case .similar: return lib.similarGroups
        case .video: return lib.videoDupGroups
        }
    }

    var selectedItems: [MediaItem] { live.flatMap { $0 }.filter { selected.contains($0.id) } }

    func suggest() {
        selected = Set(live.flatMap { $0.dropFirst().map(\.id) })
    }

    var body: some View {
        let gs = live
        let side: CGFloat = 104
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if gs.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 48)).foregroundColor(.green)
                        Text("Không còn nhóm nào. Thư viện đã gọn!").foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.top, 80)
                } else {
                    Text(kind == .similar
                         ? "Ảnh đầu tiên mỗi nhóm (nhãn GIỮ) là ảnh nét và lớn nhất. Hãy xem lại trước khi xoá vì đây là ảnh giống nhau, không phải giống hệt. Nhấn giữ một ảnh để xem lớn."
                         : "Mục đầu tiên mỗi nhóm (nhãn GIỮ) là bản nên giữ. Các bản còn lại đã được chọn sẵn để xoá, chạm để bỏ chọn, nhấn giữ để xem lớn.")
                        .font(.footnote).foregroundColor(.secondary)
                        .padding(.horizontal)
                }
                ForEach(gs.indices, id: \.self) { gi in
                    let g = gs[gi]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(g.count) \(kind == .video ? "video" : "ảnh") · \(fmtDate(g.first?.date))").font(.subheadline.weight(.semibold))
                            Spacer()
                            let allOthers = Set(g.dropFirst().map(\.id))
                            Button(allOthers.isSubset(of: selected) ? "Bỏ chọn" : "Chọn bản thừa") {
                                if allOthers.isSubset(of: selected) { selected.subtract(allOthers) } else { selected.formUnion(allOthers) }
                            }
                            .font(.caption)
                        }
                        .padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(g.enumerated()), id: \.element.id) { idx, it in
                                    SelectableThumb(item: it, side: side, selected: selected.contains(it.id),
                                                    badge: idx == 0 ? "GIỮ" : nil) {
                                        if selected.contains(it.id) { selected.remove(it.id) } else { selected.insert(it.id) }
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
            }
            .padding(.vertical)
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Chọn tất cả bản thừa") { suggest() }
                    Button("Bỏ chọn tất cả") { selected.removeAll() }
                } label: { Image(systemName: "checklist") }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let sel = selectedItems
            DeleteBar(count: sel.count, bytes: sel.reduce(0) { $0 + $1.size }) {
                Task { if await lib.delete(sel) { selected.subtract(sel.map(\.id)) } }
            }
        }
        .onAppear {
            if !initialized { suggest(); initialized = true }
        }
    }
}

struct GridPickView: View {
    @EnvironmentObject var lib: PhotoLibrary
    let title: String
    let source: (MediaItem) -> Bool
    var sortBySize = false
    var liveAction = false
    @State private var selected = Set<String>()

    var body: some View {
        let list: [MediaItem] = {
            let l = lib.items.filter(source)
            return sortBySize ? l.sorted { $0.size > $1.size } : l
        }()
        PickGrid(list: list, selected: $selected, emptyText: "Không có mục nào.")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(selected.count == list.count && !list.isEmpty ? "Bỏ chọn" : "Chọn hết") {
                        if selected.count == list.count { selected.removeAll() } else { selected = Set(list.map(\.id)) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                let sel = list.filter { selected.contains($0.id) }
                VStack(spacing: 0) {
                if liveAction && !sel.isEmpty {
                    Button {
                        lib.compressMode = .live
                        lib.compressQueue = sel
                        lib.tab = 2
                    } label: {
                        Label("Chuyển \(sel.count) ảnh thành ảnh tĩnh (bỏ phần video)", systemImage: "livephoto.slash")
                            .frame(maxWidth: .infinity).padding(.vertical, 4)
                    }
                    .glassButton(prominent: true)
                    .controlSize(.large)
                    .padding(.horizontal).padding(.top, 8)
                }
                HStack(spacing: 0) {
                    if !sel.isEmpty {
                        Button {
                            lib.compressMode = .compress
                            lib.compressQueue = sel
                            lib.tab = 2
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left").padding(.vertical, 4)
                        }
                        .glassButton()
                        .controlSize(.large)
                        .padding(.leading)
                    }
                    DeleteBar(count: sel.count, bytes: sel.reduce(0) { $0 + $1.size }) {
                        Task { if await lib.delete(sel) { selected.subtract(sel.map(\.id)) } }
                    }
                }
                }
            }
    }
}

struct PickGrid: View {
    let list: [MediaItem]
    @Binding var selected: Set<String>
    let emptyText: String

    var body: some View {
        ScrollView {
            if list.isEmpty {
                Text(emptyText).foregroundColor(.secondary).padding(.top, 80)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], spacing: 6) {
                ForEach(list) { it in
                    SelectableThumb(item: it, side: 110, selected: selected.contains(it.id)) {
                        if selected.contains(it.id) { selected.remove(it.id) } else { selected.insert(it.id) }
                    }
                }
            }
            .padding(8)
        }
    }
}

struct BlurryView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @AppStorage("blurThreshold") private var blurThreshold = 60.0
    @State private var selected = Set<String>()

    var body: some View {
        let list = lib.items
            .filter { !$0.isVideo && !$0.isScreenshot && (lib.sharpness[$0.id] ?? .infinity) < blurThreshold }
            .sorted { (lib.sharpness[$0.id] ?? 0) < (lib.sharpness[$1.id] ?? 0) }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Độ nhạy")
                    Slider(value: $blurThreshold, in: 10...300, step: 5)
                    Text("\(Int(blurThreshold))").monospacedDigit().frame(width: 36)
                }
                Text("Kéo sang phải để tìm nhiều ảnh hơn (kể cả ảnh hơi mờ). Ảnh mờ nhất đứng đầu. Ảnh trời, tường trơn đôi khi bị nhận nhầm, hãy xem lại trước khi xoá.")
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding()
            PickGrid(list: list, selected: $selected, emptyText: "Không tìm thấy ảnh mờ với độ nhạy này.")
        }
        .navigationTitle("Ảnh có thể bị mờ")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(selected.count == list.count && !list.isEmpty ? "Bỏ chọn" : "Chọn hết") {
                    if selected.count == list.count { selected.removeAll() } else { selected = Set(list.map(\.id)) }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            let sel = list.filter { selected.contains($0.id) }
            DeleteBar(count: sel.count, bytes: sel.reduce(0) { $0 + $1.size }) {
                Task { if await lib.delete(sel) { selected.subtract(sel.map(\.id)) } }
            }
        }
    }
}
