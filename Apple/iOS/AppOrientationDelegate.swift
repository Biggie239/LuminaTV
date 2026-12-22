import OSLog
import UIKit

/// Weiche Orientierungssperre (B-815): normales iPhone nur Hochformat im Katalog, Querformat
/// nur im Player. Ist der Querformat-Schalter an, bleibt der Player im Querformat. Frei drehbar
/// sind iPad und das Duo-Innen-Display — das Duo nur im Simulator, erkannt am Scharnier.
///
/// **Zweite, unabhängige Aufgabe: die Hintergrund-Vollzugsmeldung.** Sie hat kein
/// SwiftUI-Gegenstück — `handleEventsForBackgroundURLSession` existiert ausschließlich als
/// `UIApplicationDelegate`-Methode. Das ist die dokumentierte technische Notwendigkeit für die
/// UIKit-Ausnahme; sie kommt in den bestehenden Delegate statt in einen zweiten.
///
/// **Dritte Aufgabe: Push-Empfang für den Geräteabgleich (B-860, ADR 0008 Punkt 7).** Auch das hat
/// kein SwiftUI-Gegenstück: Registrierung und stille Fernbenachrichtigungen laufen ausschließlich über
/// `UIApplicationDelegate`. Der Empfänger reagiert auf jede Datenbank-Nachricht der privaten Datenbank
/// (Änderungen der Zone `Presence` kommen unter dem Abo des SwiftData-Spiegels an, Spike 2026-11-03)
/// und stört den Spiegel nicht: Er verbraucht nichts, er liest nur nach.
final class AppOrientationDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Ausdrückliche Registrierung: Ohne sie kommen die stillen Nachrichten des Abos nicht an.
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

    /// **Der Completion-Handler wird auf jedem Pfad gerufen** — der Dienst garantiert genau einen Aufruf
    /// (fremde Nachricht sofort, eigene nach dem Abruf oder nach der Frist).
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

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        // UIKit ruft den Callback auf dem Main Thread auf.
        return MainActor.assumeIsolated {
            let traits = window?.traitCollection
                ?? UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first?.traitCollection
                ?? UITraitCollection()
            let isDuo = AppOrientationLock.windowIsDuo(window)
            let usesCompact = AppOrientationLock.usesCompactOrientationPolicy(
                horizontalSizeClass: traits.horizontalSizeClass,
                idiom: UIDevice.current.userInterfaceIdiom,
                isDuo: isDuo
            )
            let playerIsOpen = AppOrientationLock.allowsLandscapeWhilePlaying
            let locksToLandscape = AppOrientationLock.shouldLockPlayerToLandscape(
                usesCompactPolicy: usesCompact,
                isPlayerPresented: playerIsOpen,
                isSettingEnabled: PlayerAutoRotateSetting.isEnabled,
                isFoldActive: AppOrientationLock.windowHasActiveFold()
            )
            let mask = AppOrientationLock.supportedOrientations(
                usesCompactPolicy: usesCompact,
                playerAllowsLandscape: playerIsOpen,
                locksToLandscape: locksToLandscape
            )
            // B-779: Dieser Aufruf IST der Beleg, dass UIKit den neuen Erlaubnis-Satz
            // gerade abholt. Eine hinterlegte Dreh- oder Rückkehrabsicht wird genau hier
            // eingelöst — vorher lehnt UIKit sie gegen den zwischengespeicherten alten Satz ab
            // (am Gerät gemessen, siehe `AppOrientationLock`).
            AppOrientationLock.orientationMaskWasVended(mask)
            return mask
        }
    }

    /// iOS hat die App aufgeweckt, weil eine Hintergrund-Sitzung Meldungen hat.
    ///
    /// Der Handler wird bewusst **nicht** hier aufgerufen: Erst wenn alles Aufgelaufene
    /// verarbeitet und gespeichert ist, quittiert der Coordinator über den Marker im
    /// Ereignisstrom. Eine fremde Kennung quittieren wir sofort — sie gehört uns nicht.
    ///
    /// **Nicht hinter dem SwiftUI-Freigabe-Gate, aber hinter dem Reset-Tor (B-897).** Dieser
    /// UIApplicationDelegate-Rückruf kann feuern, bevor `AppEntryView`/`AppResetController`
    /// überhaupt einen View-Baum aufgebaut haben — Apple gibt für die Meldung ein festes
    /// Zeitbudget vor, das Abwarten der Oberfläche würde es riskieren. Die frühere Begründung
    /// „sicher, weil die Schreib-Trichter sperren“ trug nicht: `ActivityQuiesce` lebt nur im
    /// Prozess und ist in einem frischen Hintergrund-Prozess nie gesetzt. Deshalb prüft der
    /// Download-Dienst den Reset-Zettel selbst, bevor er den Container lädt
    /// (`loadContainerUnlessResetPending`); verweigert er, quittiert er den Handler sofort.
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        // UIKit reicht den Handler ohne `Sendable`-Zusage herein, ruft diese Methode aber
        // ausschließlich auf dem Main-Thread — und aufgerufen wird er von uns ebenfalls nur
        // dort. Die Kapsel macht genau diese Begründung sichtbar, statt die Isolation
        // großflächig aufzuweichen.
        let box = MainActorHandlerBox(completionHandler)
        let handler: @Sendable () -> Void = {
            Task { @MainActor in box.callAsFunction() }
        }
        // B-744: Zwei Sitzungsfamilien, eine Weiche. Die Playlist-Sitzung zuerst zu fragen ist
        // beliebig — die Kennungen sind disjunkt; wichtig ist nur, dass eine unbekannte Kennung
        // NICHT still geschluckt wird. Ein nicht gerufener Handler hält die App für unfertig.
        if PlaylistTransferService.shared.handleBackgroundEvents(
            identifier: identifier, handler: handler
        ) {
            return
        }
        guard DownloadService.shared.handleBackgroundEvents(
            identifier: identifier, handler: handler
        ) else {
            completionHandler()
            return
        }
    }
}

private let presenceDelegateLogger = Logger(subsystem: "de.lokalwerk.iptv", category: "App.PresencePush")

/// Trägt den Handler einer stillen Fernbenachrichtigung über die Isolationsgrenze (wie
/// `MainActorHandlerBox`; UIKit ruft die Methode auf dem Main-Thread, aufgerufen wird er dort wieder).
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

/// Trägt einen UIKit-Rückrufhandler über die Isolationsgrenze.
///
/// `@unchecked Sendable` mit engem Geltungsbereich: Der Handler wird auf dem Main-Thread
/// entgegengenommen und ausschließlich auf dem Main-Actor wieder aufgerufen. Ohne diese Kapsel
/// müsste die Isolation an der Aufrufstelle aufgeweicht werden — hier steht die Begründung an
/// genau einer Stelle und gilt nur für sie.
private struct MainActorHandlerBox: @unchecked Sendable {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @MainActor
    func callAsFunction() {
        handler()
    }
}
