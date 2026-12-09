import SwiftUI
import Photos

@main
struct DonAnhApp: App {
    @StateObject private var lib = PhotoLibrary()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(lib)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @Environment(\.scenePhase) private var phase
    @AppStorage("lockEnabled") private var lockEnabled = false
    @State private var unlocked = false

    var body: some View {
        ZStack {
            if lib.hasAccess {
                TabView(selection: $lib.tab) {
                    ScanView()
                        .tabItem { Label("Dung lượng", systemImage: "chart.pie.fill") }
                        .tag(0)
                    FilterView()
                        .tabItem { Label("Lọc ảnh", systemImage: "sparkles") }
                        .tag(1)
                    SwipeView()
                        .tabItem { Label("Lướt dọn", systemImage: "hand.draw.fill") }
                        .tag(3)
                    CompressView()
                        .tabItem { Label("Nén", systemImage: "arrow.down.right.and.arrow.up.left") }
                        .tag(2)
                }
                .minimizeTabBarOnScroll()
                .task { if !lib.scannedOnce { await lib.scan() } }
            } else {
                AccessView()
            }
            if lockEnabled && !unlocked {
                LockView { withAnimation { unlocked = true } }
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .onChange(of: phase) { p in
            if p == .background { unlocked = false }
        }
    }
}
