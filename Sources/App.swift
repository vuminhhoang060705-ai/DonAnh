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

    var body: some View {
        Group {
            if lib.hasAccess {
                TabView(selection: $lib.tab) {
                    ScanView()
                        .tabItem { Label("Dung lượng", systemImage: "chart.pie.fill") }
                        .tag(0)
                    FilterView()
                        .tabItem { Label("Lọc ảnh", systemImage: "sparkles") }
                        .tag(1)
                    CompressView()
                        .tabItem { Label("Nén", systemImage: "arrow.down.right.and.arrow.up.left") }
                        .tag(2)
                }
                .task { if !lib.scannedOnce { await lib.scan() } }
            } else {
                AccessView()
            }
        }
    }
}
