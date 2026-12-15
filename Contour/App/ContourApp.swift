import SwiftData
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        MainActor.assumeIsolated { AppModel.shared.retryHealth() }
    }

    /// Also runs when iOS relaunches the app in the background for a visit, a significant change or a region exit,
    /// so tracking resumes without the UI.
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        AppFont.register()
        MainActor.assumeIsolated {
            AppModel.shared.bootstrap()
        }
        return true
    }
}

@main
struct ContourApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            if let error = model.storageError {
                ContentUnavailableView {
                    Label("Timeline unavailable", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("Recording, changes and file transfers are paused. Unlock your iPhone and retry.\n\(error)")
                } actions: {
                    Button("Retry") { model.retryStorage() }
                }
            } else {
                MapTimelineView()
                    .id(model.storeID)
                    .environment(model)
                    .modelContainer(model.container)
                    .preferredColorScheme(.dark)
                    .tint(Theme.accent)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.sceneBecameActive()
            case .background: model.sceneEnteredBackground()
            default: break
            }
        }
    }
}
