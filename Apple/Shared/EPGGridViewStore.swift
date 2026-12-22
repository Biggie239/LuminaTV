import Foundation
import OSLog
import SwiftData
import Observation
import IPTVSync
import IPTVEPG
import IPTVModels

let epgGridLogger = Log.epgRead

/// Die Lesestelle des Rasters — als Protokoll, damit die gehosteten Tests eine Antwort zurückhalten
/// oder einen Fehler einspielen können. Die Produktion liest über den Hintergrund-`ProgrammeStore`.
protocol EPGGridProgrammeReading: Sendable {
    func programmes(
        lookups: [LiveProgrammeLayout.ChannelLookup], sourceID: UUID, window: Range<Date>, resolvingAt now: Date
    ) async throws -> ProgrammeWindowRead
    func programmeDescription(
        channel: ResolvedChannel, programme: GridProgramme, sourceID: UUID
    ) async throws -> ProgrammeDescriptionRead
}

/// Produktion: ein `ProgrammeStore`, der **außerhalb des Hauptthreads** entsteht (B-547) — damit
/// laufen alle SwiftData-Lesungen des Rasters auf dessen Aktor, nie auf dem UI-Pfad.
nonisolated struct EPGGridBackgroundReader: EPGGridProgrammeReading {
    private let store: Task<ProgrammeStore, Never>

    init(container: ModelContainer) {
        store = Task { await ProgrammeStore.makeBackground(modelContainer: container) }
    }

    // **Bewusst in einer losgelösten Task** (gemessen, B-878 C): Im Zeitprofil lief der Aufruf samt
    // SwiftData-Lesung auf dem Hauptthread — der Modell-Executor des `ProgrammeStore` führt seine
    // Arbeit offenbar auf dem Thread aus, der sie einreiht, und der Aufrufer ist der Hauptaktor.
    // `@concurrent` allein half nicht. Erst eine losgelöste Task reiht von einem Hintergrund-Thread
    // ein. Abbruch erbt sie nicht; eine veraltete Antwort verwirft der Speicher über die Epoche.
    func programmes(
        lookups: [LiveProgrammeLayout.ChannelLookup], sourceID: UUID, window: Range<Date>, resolvingAt now: Date
    ) async throws -> ProgrammeWindowRead {
        let store = store
        return try await Task.detached(priority: .userInitiated) {
            try await store.value.programmes(lookups: lookups, sourceID: sourceID, window: window, resolvingAt: now)
        }.value
    }

    func programmeDescription(
        channel: ResolvedChannel, programme: GridProgramme, sourceID: UUID
    ) async throws -> ProgrammeDescriptionRead {
        let store = store
        return try await Task.detached(priority: .userInitiated) {
            try await store.value.programmeDescriptionRead(channel: channel, programme: programme, sourceID: sourceID)
        }.value
    }
}

/// **Der Zwischenspeicher des EPG-Rasters** (B-878 C).
///
/// - **Eine Instanz je Bildschirm, nie ersetzt**. Wird der Inhalt ungültig (Anker
///   älter als 60 Minuten, neue Generation, Import-Ende), zählt die **Epoche** hoch: Die Boxen
///   bleiben dieselben, ihr Inhalt wird geleert, die gerade sichtbaren Spuren werden neu
///   eingereiht, und Antworten älterer Epochen werden verworfen. Die Spuren selbst müssen sich
///   dafür nicht neu anmelden — genau daran wäre ein ersetzter Speicher gescheitert.
/// - **Je Spur eine beobachtete Box** (Muster `NowNextViewStore`, B-732): Ein Ergebnis zeichnet nur
///   seine eigene Spur neu.
/// - **Sammeln statt Einzelabfragen:** Anmeldungen werden rund 120 ms gesammelt und dann in Paketen
///   zu höchstens 32 Sendern gelesen (`EPGGridLayout.maxLookupsPerRead`). Die Sammel-Task gehört
///   dem Speicher, nicht dem `.task` einer Spur. Ein Paket, dessen Spuren vor dem
///   Start schon wieder verschwunden sind, entfällt.
/// - **Spurzustände `notLoaded / loaded / failed`** mit verzögertem Wiederholversuch für sichtbare
///   Spuren — es gibt im Raster keinen Minutentakt, der das nebenbei erledigte.
/// - **Die Zerlegung in Segmente läuft abseits des Hauptthreads.**
/// - **Beschreibung beim Antippen**, gelesen über genau den Sender, auf den das Raster aufgelöst hat
///   (`ResolvedChannel`).
/// - **Einfacher Deckel** für zwischengespeicherte Spuren: unsichtbare werden zuerst geleert.
@MainActor @Observable
final class EPGGridViewStore {
    typealias Lookup = LiveProgrammeLayout.ChannelLookup

