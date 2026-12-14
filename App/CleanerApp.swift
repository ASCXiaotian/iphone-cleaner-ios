import CleanerCore
import SwiftUI

@main
@MainActor
struct CleanerApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var storage = StorageModel()
    @StateObject private var photos = PhotoModel()
    @StateObject private var folders = FolderModel()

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
                    List {
                        NavigationLink {
                            FolderView()
                        } label: {
                            Label(MeasurementSource.authorizedFiles.title, systemImage: "folder")
                        }
                        NavigationLink {
                            ContactCleanupView()
                        } label: {
                            Label("通讯录", systemImage: "person.crop.circle.badge.checkmark")
                        }
                        NavigationLink {
                            CalendarCleanupView()
                        } label: {
                            Label("日历", systemImage: "calendar")
                        }
                        if let installation = SMSInstallation.current {
                            NavigationLink {
                                SMSFilterView(installation: installation)
                            } label: {
                                Label("短信过滤", systemImage: "message")
                            }
                        }
                    }
                    .navigationTitle("更多工具")
                }
                .tabItem { Label("更多工具", systemImage: "square.grid.2x2") }
            }
            .sheet(item: $photos.preview) { page in
                PhotoConfirmation(page: page)
                    .environmentObject(photos)
                    .environmentObject(storage)
            }
            .sheet(item: Binding(get: { photos.conversion }, set: { _ in photos.closeConversion() })) { session in
                ConversionView(session: session, close: photos.closeConversion)
                    .interactiveDismissDisabled()
            }
            .environmentObject(photos)
            .environmentObject(storage)
            .environmentObject(folders)
            .tint(.teal)
            .onAppear { photos.scene(scenePhase) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                storage.refresh()
            }
            .onChange(of: scenePhase) { phase in
                photos.scene(phase)
                if phase != .active { folders.leaveForeground() }
                if phase == .active { storage.refresh() }
            }
        }
    }
}
