import SwiftUI

@main
struct CleanerApp: App {
    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack {
                    OverviewView()
                }
                .tabItem { Label("空间总览", systemImage: "internaldrive") }

                NavigationStack {
                    PhotosView()
                }
                .tabItem { Label("相册清理", systemImage: "photo.on.rectangle") }

                NavigationStack {
                    GuideList()
                }
                .tabItem { Label("缓存向导", systemImage: "list.bullet.rectangle") }
            }
            .tint(.teal)
        }
    }
}

private struct OverviewView: View {
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "internaldrive")
                        .font(.largeTitle)
                        .foregroundStyle(.teal)
                    Text("尚未读取设备容量")
                        .font(.title2.bold())
                    Text("当前版本仅提供手动清理指引。查看实际用量，请前往“设置 → 通用 → iPhone 储存空间”。")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            }
            Section("现在可以做什么") {
                NavigationLink {
                    GuideList()
                } label: {
                    Label("查看缓存向导", systemImage: "list.bullet.rectangle")
                }
            }
            Section("数据与权限") {
                Text("本版本不会请求相册、通讯录或日历权限，也不会更改你的数据。")
            }
        }
        .navigationTitle("空间总览")
    }
}

private struct PhotosView: View {
    var body: some View {
        List {
            Section {
                Label("尚未扫描相册", systemImage: "photo.on.rectangle")
                    .font(.headline)
                Text("本版本尚未接入相册，不会读取、选择或删除照片。")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("相册清理")
    }
}