    /// Inhalt genau einer Spur; wird einzeln beobachtet.
    @MainActor @Observable
    final class LaneBox {
        fileprivate(set) var state: EPGGridLaneState = .notLoaded
    }

    /// Das Zeitfenster der Sitzung. Ändert sich nur mit dem Anker.
    private(set) var window: Range<Date>
    /// Zählt hoch, wenn die Ansicht nach einem Ankerwechsel auf „jetzt" springen soll — oder wenn
    /// eine Bedienhilfe-Aktion „Zur laufenden Sendung" es verlangt.
    private(set) var scrollToNowRequest = 0

    /// Wie viele Spuren höchstens mit Inhalt im Speicher bleiben.
    static let laneCacheLimit = 240

    @ObservationIgnored private(set) var anchor: Date
    @ObservationIgnored private(set) var epoch = 0
    @ObservationIgnored var boxes: [Lookup: LaneBox] = [:]
    @ObservationIgnored var resolved: [Lookup: ResolvedChannel] = [:]
    @ObservationIgnored private var visibility = ChannelVisibilityLedger()
    @ObservationIgnored private var pending: Set<Lookup> = []
    /// Laufende Lesungen je Spur mit ihrer Epoche — eine Invalidierung gibt die Spur sofort frei.
    @ObservationIgnored private var inFlight: [Lookup: Int] = [:]
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    /// Generation der letzten gelungenen Lesung; `.none` = noch keine.
    @ObservationIgnored private var knownGeneration: UUID??
    @ObservationIgnored private var isActive = true
    @ObservationIgnored let reader: any EPGGridProgrammeReading
    @ObservationIgnored let sourceID: UUID
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let batchDelay: Duration
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private let cacheLimit: Int
    /// B-905 PR 5d: Wächter der Verbraucher. Geschlossen ist jede Epoche 0 und jeder Token `nil`.
    @ObservationIgnored let consumerGuard: EPGConsumerGuard
    /// Die Veröffentlichungsepoche, bis zu der dieser Speicher Bescheid weiß; `resume()` und jede
    /// Antwort vergleichen sie mit der aktuellen.
    @ObservationIgnored private var seenPublishedEpoch: UInt64
    /// **Die eine Fassungsordnung** (V3, V-23, B9): die gemerkte Lesefassung der letzten gelungenen Lesung und ihre
    /// Ordnung nach Happens-before (`EPGVersionOrder`); geschlossen ist jeder Token `nil` und ändert nichts.
    @ObservationIgnored var versionOrder = EPGVersionOrder()
    @ObservationIgnored var descriptionRequests: UInt64 = 0
    /// Nur bei offenem Schalter: zählt hoch, wenn sich der Stand der Spuren ändert, auf den eine
    /// offene Beschreibungsanfrage wartet (Invalidierung, Spur geladen). Das Info-Blatt fragt dann neu.
    private(set) var descriptionRevision = 0
    /// Wartet eine verworfene Beschreibungsanfrage darauf, dass eine Spur (wieder) geladen ist?
    @ObservationIgnored var descriptionAwaitsLane = false
    /// So oft wird eine über ein Ereignis hinweg gelesene Beschreibung höchstens neu erfragt.
    static let maxDescriptionAsks = 2

