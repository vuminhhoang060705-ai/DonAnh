import SwiftUI
import Photos

enum SwipeSource: String, CaseIterable, Identifiable {
    case oldest = "Cũ nhất trước", newest = "Mới nhất trước", largest = "Nặng nhất trước", random = "Ngẫu nhiên"
    var id: String { rawValue }
}

struct SwipeView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @State private var source: SwipeSource = .oldest
    @State private var month: String? = nil
    @State private var deck: [MediaItem] = []
    @State private var index = 0
    @State private var history: [(item: MediaItem, deleted: Bool)] = []
    @State private var offset: CGSize = .zero
    @State private var monthList: [(key: String, count: Int)] = []

    static let monthKey: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; return f
    }()

    var candidates: [MediaItem] {
        lib.items.filter { !lib.pending.contains($0.id) && !lib.kept.contains($0.id) }
    }

    func computeMonths(_ list: [MediaItem]) -> [(key: String, count: Int)] {
        let groups = Dictionary(grouping: list) { m -> String in
            guard let d = m.asset.creationDate else { return "?" }
            return SwipeView.monthKey.string(from: d)
        }
        return groups.map { (key: $0.key, count: $0.value.count) }.sorted { $0.key > $1.key }
    }

    func monthLabel(_ key: String) -> String {
        let p = key.split(separator: "-")
        return p.count == 2 ? "Tháng \(Int(p[1]) ?? 0)/\(p[0])" : "Không rõ ngày"
    }

    func rebuild() {
        var list = candidates
        monthList = computeMonths(list)
        if let month {
            list = list.filter { m in
                guard let d = m.asset.creationDate else { return month == "?" }
                return SwipeView.monthKey.string(from: d) == month
            }
        }
        switch source {
        case .oldest: list.sort { ($0.asset.creationDate ?? .distantPast) < ($1.asset.creationDate ?? .distantPast) }
        case .newest: list.sort { ($0.asset.creationDate ?? .distantPast) > ($1.asset.creationDate ?? .distantPast) }
        case .largest: list.sort { $0.size > $1.size }
        case .random: list.shuffle()
        }
        deck = Array(list.prefix(300))
        index = 0
        history = []
        offset = .zero
    }

    func decide(_ delete: Bool) {
        guard index < deck.count else { return }
        let item = deck[index]
        let w: CGFloat = delete ? -600 : 600
        withAnimation(.easeOut(duration: 0.22)) { offset = CGSize(width: w, height: 40) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            if delete { lib.pending.insert(item.id) } else { lib.kept.insert(item.id) }
            history.append((item: item, deleted: delete))
            index += 1
            offset = .zero
        }
    }

    func undo() {
        guard let last = history.popLast() else { return }
        lib.pending.remove(last.item.id)
        lib.kept.remove(last.item.id)
        index = max(0, index - 1)
        if index < deck.count, deck[index].id != last.item.id { deck.insert(last.item, at: index) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                HStack {
                    Menu {
                        Picker("Thứ tự", selection: $source) {
                            ForEach(SwipeSource.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Label(source.rawValue, systemImage: "arrow.up.arrow.down").font(.subheadline)
                    }
                    Spacer()
                    Menu {
                        Button("Tất cả các tháng") { month = nil }
                        ForEach(monthList, id: \.key) { m in
                            Button("\(monthLabel(m.key)) (\(m.count))") { month = m.key }
                        }
                    } label: {
                        Label(month.map(monthLabel) ?? "Tất cả các tháng", systemImage: "calendar").font(.subheadline)
                    }
                }
                .padding(.horizontal)

                ZStack {
                    if index < deck.count {
                        if index + 1 < deck.count {
                            SwipeCard(item: deck[index + 1])
                                .scaleEffect(0.94)
                                .opacity(0.7)
                                .id(deck[index + 1].id)
                        }
                        SwipeCard(item: deck[index])
                            .id(deck[index].id)
                            .overlay(alignment: .topLeading) {
                                stamp("GIỮ", .green).opacity(Double(max(0, min(1, offset.width / 100))))
                            }
                            .overlay(alignment: .topTrailing) {
                                stamp("XOÁ", .red).opacity(Double(max(0, min(1, -offset.width / 100))))
                            }
                            .offset(offset)
                            .rotationEffect(.degrees(Double(offset.width / 22)))
                            .gesture(
                                DragGesture()
                                    .onChanged { offset = $0.translation }
                                    .onEnded { v in
                                        if v.translation.width < -110 { decide(true) }
                                        else if v.translation.width > 110 { decide(false) }
                                        else { withAnimation(.spring()) { offset = .zero } }
                                    }
                            )
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundColor(.green)
                            Text(deck.isEmpty ? "Không có ảnh nào để lướt." : "Đã lướt hết đợt này!").font(.headline)
                            if !lib.pending.isEmpty {
                                NavigationLink {
                                    TrashView()
                                } label: {
                                    Label("Xem thùng rác (\(lib.pending.count))", systemImage: "trash")
                                }
                                .buttonStyle(.borderedProminent).tint(.red)
                            }
                            Button("Tải đợt tiếp theo") { rebuild() }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(.horizontal)
                .frame(maxHeight: .infinity)

                HStack(spacing: 34) {
                    roundButton("xmark", .red, 64) { decide(true) }
                    roundButton("arrow.uturn.backward", .gray, 48) { undo() }
                        .disabled(history.isEmpty)
                    roundButton("heart.fill", .green, 64) { decide(false) }
                }
                .disabled(index >= deck.count && history.isEmpty)

                Text(index < deck.count
                     ? "Còn \(deck.count - index) ảnh trong đợt này · Vuốt trái để xoá, phải để giữ"
                     : " ")
                    .font(.caption).foregroundColor(.secondary)
                    .padding(.bottom, 6)
            }
            .navigationTitle("Lướt dọn")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        TrashView()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "trash")
                            if !lib.pending.isEmpty { Text("\(lib.pending.count)").font(.caption.bold()) }
                        }
                    }
                }
            }
            .onAppear { if deck.isEmpty || index >= deck.count { rebuild() } }
            .onChange(of: source) { _ in rebuild() }
            .onChange(of: month) { _ in rebuild() }
            .onChange(of: lib.items.count) { _ in if deck.isEmpty { rebuild() } }
        }
    }

    func stamp(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 34, weight: .heavy, design: .rounded))
            .foregroundColor(color)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(color, lineWidth: 4))
            .rotationEffect(.degrees(text == "GIỮ" ? -15 : 15))
            .padding(24)
    }

    func roundButton(_ icon: String, _ color: Color, _ size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundColor(color)
                .frame(width: size, height: size)
                .background(Circle().fill(Color(.secondarySystemBackground)))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 3)
        }
    }
}

