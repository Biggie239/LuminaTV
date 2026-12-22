import Foundation
import SwiftData
import SwiftUI
import IPTVModels
import IPTVMetadata
import IPTVSync

/// Zähler für einen Wiederanlauf der Quellen-Naht nach einem gescheiterten oder überholten Quellenlesen.
/// Als `@MainActor`-Objekt `Sendable`, sodass auch der Löschbeobachter denselben
/// Wiederanlauf auslöst, ohne die ganze View zu erfassen.
@MainActor
@Observable
final class EpisodeSegmentSyncRetry {
    private(set) var count = 0

    func trigger() { count &+= 1 }
}

/// Ausgang eines Abgleichs an der Quellen-Naht: Nur „erledigt“ beendet die Wiederholung.
enum EpisodeSegmentSourceSyncResult: Equatable {
    /// Kein Dienst (Testmodus): nichts zu tun.
    case skipped
    /// Bestätigte Liste veröffentlicht, Räumung vollständig.
    case settled(purged: Int)
    /// Die Quellen ließen sich nicht lesen: Jede Quelle ist zu (unbestätigt).
    case readFailed
    /// Liste veröffentlicht, aber Inventar oder Löschen scheiterten: Zeilen können stehen geblieben sein.
    case purgeIncomplete(purged: Int)

    var isSettled: Bool {
        switch self {
        case .skipped, .settled: true
        case .readFailed, .purgeIncomplete: false
        }
    }
}

/// Ausgang eines Phasenwechsels (`EpisodeSegmentSourceSync.phaseChanged`).
enum EpisodeSegmentPhaseOutcome: Equatable {
    /// Hintergrund betreten: Das Fenster ist zu.
    case closed
    /// Das Fenster war schon offen (`.active` ↔ `.inactive`): keine Lesung, nichts geändert.
    case unchanged
    /// Hintergrund verlassen, Quellen bestätigt gelesen: Das Fenster ist offen, die Liste frisch.
    case reopened
    /// Hintergrund verlassen, aber die Quellen ließen sich nicht lesen: Das Fenster ist offen, jede Quelle zu.
    /// Der Aufrufer löst einen Wiederanlauf der Naht aus.
    case readFailed
}

/// **Die Quellen-Naht des Abschnitts-Dienstes** (B-907 PR 5b, Grenzliste Zeile 22): Wird eine Quelle entfernt,
/// verschwinden auch ihre gespeicherten Zeitmarken. `EpisodeSegmentSourceSyncModifier` ruft das je Änderung der
/// Quellenliste und beim Wechsel der Phase und wiederholt es, solange der Abgleich nicht erledigt ist.
///
/// **Ein Fenster, ein Schritt** (Neuaufbau): Die Quellenliste ist Teil des Freigabefensters
/// (`EpisodeSegmentClearance`). **Lesen und Veröffentlichen sind ein synchroner Schritt auf dem Hauptakteur ohne
/// `await` dazwischen**; zwei Abgleiche können sich darin nicht überholen, der letzte Schritt trägt immer die
/// jüngste Lesung. Gelesen wird aus der **Datenbank**, nicht aus der View-Liste (`@Query`), die beim ersten Aufbau
/// leer sein kann — eine leere Liste räumte sonst alles. **Scheitert das Lesen, ist jede Quelle zu** (`nil`):
/// Öffnen kann nur eine erfolgreiche Lesung. Vorab schließt `reconcile` nur die Quellen, die **nicht mehr in der
/// View-Liste** stehen; lebende Quellen bleiben offen, damit die Rückkehr aus Bild-in-Bild
/// nicht kurz schließt. Ohne Dienst (Testmodus) ist die Naht leer.
enum EpisodeSegmentSourceSync {
    /// Wartezeiten der Wiederholung nach einem nicht erledigten Lauf; danach ist Schluss (der nächste Wechsel in den
    /// Vordergrund oder eine neue Quellenliste versucht es erneut).
    static let retryDelays: [Duration] = [.seconds(5), .seconds(30), .seconds(120)]

    /// Die Kennungen aller vorhandenen Quellen, frisch aus dem Speicher (eigener Kontext, nur die Kennung).
    static func liveSourceIDs(in container: ModelContainer) throws -> Set<UUID> {
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<Source>()
        descriptor.propertiesToFetch = [\.id]
        return Set(try context.fetch(descriptor).map(\.id))
    }