    convenience init(container: ModelContainer, sourceID: UUID) {
        self.init(reader: EPGGridBackgroundReader(container: container), sourceID: sourceID)
    }

    init(
        reader: any EPGGridProgrammeReading, sourceID: UUID,
        clock: @escaping @MainActor () -> Date = { Date.now },
        batchDelay: Duration = .milliseconds(120), retryDelay: Duration = .seconds(3),
        cacheLimit: Int = EPGGridViewStore.laneCacheLimit,
        consumerGuard: EPGConsumerGuard = .current
    ) {
        self.consumerGuard = consumerGuard
        self.seenPublishedEpoch = consumerGuard.epoch
        self.reader = reader
        self.sourceID = sourceID
        self.clock = clock
        self.batchDelay = batchDelay
        self.retryDelay = retryDelay
        self.cacheLimit = cacheLimit
        let anchor = EPGGridLayout.anchor(for: clock())
        self.anchor = anchor
        self.window = EPGGridLayout.window(anchor: anchor)
    }

    // MARK: - Lesen für die Ansicht

    func box(for lookup: Lookup) -> LaneBox {
        if let existing = boxes[lookup] { return existing }
        let box = LaneBox()
        boxes[lookup] = box
        return box
    }

    /// Die leere Spur eines Senders ohne Programmschlüssel (weder Kennung noch Name).
    var emptyLane: EPGGridLaneState {
        .loaded(Self.prepare(programmes: [], window: window))
    }

    // MARK: - Sichtbarkeit

    /// Spur erschienen oder umgeschlüsselt (`replacing` = bisheriger Schlüssel derselben Spur).
    func laneAppeared(_ lookup: Lookup, replacing old: Lookup? = nil) {
        visibility.rebook(from: old, to: lookup)
        enqueue(lookup)
    }

    func laneDisappeared(_ lookup: Lookup) {
        visibility.unregister(lookup)
    }

    // MARK: - Lebenszyklus

    /// Raster unsichtbar (Kategorie verlassen, andere Ansicht): nichts laden, nichts schreiben. Die
    /// Sichtbarkeit wird weiter verbucht, damit `resume()` nachholen kann.
    func suspend() {
        isActive = false
        batchTask?.cancel()
        batchTask = nil
    }

    /// Raster wieder sichtbar: Anker prüfen, fehlende sichtbare Spuren nachladen.
    func resume() {
        isActive = true
        // B9: Ist seit dem Pausieren ein Ereignis gesendet worden, wird alles neu gelesen (geschlossen: nie).
        if consumerGuard.epoch != seenPublishedEpoch {
            invalidateAll()
            refreshAnchorIfNeeded()
            return
        }
        if !refreshAnchorIfNeeded() {
            for lookup in visibility.visible { enqueue(lookup) }
        }
    }

    /// **Ein Ereignis „Programmführer geändert“ erreicht den lebenden Speicher** (B-905 PR 5d, V-22): Auch
    /// ein vollständig geladenes, sichtbares Raster ohne laufende Lesung verwirft dann seine Spuren und liest neu. Das
    /// Ereignis-Abo des Bildschirms ruft das; geschlossen ist die Epoche immer gleich, nichts geschieht.
    func publicationChanged() {
        guard consumerGuard.epoch != seenPublishedEpoch else { return }
        invalidateAll()
    }

    /// **Der Rasterstand beim Beginn eines Lebenszyklusauftrags** (Z Q4): Der Aufrufer erfasst ihn vor seinem ersten `await`.
    func lifecycleMarker() -> UInt64 { UInt64(epoch) }

    /// Invalidiert für einen Lebenszyklusauftrag (Import-Ende, Sperr-Epoche). Geschlossen wie auf der Basis immer; offen nur,
    /// wenn der Raster-Speicher seit Auftragsbeginn nicht ersetzt wurde (Ereignis, Anker, anderer Import) — sonst würde der
    /// ältere Auftrag den frisch geladenen Stand leeren. Ohne Marke (Speicher entstand erst während des Auftrags): nichts,
    /// er ist ohnehin frisch.
    func invalidateForLifecycle(since marker: UInt64?) {
        guard consumerGuard.isEnforced else { return invalidateAll() }
        guard let marker, marker == UInt64(epoch) else { return }
        invalidateAll()
    }

