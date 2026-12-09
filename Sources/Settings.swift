import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var lib: PhotoLibrary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lockEnabled") private var lockEnabled = false
    @State private var lockError = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: "leaf.fill").foregroundColor(.green)
                        Text("Đã dọn được")
                        Spacer()
                        Text(fmtSize(lib.savedBytes)).fontWeight(.bold)
                    }
                } footer: {
                    Text("Tổng dung lượng bạn đã xoá hoặc tiết kiệm nhờ nén bằng Dọn Ảnh.")
                }

                Section {
                    Toggle("Khoá app bằng Face ID / mật mã", isOn: Binding(
                        get: { lockEnabled },
                        set: { v in
                            if v {
                                Task {
                                    if await authenticate("Bật khoá cho Dọn Ảnh") { lockEnabled = true } else { lockError = true }
                                }
                            } else {
                                lockEnabled = false
                            }
                        }
                    ))
                } header: {
                    Text("Bảo mật")
                } footer: {
                    Text("App sẽ khoá mỗi khi bạn thoát ra màn hình chính.")
                }

                Section("Lướt dọn") {
                    Button("Hiện lại \(lib.kept.count) ảnh đã chọn Giữ") { lib.kept = [] }
                        .disabled(lib.kept.isEmpty)
                }

                Section {
                    Button("Xoá dữ liệu phân tích và quét lại") {
                        for n in ["sizes.plist", "features.plist"] {
                            try? FileManager.default.removeItem(at: DiskCache.url(n))
                        }
                        lib.analyzed = false
                        lib.duplicateGroups = []
                        lib.similarGroups = []
                        lib.sharpness = [:]
                        lib.brightness = [:]
                        Task { await lib.scan() }
                    }
                } footer: {
                    Text("Dùng khi số liệu có vẻ không đúng.")
                }

                Section {
                    HStack {
                        Text("Phiên bản")
                        Spacer()
                        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
                        Text("\(v) (\(b))").foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
            .alert("Không bật được khoá", isPresented: $lockError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Máy chưa cài Face ID hoặc mật mã, hoặc bạn đã huỷ xác thực.")
            }
        }
    }
}

struct LockView: View {
    var onUnlock: () -> Void

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.system(size: 54)).foregroundStyle(.tint)
                Text("Dọn Ảnh đang khoá").font(.title2.bold())
                Button {
                    Task { if await authenticate("Mở khoá Dọn Ảnh") { onUnlock() } }
                } label: {
                    Label("Mở khoá", systemImage: "faceid").padding(.horizontal, 10)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if await authenticate("Mở khoá Dọn Ảnh") { onUnlock() }
        }
    }
}