struct SwipeCard: View {
    let item: MediaItem
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Color(.secondarySystemBackground)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if item.isVideo { Image(systemName: "video.fill") }
                        if item.isLive { Image(systemName: "livephoto") }
                        Text(fmtSize(item.size)).font(.title3.bold())
                    }
                    Text(item.detail).font(.caption)
                }
                .foregroundColor(.white)
                .padding(16)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        }
        .task(id: item.id) {
            image = await loadImage(item.asset, side: 1100)
        }
    }
}

struct TrashView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @State private var selected = Set<String>()

    var body: some View {
        let list = lib.pendingItems
        let total = list.reduce(Int64(0)) { $0 + $1.size }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(list.count) mục · \(fmtSize(total))").font(.headline)
                Text("Ảnh bạn vuốt sang trái nằm tạm ở đây, chưa bị xoá. Chạm để chọn ảnh muốn khôi phục.")
                    .font(.caption).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            PickGrid(list: list, selected: $selected, emptyText: "Thùng rác trống.")
        }
        .navigationTitle("Thùng rác")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if !selected.isEmpty {
                    Button {
                        lib.pending.subtract(selected)
                        selected.removeAll()
                    } label: {
                        Label("Khôi phục \(selected.count) mục", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal)
                }
                DeleteBar(count: list.count, bytes: total) {
                    Task { await lib.delete(list) }
                }
            }
            .padding(.top, 8)
            .background(.bar)
        }
    }
}