    /// **Plan §2 Regel 1:** Ist der Anker älter als 60 Minuten, entstehen ein neues Fenster und ein
    /// geleerter Speicher, und die Ansicht springt zurück auf „jetzt". Geprüft bei Erscheinen,
    /// Vordergrund und nach dem Schließen des Players. Gibt zurück, ob neu verankert wurde.
    @discardableResult
    func refreshAnchorIfNeeded() -> Bool {
        let now = clock()
        guard now.timeIntervalSince(anchor) >= 3600 else { return false }
        anchor = EPGGridLayout.anchor(for: now)
        window = EPGGridLayout.window(anchor: anchor)
        invalidateAll()
        scrollToNowRequest += 1
        return true
    }

    /// Alles verwerfen und die sichtbaren Spuren neu lesen — Import-Ende, neue Generation, neuer
    /// Anker. Boxen bleiben, Inhalte werden geleert.
    func invalidateAll() {
        epoch += 1
        seenPublishedEpoch = consumerGuard.epoch
        versionOrder.forget()
        knownGeneration = .none
        // Ein geplanter Wiederholungsauftrag gehört zum ersetzten Stand und entfällt (offen; geschlossen wie auf der Basis).
        if consumerGuard.isEnforced {
            retryTask?.cancel()
            retryTask = nil
        }
        for box in boxes.values where box.state != .notLoaded { box.state = .notLoaded }
        resolved.removeAll()
        inFlight.removeAll()
        pending.removeAll()
        batchTask?.cancel()
        batchTask = nil
        for lookup in visibility.visible { enqueue(lookup) }
    }

    /// Bedienhilfe-Aktion „Zur laufenden Sendung".
    func requestScrollToNow() {
        scrollToNowRequest += 1
    }

    // MARK: - Sammeln und Lesen

    private func needsLoad(_ lookup: Lookup) -> Bool {
        guard inFlight[lookup] != epoch else { return false }
        switch boxes[lookup]?.state ?? .notLoaded {
        case .notLoaded, .failed: return true
        case .loaded: return false
        }
    }

    private func enqueue(_ lookup: Lookup) {
        guard isActive, needsLoad(lookup) else { return }
        pending.insert(lookup)
        scheduleBatch()
    }

