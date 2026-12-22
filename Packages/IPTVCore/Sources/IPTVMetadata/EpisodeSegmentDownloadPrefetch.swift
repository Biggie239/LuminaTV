import Foundation
import IPTVModels
import Synchronization

/// **Vorab-Abruf von Abschnittsmarken beim Anlegen eines Serien-Downloads** (B-907 PR 6, Nutzerentscheid E1).
///
/// Ein Besitzer je geladenem App-Container (`AppBootstrapView`, neben `EpisodeSegmentService`). Jeder neu angelegte
/// Serien-Download mit verbindlicher, vertrauenswürdiger Referenz meldet sich hier mit seiner `downloadID` an. Der
/// Koordinator arbeitet seine Warteschlange **strikt nacheinander** (höchstens ein Download-Vorab-Abruf zugleich im
/// Dienst), damit eine ganze Staffel niemals die laufende Wiedergabe in der 1-Platz-Warteschlange des Dienstes
/// ausbremst.
///
/// **Widerruf und Schutzgrenzen:**
/// - **Download abgebrochen oder entfernt** (`revoke(downloadID:)`): entfernt aus der Warteschlange, widerruft eine
///   laufende Freigabe synchron und merkt sich die Kennung gedeckelt, damit auch ein verspätetes `enqueue` nach einem
///   sofortigen Abbruch nichts mehr startet.
/// - **Hintergrund, Jugendschutz-Wechsel, Reset/Abbau** (`revokeAll()`): leert die Warteschlange, widerruft den
///   laufenden Abruf synchron und erhöht `revokeAllEpoch`, sodass ein bereits unterwegs gestartetes Einreihen
///   (etwa eine laufende Staffelschleife) mit dem vorab erfassten `ifEpoch` atomar abgewiesen wird.
/// - **Quelle wird gelöscht** (`revoke(sourceID:)`): räumt wartende und laufende Abrufe dieser Quelle sofort.
/// - **Schalter aus, Offline, Hintergrund, Tagesdeckel, Pausen:** prüft zusätzlich der Dienst selbst unter der
///   Fenstersperre (`EpisodeSegmentService.perform`).
///
/// **Sperrreihenfolge:** Diese Sperre umschließt **nie** `permits.revoke()`, `task.cancel()` oder Aufrufe in den
/// Dienst — alle drei laufen erst nach dem Freigeben des Mutex. Kein Logger, keine Adresse, keine Nummer.
public final class EpisodeSegmentDownloadPrefetch: Sendable {
    /// Deckel gegen unbegrenztes Wachstum bei extrem langen Listen.
    static let maxQueue = 200
    /// Gedeckelte Liste zuletzt widerrufener Download-Kennungen (gegen Abbruch vor `enqueue`-Rückkehr).
    static let maxRevoked = 512

    private struct Entry {
        let downloadID: UUID
        let request: EpisodeSegmentRequest
        let generation: UInt64
    }

    private struct Active {
        let downloadID: UUID
        let sourceID: UUID
        let generation: UInt64
        let permits: EpisodeSegmentPermitSource
        var task: Task<Void, Never>?
    }

    private struct State {
        var queue: [Entry] = []
        var active: Active?
        var revokedOrder: [UUID] = []
        var revokedSet: Set<UUID> = []
        var nextGeneration: UInt64 = 0
        var revokeAllEpoch: UInt64 = 0

        mutating func recordRevoked(_ id: UUID) {
            guard revokedSet.insert(id).inserted else { return }
            revokedOrder.append(id)
            if revokedOrder.count > EpisodeSegmentDownloadPrefetch.maxRevoked {
                let oldest = revokedOrder.removeFirst()
                revokedSet.remove(oldest)
            }
        }
    }

    private let provider: any EpisodeSegmentProviding
    private let isEnabled: @Sendable () -> Bool
    private let state = Mutex(State())

    public init(
        provider: any EpisodeSegmentProviding,
        isEnabled: @escaping @Sendable () -> Bool = { true }
    ) {
        self.provider = provider
        self.isEnabled = isEnabled
    }

    deinit {
        revokeAll()
    }

    /// Aktuelle Epoche der Sammel-Widerrufe (`revokeAll`). Aufrufer erfassen sie vor dem Einreihen (bzw. einmal je
    /// Staffelschleife) und reichen sie an `enqueue` weiter — ein zwischenzeitlicher Hintergrund-, Sperr- oder
    /// Reset-Widerruf weist den verspäteten Nachzügler damit sicher ab.
    public func currentEpoch() -> UInt64 {
        state.withLock { $0.revokeAllEpoch }
    }

