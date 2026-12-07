import LocalAuthentication
import SwiftUI

@main
struct HeartSpaceApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        Diag.launch()
    }

    var body: some Scene {
        WindowGroup { RootView() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iOS wakes the app when the background model download has news.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        Diag.log("background download events")
        ModelDownloader.shared.backgroundCompletion = completionHandler
        ModelDownloader.shared.reconnect()
    }
}

/// Covers the app in the app switcher, and optionally locks it behind Face ID.
struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var unlocked = false
    @State private var session = SessionModel()
    private var store = Store.shared

    var body: some View {
        ZStack {
            SessionView(session: session)
            if scenePhase != .active || (store.faceIDLock && !unlocked) {
                PrivacyCover(locked: store.faceIDLock && !unlocked, unlock: unlock)
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, !session.active { unlocked = false }
            if phase == .active, store.faceIDLock, !unlocked { unlock() }
        }
        .task {
            if store.faceIDLock { unlock() }
            Diag.log("ui ready")
            await Task.detached { AudioService.recoverInterruptedSessions() }.value
            ModelDownloader.shared.reconnect()
        }
    }

    private func unlock() {
        let ctx = LAContext()
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock HeartSpace") { ok, _ in
            Task { @MainActor in if ok { unlocked = true } }
        }
    }
}

struct PrivacyCover: View {
    var locked: Bool
    var unlock: () -> Void
    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 20) {
                Image(systemName: "heart.fill").font(.system(size: 56)).foregroundStyle(Theme.heart)
                if locked {
                    Button("Unlock", action: unlock).buttonStyle(.borderedProminent).tint(Theme.heart)
                }
            }
        }
    }
}

enum Theme {
    static let background = LinearGradient(
        colors: [Color(red: 0.05, green: 0.09, blue: 0.08), Color(red: 0.09, green: 0.05, blue: 0.10)],
        startPoint: .top, endPoint: .bottom)
    static let heart = Color(red: 0.42, green: 0.85, blue: 0.62)
    static let warm = Color(red: 0.95, green: 0.62, blue: 0.70)
}