    private func scheduleBatch() {
        guard batchTask == nil else { return }
        let delay = batchDelay
        batchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.batchTask = nil
            await self.flush()
        }
    }

    /// Der Stand beim Fragen beziehungsweise beim Rücklauf (Invariante S).
    private func stamp() -> EPGAskStamp {
        EPGAskStamp(published: consumerGuard.epoch, local: UInt64(epoch), order: versionOrder.count)
    }

    /// **Die eine Annahme des Rasters** (S1). Abbruch gilt nur offen; `ignoringPause`: Fehlerpfad geschlossen wie auf der Basis.
    private func admission(_ asked: EPGAskStamp, ignoringPause: Bool = false) -> EPGStandVerdict {
        EPGStandVerdict.judge(
            asked: asked, now: stamp(), isCancelled: consumerGuard.isEnforced && Task.isCancelled,
            isActive: isActive || ignoringPause
        )
    }

    /// Liest alle gesammelten, noch sichtbaren und noch nicht geladenen Spuren in Paketen. Offen erfasst der Sammelauftrag
    /// **einen** Stempel für die ganze Paketfolge und prüft ihn vor jedem Paket (Z R2).
    func flush() async {
        guard isActive else { return }
        let candidates = pending.filter { visibility.isVisible($0) && needsLoad($0) }
        pending.removeAll()
        guard !candidates.isEmpty else { return }
        let ordered = Array(candidates)
        let size = EPGGridLayout.maxLookupsPerRead
        let batch: EPGAskStamp? = consumerGuard.isEnforced ? stamp() : nil
        for start in stride(from: 0, to: ordered.count, by: size) {
            if let batch, !continuesBatch(batch, remaining: Array(ordered[start...])) { return }
            await load(Array(ordered[start..<min(start + size, ordered.count)]), batch: batch)
        }
    }

    /// Gilt der Sammelauftrag vor dem nächsten Paket noch? Ersetzt/pausiert: nichts mehr starten; abgebrochen: Spuren zurück
    /// nach `pending`, ohne Anstoß; Ereignis noch nicht verarbeitet: einmal nachmelden.
    private func continuesBatch(_ batch: EPGAskStamp, remaining: [Lookup]) -> Bool {
        switch admission(batch) {
        case .current: return true
        case .drop(.cancelled): pending.formUnion(remaining)
        case .askAgain: publicationChanged()
        default: break
        }
        return false
    }

    private func load(_ chunk: [Lookup], batch: EPGAskStamp?) async {
        // Unmittelbar vor dem Start erneut prüfen: Weggescrollte Spuren fallen heraus, ein leeres
        // Paket entfällt ganz.
        let lookups = chunk.filter { visibility.isVisible($0) && needsLoad($0) }
        guard isActive, !lookups.isEmpty else { return }
        // Offen übernimmt das Paket den Stempel des Sammelauftrags (Fassungsordnung erst beim Lesestart); geschlossen wie auf der Basis.
        let asked = batch.map {
            EPGAskStamp(published: $0.published, local: $0.local, order: versionOrder.count)
        } ?? stamp()
        let myEpoch = Int(asked.local)
        for lookup in lookups { inFlight[lookup] = myEpoch }
        defer {
            for lookup in lookups where inFlight[lookup] == myEpoch { inFlight[lookup] = nil }
        }
        let window = window
        let sourceID = sourceID
        do {
            let read = try await reader.programmes(
                lookups: lookups, sourceID: sourceID, window: window, resolvingAt: clock()
            )
            let prepared = await Self.prepareOffMain(read: read, lookups: lookups, window: window)
            // **Eine Annahme, dann alle Wirkungen** (S1).
            switch admission(asked) {
            case .current:
                commit(read, prepared: prepared, ticket: LoadTicket(lookups: lookups, window: window, asked: asked))
            case .drop(.cancelled): pending.formUnion(lookups)
            case .askAgain: publicationChanged()
            case .drop: break
            }
        } catch is CancellationError {
            return
        } catch {
            handleReadFailure(error, lookups: lookups, asked: asked)
        }
    }

    /// Einfacher Deckel (statt LRU): Über der Grenze werden unsichtbare Spuren geleert.
    private func enforceCacheLimit() {
        var loaded = boxes.filter { if case .loaded = $0.value.state { true } else { false } }
        guard loaded.count > cacheLimit else { return }
        for (lookup, box) in loaded where !visibility.isVisible(lookup) {
            box.state = .notLoaded
            resolved[lookup] = nil
            loaded[lookup] = nil
            if loaded.count <= cacheLimit { break }
        }
    }

    // MARK: - Zerlegung (abseits des Hauptthreads)

    @concurrent
    nonisolated private static func prepareOffMain(
        read: ProgrammeWindowRead, lookups: [Lookup], window: Range<Date>
    ) async -> [Lookup: EPGGridLaneData] {
        var result: [Lookup: EPGGridLaneData] = [:]
        for lookup in lookups {
            result[lookup] = prepare(programmes: read.lanes[lookup] ?? [], window: window)
        }
        return result
    }

    nonisolated static func prepare(programmes: [GridProgramme], window: Range<Date>) -> EPGGridLaneData {
        let segments = EPGGridLayout.segments(programmes: programmes, window: window)
        return EPGGridLaneData(
            segments: segments,
            boundaries: EPGGridLayout.timelineBoundaries(segments: segments, window: window),
            hasProgrammes: segments.contains { $0.programme != nil }
        )
    }

    // MARK: - Test-Einblick

    /// Für die gehosteten Tests: die gerade sichtbaren Schlüssel.
    var visibleLookupsForTesting: Set<Lookup> { Set(visibility.visible) }
}