    /// **Der Phasenwechsel** (synchron, ohne View testbar): `.background` schließt das Fenster. Beim Verlassen des
    /// Hintergrunds werden die Quellen **synchron** gelesen und **im selben Schritt** mit dem Öffnen geprüft und
    /// gesetzt (`enterForeground(confirmedSources:ifVersion:)`) — das Fenster kann so weder mit einer älteren Liste
    /// noch mit einem durch lokales Löschen überholten Lesestand öffnen. Zwischen `.active`
    /// und `.inactive` (Systemdialog) liest nichts: Das Fenster ist schon offen.
    @MainActor
    static func phaseChanged(
        to phase: ScenePhase,
        clearance: EpisodeSegmentClearance?,
        readLiveSourceIDs: () throws -> Set<UUID>
    ) -> EpisodeSegmentPhaseOutcome {
        guard let clearance else { return .unchanged }
        guard phase != .background else {
            clearance.enterBackground()
            return .closed
        }
        guard clearance.isInBackground else { return .unchanged }
        let token = clearance.beginSourceRead()
        let live = try? readLiveSourceIDs()
        let opened = clearance.enterForeground(confirmedSources: live, ifVersion: token)
        return opened ? .reopened : .readFailed
    }

    /// **Gemeinsame Quellenbestätigung** für Abgleich und Lösch-Fehlerpfad: Erfasst die
    /// Lösch-Version vor dem Lesen, liest synchron aus der Datenbank und veröffentlicht nur bei unveränderter Version.
    /// `nil`: Lesen gescheitert (dann alle Quellen zu) oder Stand durch paralleles Löschen überholt (dann bleibt der
    /// bestehende Zustand erhalten, gelöschte Quellen bleiben zu) — der Aufrufer stößt den Wiederanlauf an.
    @MainActor
    static func confirmSources(
        clearance: EpisodeSegmentClearance,
        readLiveSourceIDs: () throws -> Set<UUID>
    ) -> Set<UUID>? {
        let token = clearance.beginSourceRead()
        guard let live = try? readLiveSourceIDs() else {
            clearance.publishSources(nil)
            return nil
        }
        guard clearance.publishSources(live, ifVersion: token) else { return nil }
        return live
    }

    /// Ein Abgleich: lebende Quellen aus der Datenbank lesen und versionsgeprüft veröffentlichen — **ein** synchroner
    /// Schritt —, danach `purgeRemovedSources`. `viewSourceIDs`: die Quellen der Oberfläche; was dort fehlt, ist schon
    /// vor dem Lesen zu (K1).
    @MainActor
    static func reconcile(
        service: EpisodeSegmentService?,
        clearance: EpisodeSegmentClearance?,
        viewSourceIDs: Set<UUID>? = nil,
        readLiveSourceIDs: () throws -> Set<UUID>
    ) async -> EpisodeSegmentSourceSyncResult {
        guard let service, let clearance else { return .skipped }
        if let viewSourceIDs { clearance.restrictSources(to: viewSourceIDs) }
        // Kein `await` zwischen Lesen und Veröffentlichen.
        guard let live = confirmSources(clearance: clearance, readLiveSourceIDs: readLiveSourceIDs) else {
            return .readFailed
        }
        let purge = await service.purgeRemovedSources(known: live)
        return purge.isComplete ? .settled(purged: purge.purged) : .purgeIncomplete(purged: purge.purged)
    }

