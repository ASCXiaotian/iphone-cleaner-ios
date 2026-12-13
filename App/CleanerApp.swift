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

                NavigationStack {
                    ToolsView()
                }
                .tabItem { Label("更多工具", systemImage: "square.grid.2x2") }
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
                Text("相册访问尚未接入。未来仅分析你授权的项目，删除前需逐组核对并确认。")
                    .foregroundStyle(.secondary)
            }
            Section("规划中") {
                Label("重复与相似照片", systemImage: "square.on.square")
                Label("截图与录屏", systemImage: "rectangle.dashed")
                Label("按大小查看视频", systemImage: "film")
                Label("实况照片转静态与媒体压缩", systemImage: "livephoto")
            }
        }
        .navigationTitle("相册清理")
    }
}

private struct ToolsView: View {
    var body: some View {
        List {
            Section {
                Label("联系人备份与合并预览", systemImage: "person.2")
                Label("查看订阅日历与过期日程", systemImage: "calendar")
                Label("查找所选目录中的大文件和重复文件", systemImage: "folder")
            } header: {
                Text("规划中")
            } footer: {
                Text("这些工具尚未开放，当前没有读取任何记录或文件。")
            }
        }
        .navigationTitle("更多工具")
    }
}