// MARK: - Prüfungen der Rücklaufe (B-905 PR 5d)

extension EPGGridViewStore {
    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let delay = retryDelay
        let asked = stamp()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self else { return }
            // Offen gilt die eine Annahme (Z R9, R10): Ersetzt oder abgebrochen — den Griff nicht anfassen (der neue Stand
            // hat seinen eigenen); pausiert — Griff lösen, `resume()` liest neu; Ereignis noch nicht verarbeitet —
            // idempotent nachmelden.
            if self.consumerGuard.isEnforced {
                switch self.admission(asked) {
                case .current: self.retryTask = nil
                case .drop(.inactive): self.retryTask = nil; return
                case .askAgain: self.retryTask = nil; self.publicationChanged(); return
                case .drop: return
                }
            } else {
                self.retryTask = nil
            }
            for lookup in self.visibility.visible where self.boxes[lookup]?.state == .failed {
                self.enqueue(lookup)
            }
        }
    }

    /// Rasterfehler (Z R6, R7, R8): dieselbe Annahme wie beim Erfolg, vor beiden Fehlerwirkungen. Abgebrochen schreibt
    /// weder `.failed` noch plant es einen Wiederholungsauftrag; pausiert (offen) ebenso — `resume()` liest neu.
    private func handleReadFailure(_ error: any Error, lookups: [Lookup], asked: EPGAskStamp) {
        switch admission(asked, ignoringPause: !consumerGuard.isEnforced) {
        case .current:
            for lookup in lookups { box(for: lookup).state = .failed }
            // ADR 0002: nur der Fehlertyp, keine Kennung, kein Titel.
            epgGridLogger.error("epg-grid-read-failed type=\(String(describing: type(of: error)), privacy: .public)")
            scheduleRetry()
        case .drop(.cancelled): pending.formUnion(lookups)
        case .askAgain: publicationChanged()
        case .drop: break
        }
    }

    /// Übernimmt eine Rasterantwort, die die Annahme bestanden hat — oder reiht sie neu ein beziehungsweise invalidiert,
    /// wenn die Fassung (Ordnung nach Happens-before) oder die Generation es verlangen (B9, V-23).
    func commit(_ read: ProgrammeWindowRead, prepared: [Lookup: EPGGridLaneData], ticket: LoadTicket) {
        let (lookups, window) = (ticket.lookups, ticket.window)
        let token = consumerGuard.token(read.version)
        switch versionOrder.judge(token, askedAt: ticket.asked.order) {
        case .unordered:
            // Nachzügler einer überholten Fassung: nichts davon schreiben, diese Spuren neu einreihen.
            pending.formUnion(lookups)
            scheduleBatch()
            return
        case .newer:
            invalidateAll() // eine nachweislich neuere Fassung: alles neu lesen
            return
        case .first, .same:
            break
        }
        if hasNewGeneration(read.generation) {
            invalidateAll() // stille Erneuerung: alles neu lesen, nichts mischen
            return
        }
        knownGeneration = .some(read.generation)
        versionOrder.remember(token)
        for lookup in lookups {
            box(for: lookup).state = .loaded(prepared[lookup] ?? Self.prepare(programmes: [], window: window))
            resolved[lookup] = read.channels[lookup]
        }
        wakeDescriptionWaiters()
        enforceCacheLimit()
    }

    /// Was ein Rasterauftrag beim Start festhält: seine Spuren, das Fenster und den Stempel.
    struct LoadTicket {
        let lookups: [Lookup]
        let window: Range<Date>
        let asked: EPGAskStamp
    }

    private func hasNewGeneration(_ generation: UUID?) -> Bool {
        if case .some(let known) = knownGeneration { known != generation } else { false }
    }

    /// Eine verworfene Beschreibungsanfrage wartete auf eine geladene Spur: Das Info-Blatt fragt jetzt neu.
    private func wakeDescriptionWaiters() {
        guard descriptionAwaitsLane else { return }
        descriptionAwaitsLane = false
        descriptionRevision += 1
    }
}
