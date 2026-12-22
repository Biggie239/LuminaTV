import Foundation
import IPTVModels
import Observation
import SwiftUI

/// Der Vorab-Satz vor der Systemabfrage „Lokales Netzwerk“ (B-860 PR 3b, Nutzerentscheid F-B1/F-B2).
///
/// **Wann:** nur beim ersten Start mit Verbindungsgrenze 1 **und** wenn iCloud ein anderes eigenes Gerät
/// kennt — nie beim App-Start, nie für Einzelgeräte-Nutzer. **Einmal je Gerät:** Nach „Weiter“ merkt sich
/// `UserDefaults`, dass der Satz gezeigt wurde; erst danach startet der Browser und löst die Systemabfrage aus.
///
/// Der Wiedergabestart wartet auf die Antwort (dieselbe Mechanik wie die anderen Rückfragen vor dem Start), damit
/// Vorab-Satz, Systemabfrage und ein folgender Hinweis nacheinander kommen und sich nicht überlagern.
@MainActor
@Observable
final class LocalNetworkConsent {
    static let shared = LocalNetworkConsent()

    /// Schlüssel des Geräte-Merkers.
    nonisolated static let defaultsKey = "presence.localNetworkIntroShown"

    /// Wurde der Vorab-Satz auf diesem Gerät schon beantwortet?
    nonisolated static var introShown: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    private(set) var isPromptPending = false
    /// Wie viele Player-Oberflächen sichtbar sind: Dann zeigt der Player den Satz, sonst die Wurzel.
    private(set) var visiblePlayers = 0
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Wird nach „Weiter“ gerufen (der Dienst startet den Link).
    var onAcknowledged: (@Sendable () -> Void)?

    func playerAppeared() { visiblePlayers += 1 }
    func playerDisappeared() { visiblePlayers = max(0, visiblePlayers - 1) }

    /// Zeigt den Satz (falls er noch aussteht) und kehrt erst nach „Weiter“ zurück. Ein abgebrochener Aufruf
    /// kehrt ohne Antwort zurück; der Satz bleibt dann stehen und gilt weiter.
    ///
    /// **Der Satz erscheint nur unter gültiger Startfreigabe** (B-907 PR 3b, S4): `isPromptPending` wird
    /// atomar in `performIfValid` gesetzt. Ist die Freigabe widerrufen, kehrt der Aufruf sofort zurück.
    /// Ein bereits offener Satz bleibt stehen (benannte Grenze).
    func presentAndWait(permit: PlaybackStartPermit) async {
        guard !Self.introShown else { return }
        guard permit.performIfValid({ isPromptPending = true }) else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { waiters[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: id)?.resume() }
        }
    }

    /// Zeigt den Satz, ohne zu warten (Download-Einreihen).
    func present() {
        guard !Self.introShown else { return }
        isPromptPending = true
    }

    func acknowledge() {
        UserDefaults.standard.set(true, forKey: Self.defaultsKey)
        isPromptPending = false
        let pending = waiters
        waiters = [:]
        for continuation in pending.values { continuation.resume() }
        onAcknowledged?()
    }
}

/// Wo ein Alert hängt: Ist ein Player sichtbar, gehört der Satz auf ihn (die Wurzel dahinter kann keinen zeigen).
enum LocalNetworkConsentHost {
    case root
    case player
}

private struct LocalNetworkConsentAlert: ViewModifier {
    let host: LocalNetworkConsentHost
    private let consent = LocalNetworkConsent.shared

    private var isPresented: Bool {
        guard consent.isPromptPending else { return false }
        let playerVisible = consent.visiblePlayers > 0
        return host == .player ? playerVisible : !playerVisible
    }

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear
                    .alert(
                        "LuminaTV sucht deine anderen Geräte im WLAN, damit sie sich nicht gegenseitig stören.",
                        isPresented: Binding(get: { isPresented }, set: { _ in })
                    ) {
                        Button("Weiter") { consent.acknowledge() }
                    }
            }
            .onAppear { if host == .player { consent.playerAppeared() } }
            .onDisappear { if host == .player { consent.playerDisappeared() } }
    }
}

extension View {
    /// Der Vorab-Satz zu „Lokales Netzwerk“ (siehe `LocalNetworkConsent`).
    func localNetworkConsentAlert(host: LocalNetworkConsentHost) -> some View {
        modifier(LocalNetworkConsentAlert(host: host))
    }
}
