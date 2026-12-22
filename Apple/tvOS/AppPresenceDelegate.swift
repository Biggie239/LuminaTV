import OSLog
import UIKit

/// App-Delegate der Apple TV — **dokumentierte UIKit-Ausnahme** (B-860, ADR 0008 Punkt 7).
///
/// Registrierung für Fernbenachrichtigungen und der Empfang stiller Nachrichten existieren
/// ausschließlich als `UIApplicationDelegate`-Methoden; SwiftUI bietet dafür kein Gegenstück. Der
/// Delegate tut nur das und reicht jede Nachricht an `PresenceService` weiter. Er ist auf tvOS die
/// einzige UIKit-Stelle (auf iOS übernimmt das der bestehende `AppOrientationDelegate`).
///
/// Das Apple TV meldet seit PR 2c seine **Wiedergabe** (`PlaybackPresencePublisher`, Grenze-1-Konto) und
/// kann dabei verdrängt werden. Eine dauerhafte Abruf-Schleife gibt es weiterhin nicht: Der Dienst
/// fragt nur nach, solange hier gespielt wird, bei Vordergrund und bei jeder Nachricht.
final class AppPresenceDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MainActor.assumeIsolated { application.registerForRemoteNotifications() }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        // Nur die Größe — der Token selbst gehört in kein Protokoll.
        presenceDelegateLogger.notice("Push registriert, Token-Bytes: \(deviceToken.count, privacy: .public)")
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        presenceDelegateLogger.error(
            "Push-Registrierung fehlgeschlagen, Code: \((error as NSError).code, privacy: .public)"
        )
    }

    /// **Der Completion-Handler wird auf jedem Pfad gerufen** — der Dienst garantiert genau einen Aufruf.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let box = FetchResultHandlerBox(completionHandler)
        PresenceService.shared.handleRemoteNotification(userInfo: userInfo) { outcome in
            let result: UIBackgroundFetchResult = switch outcome {
            case .completed: .newData
            case .failed: .failed
            case .skipped: .noData
            }
            Task { @MainActor in box.call(result) }
        }
    }
}

private let presenceDelegateLogger = Logger(subsystem: "de.lokalwerk.iptv", category: "App.PresencePush")

/// Trägt den Handler einer stillen Fernbenachrichtigung über die Isolationsgrenze (UIKit ruft die
/// Methode auf dem Main-Thread, aufgerufen wird er dort wieder).
private struct FetchResultHandlerBox: @unchecked Sendable {
    private let handler: (UIBackgroundFetchResult) -> Void

    init(_ handler: @escaping (UIBackgroundFetchResult) -> Void) {
        self.handler = handler
    }

    @MainActor
    func call(_ result: UIBackgroundFetchResult) {
        handler(result)
    }
}
