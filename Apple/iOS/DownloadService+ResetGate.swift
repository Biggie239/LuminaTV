import Foundation
import os
import SwiftData
import IPTVDownloads
import IPTVSync

/// Wie ein Ladeversuch des Dienstes ausging (B-897).
enum DownloadContainerLoad {
    case loaded(ModelContainer)
    /// Ein Reset-Zettel verlangt im Vordergrund eine Entscheidung — kein Container, kein Transport.
    case refused(AppResetLoadGate.Reason)
    case failed
}

/// Was ein gescheiterter oder verweigerter Erstaufbau abräumt — in einem Sperrabschnitt entnommen.
struct DownloadFailedStart {
    var waiters: [CheckedContinuation<DownloadCoordinator?, Never>] = []
    var completions: [@Sendable () -> Void] = []
}

extension DownloadService.State {
    /// Entnimmt alles, was auf diesen Aufbau wartet — Wartende, die beim Dienst gehaltenen Handler und
    /// über `takeTransportCompletions` die beim Transport gehaltenen. Nur der eigene Lauf (`runID`)
    /// räumt: Ein überholter Rückruf darf einem neueren Aufbau nichts wegnehmen.
    ///
    /// **Alles im selben Sperrabschnitt, in dem `pipeline` fällt**: Erst danach kann
    /// ein neuer Weckruf einen Aufbau starten. Ein Handler, den er ablegt, gehört diesem neuen Lauf
    /// und darf vom alten nicht vorzeitig quittiert werden.
    mutating func takeFailedStart(
        runID: UUID,
        takeTransportCompletions: () -> [@Sendable () -> Void] = { [] }
    ) -> DownloadFailedStart {
        guard pipeline?.runID == runID else { return DownloadFailedStart() }
        pipeline = nil
        let taken = DownloadFailedStart(
            waiters: readyWaiters,
            completions: Array(pendingCompletions.values) + takeTransportCompletions()
        )
        readyWaiters = []
        pendingCompletions = [:]
        return taken
    }
}

extension DownloadService {
    /// **Die einzige Stelle des Dienstes, die den Container lädt** (B-897).
    ///
    /// Der Dienst läuft auch ohne Oberfläche an (System-Weckruf für die Hintergrund-Sitzungen) und
    /// erreicht dann `AppResetController.checkMarkerAtStart()` nie. Liegt ein Zettel, der dort eine
    /// Entscheidung verlangte, öffnet er deshalb nichts: Sonst schriebe er in den halb geräumten
    /// Bestand, und der lebende Container verbaute das Notlöschen (`containerAlreadyLive`).
    func loadContainerUnlessResetPending() async -> DownloadContainerLoad {
        if case .closed(let reason) = await Self.resetLoadDecision() {
            downloadGateLogger.notice("download-start outcome=refused reason=\(reason.rawValue, privacy: .public)")
            return .refused(reason)
        }
        do {
            return .loaded(try await ModelContainerBootstrap.shared.load())
        } catch {
            return .failed
        }
    }

    /// Räumt einen gescheiterten oder verweigerten Erstaufbau ab: Wartende bekommen `nil`, jeder
    /// gehaltene System-Handler wird quittiert — auch die, die schon beim Transport liegen.
    ///
    /// **Quittieren statt halten:** Ohne Koordinator liest niemand den Schlussmarker der Sitzung;
    /// ein gehaltener Handler bliebe offen, bis irgendwann ein Aufbau gelingt, und das System hielte
    /// die App so lange für unfertig. Nicht abgeholte Meldungen stellt iOS der nächsten Sitzung mit
    /// derselben Kennung zu; was dann keine Zeile mehr hat, räumt der Startabgleich.
    /// Bewusst nicht über `pipelineStopped`: Gegen einen liegenden Zettel liefen Wiederanläufe nur
    /// leer.
    func abandonInitialStart(runID: UUID) async {
        // Sperrreihenfolge: Dienst, dann Transport. Der Transport kennt den Dienst nicht und nimmt
        // dessen Sperre nie.
        let taken = state.withLock { state in
            let transport = state.transport
            return state.takeFailedStart(runID: runID) {
                transport?.takeAllBackgroundCompletions() ?? []
            }
        }
        for waiter in taken.waiters { waiter.resume(returning: nil) }
        guard !taken.completions.isEmpty else { return }
        await MainActor.run {
            for completion in taken.completions { completion() }
        }
    }

    /// Leitsatz aus dem Plan: offen genau dann, wenn der Start-Check ohne Arbeit freigäbe.
    static func resetLoadDecision() async -> AppResetLoadGate.Decision {
        await AppResetLoadGate.decision(peek: appResetProductionPeek()) {
            await MainActor.run { ownedResetMarker(from: makeAppResetMarkerLocation()) }
        }
    }

    /// Dieselbe Lesart wie `checkMarkerAtStart()`: `load()` mit Kennung, Fehler sind keine Antwort.
    static func ownedResetMarker(from lookup: AppResetMarkerLookup) -> AppResetLoadGate.OwnedMarker {
        switch lookup {
        case .identityUnavailable:
            return .identityUnavailable
        case .locationUnavailable:
            return .locationUnavailable
        case .ready(let location):
            do {
                return .state(try location.store.load())
            } catch {
                return .unreadable
            }
        }
    }
}

private let downloadGateLogger = Logger(subsystem: "de.lokalwerk.iptv", category: "Downloads.ResetGate")
