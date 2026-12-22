import Foundation
import IPTVSync

/// Lage, wenn der Reset die Datenbank braucht und sie nicht startet (B-886). Reine Werte — die
/// Karte und der Controller leiten daraus ab, was angeboten wird.
struct AppResetStoreUnavailable: Equatable {
    /// Was über den Fortschritt-Zettel bekannt ist. Direkt über den Zettel-Speicher gelesen,
    /// ohne Engine — die bräuchte selbst die Datenbank.
    enum Marker: Equatable {
        /// Ein Reset ist unterbrochen.
        case running(AppResetPersistedState)
        /// Kein laufender Zettel: Der Reset aus den Einstellungen konnte gar nicht beginnen.
        case idle
        /// Der Zettel ist da, aber nicht lesbar; der Scope ist unbekannt.
        case unreadable
    }

    let marker: Marker
    /// Wie oft „Wiederholen" auf dieser Karte schon gescheitert ist.
    let failedRetries: Int
    /// Im Prozess lebte schon ein Container — dann wird nie gelöscht (die Dateien sind offen).
    let containerWasLive: Bool

    /// Ein Marker-Lesestand wird zur Kartenlage: laufend, still oder unlesbar.
    static func marker(from load: () throws -> AppResetPersistedState) -> Marker {
        do {
            let state = try load()
            return state.isRunning ? .running(state) : .idle
        } catch {
            return .unreadable
        }
    }
}

/// Was die Karte zeigt (B-886). Ohne Seiteneffekt, deshalb per Hosted-Test abgedeckt.
struct AppResetStoreUnavailableOffer: Equatable {
    /// Wie die Gerätedaten beim Notlöschen behandelt werden — Grundlage der Warnsätze.
    enum Consequence: Equatable {
        /// Bekannter Scope: Der iCloud-Abgleich bleibt danach aus (Nutzerentscheid F1).
        case syncStaysOff(cloudDeletionWanted: Bool)
        /// Zettel unlesbar: Werkszustand, der Abgleich ist danach wieder an (Nutzerentscheid F2).
        case factoryState
    }

    let isRemoteRun: Bool
    /// Kein laufender Zettel: Es wurde nichts gelöscht; „Abbrechen" führt zurück in die App.
    let allowsCancel: Bool
    let offersEmergencyWipe: Bool
    let policy: AppResetEmergencyPolicy?
    let consequence: Consequence?

    init(_ lage: AppResetStoreUnavailable) {
        switch lage.marker {
        case .running(let state):
            isRemoteRun = state.scope?.remoteNumber != nil
            allowsCancel = false
            let policy = state.emergencyWipe ?? .forInterruptedRun(scope: state.scope)
            self.policy = policy
            // Aus der Policy, nicht aus dem Scope: Ein überschriebener unlesbarer Zettel trägt
            // keinen Scope mehr, aber weiter die Werkszustand-Policy.
            if !policy.keepsCloudSyncDisabled {
                consequence = .factoryState
            } else if case .own = state.scope {
                consequence = .syncStaysOff(cloudDeletionWanted: true)
            } else {
                consequence = .syncStaysOff(cloudDeletionWanted: false)
            }
        case .unreadable:
            isRemoteRun = false
            allowsCancel = false
            policy = .unreadableMarker
            consequence = .factoryState
        case .idle:
            isRemoteRun = false
            allowsCancel = true
            policy = nil
            consequence = nil
        }
        // Erst nach einem gescheiterten Wiederholen (schließt vorübergehende Ladefehler aus) und
        // nie unter einem lebenden Container.
        offersEmergencyWipe = policy != nil && lage.failedRetries >= 1 && !lage.containerWasLive
    }
}