    /// Wie `reconcile`, aber bei einem nicht erledigten Lauf gedeckelt wiederholt. Das Warten ist abbrechbar und
    /// gehört zur aufrufenden Aufgabe (kein eigener Task); ein Abbruch beendet die Wiederholung mit dem letzten
    /// Ergebnis. Nach einem Abbruch läuft **kein** weiterer Abgleich, auch wenn der Schlaf normal zurückkehrt, und
    /// es wird **nichts** gemerkt: Den Abschluss setzt allein der Aufrufer.
    @MainActor
    static func reconcileWithRetry(
        service: EpisodeSegmentService?,
        clearance: EpisodeSegmentClearance?,
        viewSourceIDs: Set<UUID>? = nil,
        delays: [Duration] = retryDelays,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        readLiveSourceIDs: () throws -> Set<UUID>
    ) async -> EpisodeSegmentSourceSyncResult {
        var result = await reconcile(
            service: service, clearance: clearance, viewSourceIDs: viewSourceIDs, readLiveSourceIDs: readLiveSourceIDs
        )
        for delay in delays where !result.isSettled {
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return result }
            do { try await sleep(delay) } catch { return result }
            guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return result }
            result = await reconcile(
                service: service, clearance: clearance, viewSourceIDs: viewSourceIDs,
                readLiveSourceIDs: readLiveSourceIDs
            )
        }
        return result
    }

    /// **Der Auslöser** (ohne View testbar): Jeder Anstoß — neue Quellenliste, Wechsel der Phase, Wiederanlauf nach
    /// einem gescheiterten Öffnen — gleicht vollständig neu ab; es gibt keine Marke „Liste schon erledigt“. Er läuft
    /// **in jeder Phase**: Eine im Hintergrund entfernte Quelle (lokal oder per iCloud) wird dort lokal geräumt und
    /// geschlossen — Löschen ist lokal, nur Abfragen im Hintergrund sind verboten. `nil`: schon beim Eintritt
    /// abgebrochen (eine neuere Aufgabe hat übernommen).
    ///
    /// **Benannte Grenze:** Ein abgebrochener alter Lauf, dessen `purgeRemovedSources` im Dienst-Actor noch läuft,
    /// räumt mit seiner alten Liste. Das kann zwischengespeicherte Zeitmarken einer gerade wieder hinzugefügten
    /// Quelle löschen. Das ist nur ein Cache-Verlust, nie eine Freigabe: Die Quelle bleibt offen (Test D2).
    @MainActor
    static func run(
        service: EpisodeSegmentService?,
        clearance: EpisodeSegmentClearance?,
        viewSourceIDs: Set<UUID>? = nil,
        delays: [Duration] = retryDelays,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        readLiveSourceIDs: () throws -> Set<UUID>
    ) async -> EpisodeSegmentSourceSyncResult? {
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return nil }
        return await reconcileWithRetry(
            service: service, clearance: clearance, viewSourceIDs: viewSourceIDs, delays: delays, sleep: sleep,
            readLiveSourceIDs: readLiveSourceIDs
        )
    }

    /// Der Löschweg einer Quelle: Vor dem Lösch-Commit schließt er die Quelle im
    /// Fenster; ein gescheitertes Löschen bestätigt die Liste über dieselbe versionsgeprüfte Bestätigung
    /// (`confirmSources`) neu aus dem tatsächlichen Bestand. Scheitert dieses Lesen oder wird es durch eine weitere
    /// Löschung überholt, stößt `onNeedsRetry` denselben gedeckelten Wiederanlauf an wie ein gescheitertes Öffnen.
    static func deletionObserver(
        clearance: EpisodeSegmentClearance?,
        container: ModelContainer,
        prefetch: EpisodeSegmentDownloadPrefetch? = nil,
        readLiveSourceIDs: (@Sendable () throws -> Set<UUID>)? = nil,
        onNeedsRetry: @escaping @MainActor @Sendable () -> Void = {}
    ) -> SourceDeletionObserver {
        let reader: @Sendable () throws -> Set<UUID> = readLiveSourceIDs ?? { try liveSourceIDs(in: container) }
        return SourceDeletionObserver { event in
            guard let clearance else { return }
            switch event {
            case .willDelete(let id):
                clearance.closeSource(id)
                prefetch?.revoke(sourceID: id)
            case .didEnd(let id, let succeeded):
                clearance.releaseSource(id)
                // Gescheitert: Der Bestand ist maßgeblich. Lesen und Veröffentlichen laufen über dieselbe
                // versionsgeprüfte Regel wie `reconcile`; ein Fehlschlag oder überholter Stand stößt die Naht an.
                guard !succeeded else { return }
                Task { @MainActor in
                    if confirmSources(clearance: clearance, readLiveSourceIDs: reader) == nil {
                        onNeedsRetry()
                    }
                }
            }
        }
    }
}

/// Der Auslöser der Naht in `AppRootView`: bei jeder Änderung der Quellenliste, beim Wechsel der Phase und nach
/// einem gescheiterten Öffnen (Zähler `episodeSegmentReopenRetry`). Die View ruft nur `EpisodeSegmentSourceSync.run`.
/// Eigene Aufgabe, damit die Wiederholung die übrigen Abgleiche der View (Plakat-Kopf, Beliebt, Katalog-Cache)
/// nicht aufhält. Die Phase steht nur als Neustart-Schlüssel im Trigger; der Lauf selbst hängt nicht an ihr.
private struct EpisodeSegmentSourceSyncModifier: ViewModifier {
    let sourceIDs: [UUID]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.episodeSegmentService) private var service
    @Environment(\.episodeSegmentClearance) private var clearance
    @Environment(\.episodeSegmentReopenRetry) private var reopenRetry

    private struct Trigger: Hashable {
        let sourceIDs: [UUID]
        let phase: ScenePhase
        let retry: Int
    }

    func body(content: Content) -> some View {
        // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe den Abgleich der Zeitmarken aus (B-985).
        content.restartingTask(id: Trigger(sourceIDs: sourceIDs, phase: scenePhase, retry: reopenRetry)) {
            let container = modelContext.container
            _ = await EpisodeSegmentSourceSync.run(
                service: service, clearance: clearance, viewSourceIDs: Set(sourceIDs),
                readLiveSourceIDs: { try EpisodeSegmentSourceSync.liveSourceIDs(in: container) }
            )
        }
    }
}

extension View {
    /// B-907 PR 5b: Gleicht die Zeitmarken-Tabelle und die Freigabe der Quellen mit der Quellenliste ab.
    func episodeSegmentSourceSync(sourceIDs: [UUID]) -> some View {
        modifier(EpisodeSegmentSourceSyncModifier(sourceIDs: sourceIDs))
    }
}
