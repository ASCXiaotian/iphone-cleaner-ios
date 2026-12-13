import SwiftUI

@main
@MainActor
struct CleanerApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var storage = StorageModel()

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
            .environmentObject(storage)
            .tint(.teal)
            .onChange(of: scenePhase) { phase in
                if phase == .active { storage.refresh() }
            }
        }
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