    /// Reiht einen Vorab-Abruf für genau einen neu angelegten Serien-Download ein. `false`: abgewiesen (keine
    /// Referenz, Schalter aus, überholte Epoche, bereits widerrufen, Duplikat oder Warteschlange voll).
    @discardableResult
    public func enqueue(
        downloadID: UUID,
        request: EpisodeSegmentRequest,
        ifEpoch expectedEpoch: UInt64? = nil
    ) -> Bool {
        guard request.reference != nil, isEnabled() else { return false }
        let accepted = state.withLock { current -> Bool in
            if let expectedEpoch, current.revokeAllEpoch != expectedEpoch { return false }
            guard !current.revokedSet.contains(downloadID),
                  current.active?.downloadID != downloadID,
                  !current.queue.contains(where: { $0.downloadID == downloadID }),
                  current.queue.count < Self.maxQueue
            else { return false }
            current.nextGeneration &+= 1
            current.queue.append(
                Entry(downloadID: downloadID, request: request, generation: current.nextGeneration)
            )
            return true
        }
        guard accepted else { return false }
        startNextIfIdle()
        return true
    }

    /// Download wurde abgebrochen oder entfernt: entfernt aus der Warteschlange, widerruft eine laufende Freigabe
    /// sofort und merkt sich die Kennung gegen ein verspätetes `enqueue`.
    public func revoke(downloadID: UUID) {
        let stopped: (permits: EpisodeSegmentPermitSource, task: Task<Void, Never>?)? = state.withLock { current in
            current.recordRevoked(downloadID)
            current.queue.removeAll { $0.downloadID == downloadID }
            guard let active = current.active, active.downloadID == downloadID else { return nil }
            current.active = nil
            return (active.permits, active.task)
        }
        if let stopped {
            stopped.permits.revoke()
            stopped.task?.cancel()
            startNextIfIdle()
        }
    }

    /// Eine Quelle wird lokal gelöscht: alle wartenden und laufenden Abrufe dieser Quelle sofort widerrufen.
    public func revoke(sourceID: UUID) {
        let stopped: (permits: EpisodeSegmentPermitSource, task: Task<Void, Never>?)? = state.withLock { current in
            current.queue.removeAll { $0.request.sourceID == sourceID }
            guard let active = current.active, active.sourceID == sourceID else { return nil }
            current.active = nil
            return (active.permits, active.task)
        }
        if let stopped {
            stopped.permits.revoke()
            stopped.task?.cancel()
            startNextIfIdle()
        }
    }

    /// Hintergrund, Jugendschutz-Wechsel oder Reset/Abbau: leert die Warteschlange, widerruft den laufenden Abruf
    /// synchron und erhöht die Epoche.
    public func revokeAll() {
        let stopped: (permits: EpisodeSegmentPermitSource, task: Task<Void, Never>?)? = state.withLock { current in
            current.revokeAllEpoch &+= 1
            current.queue.removeAll()
            guard let active = current.active else { return nil }
            current.active = nil
            return (active.permits, active.task)
        }
        if let stopped {
            stopped.permits.revoke()
            stopped.task?.cancel()
        }
    }

    // MARK: - Ablauf (seriell, je ein Auftrag im Dienst)

    private func startNextIfIdle() {
        guard isEnabled() else {
            state.withLock { $0.queue.removeAll() }
            return
        }
        let next: (entry: Entry, permits: EpisodeSegmentPermitSource)? = state.withLock { current in
            guard current.active == nil, !current.queue.isEmpty else { return nil }
            let entry = current.queue.removeFirst()
            let permits = EpisodeSegmentPermitSource()
            current.active = Active(
                downloadID: entry.downloadID, sourceID: entry.request.sourceID,
                generation: entry.generation, permits: permits, task: nil
            )
            return (entry, permits)
        }
        guard let next else { return }
        let provider = provider
        let request = next.entry.request
        let permit = next.permits.permit()
        let generation = next.entry.generation
        let task = Task { [weak self] in
            _ = await provider.segments(for: request, permit: permit)
            self?.finish(generation: generation)
        }
        let cancelledImmediately = state.withLock { current -> Bool in
            guard current.active?.generation == generation else { return true }
            current.active?.task = task
            return false
        }
        if cancelledImmediately { task.cancel() }
    }

    private func finish(generation: UInt64) {
        let shouldAdvance = state.withLock { current -> Bool in
            guard current.active?.generation == generation else { return false }
            current.active = nil
            return !current.queue.isEmpty
        }
        if shouldAdvance { startNextIfIdle() }
    }

    // MARK: - Für Tests

    var pendingCount: Int { state.withLock { $0.queue.count } }
    var isActive: Bool { state.withLock { $0.active != nil } }
}
