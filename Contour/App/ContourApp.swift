import SwiftData
import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The first unlock after a restart: a store that could not open while the phone was locked opens now, so
    /// recording resumes without the person having to tap Retry.
    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        MainActor.assumeIsolated {
            let model = AppModel.shared
            if model.storageError != nil { model.retryStorage() } else { model.retryHealth() }
        }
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

    /// The "storage" screenshot shows the unavailable screen over a working store.
    private var previewStorageError: String? {
        model.launchScreen == "storage" ? "The file couldn't be opened because the iPhone is locked." : nil
    }

    var body: some Scene {
        WindowGroup {
            if let error = model.storageError ?? previewStorageError {
                StorageUnavailableView(error: error) { model.retryStorage() }
                    .environment(model)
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

/// Shown when the timeline's store can't open (usually the first minutes after a restart, before the first unlock):
/// what is paused, what to do, and Retry. Dark and in Red Hat like the rest of the app.
struct StorageUnavailableView: View {
    let error: String
    let retry: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Theme.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text("Timeline unavailable")
                    .font(Theme.display(28, .semibold))
                    .foregroundStyle(Theme.primary)
                    .accessibilityAddTraits(.isHeader)
                Text("Recording, changes and file transfers are paused. Unlock your iPhone, then retry.")
                    .font(Theme.sans(16))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(error)
                    .font(Theme.sans(13))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: retry) {
                Text("Retry")
                    .font(Theme.sans(16, .semibold))
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 50)
                    .background(Capsule().fill(Theme.accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressScale())
            .padding(.top, 8)
            Spacer()
            Spacer()
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.sheet.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .modifier(DynamicTypeRoot())
        .task { await markScreenshotReady() }
    }

    /// Tells scripts/screenshots.sh the "storage" screen is up (the map's screens do this in `DayScene`).
    private func markScreenshotReady() async {
        guard model.launchScreen == "storage" else { return }
        try? await Task.sleep(for: .seconds(1))
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("contour-screen-ready")
        try? Data("storage".utf8).write(to: marker)
    }
}
