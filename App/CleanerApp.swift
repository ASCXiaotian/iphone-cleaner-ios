import SwiftUI

@main
@MainActor
struct CleanerApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var storage = StorageModel()
    @StateObject private var photos = PhotoModel()

    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack {
                    OverviewView()
                }
                .tabItem { Label("总览", systemImage: "internaldrive") }

                NavigationStack {
                    PhotosView()
                }
                .tabItem { Label("相册", systemImage: "photo.on.rectangle") }

                NavigationStack {
                    GuideList()
                }
                .tabItem { Label("向导", systemImage: "list.bullet.rectangle") }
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
            .tint(.teal)
            .onAppear { photos.scene(scenePhase) }
            .onChange(of: scenePhase) { phase in
                photos.scene(phase)
                if phase == .active { storage.refresh() }
            }
        }
    }
}
