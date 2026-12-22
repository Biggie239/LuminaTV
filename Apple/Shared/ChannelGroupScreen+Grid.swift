import SwiftUI
import Synchronization
import IPTVEPG
import IPTVSync
import IPTVDesignSystem

// MARK: - Raster-Zweig der Live-Kategorie (B-878 C)

extension ChannelGroupScreen {
    /// Hat die aktive Quelle überhaupt Programmdaten? Signal auf Quellenebene —
    /// ohne wird das Raster nicht angeboten, und ein gespeichertes `.grid` wirkt als Liste.
    /// Gelesen auf dem Hintergrund-`ProgrammeStore`, nie auf dem Hauptthread.
    func refreshSourceProgrammeSignal() async {
        guard kind == .live else { return }
        // Testnaht (`ChannelGroupTestSeams.swift`): nur die Abfrage; in der App immer die echte.
        let read: () async throws -> Bool
        if let override = signalReadOverride {
            read = override.read
        } else {
            let store = await ProgrammeStore.makeBackground(modelContainer: modelContext.container)
            let sourceID = sourceID
            if EPGConsumerGuard.current.isEnforced {
                // V5 (B-905 PR 5d): offen aus einer losgelösten Task, wie jede Programmabfrage (gemessen, B-895);
                // der Modell-Executor führt die Arbeit sonst auf dem einreihenden Hauptthread aus.
                read = { try await Task.detached(priority: .userInitiated) { try await store.hasVisibleProgrammes(sourceID: sourceID) }.value }
            } else {
                read = { try await store.hasVisibleProgrammes(sourceID: sourceID) }
            }
        }
        let onFailure: (any Error) -> Void = { logQuietFailure($0, "ChannelGroupScreen.refreshSourceProgrammeSignal") }
        // B-905 PR 5d (V-Weg des Quellsignals): Offen entscheidet die gemeinsame Schreibstelle (`SourceSignalGate`)
        // beider Einstiege (Lebenszyklusauftrag und Ereignis-Abo); geschlossen läuft die Abfrage wie bisher.
        let consumerGuard = EPGConsumerGuard.current
        guard consumerGuard.isEnforced else {
            guard let signal = await Self.readSourceSignal(read, onFailure: onFailure), RestartingTaskRun.isCurrentRun else { return }
            sourceSignal = signal
            return
        }
        await signalGate.refresh(read: read, consumerGuard: consumerGuard, onFailure: onFailure) { sourceSignal = $0 }
    }

    /// Folgt den Ereignissen „Programmführer geändert“: Jedes liest das Quellsignal neu — die Reihenfolge der
    /// Bestände kann ändern, ob die Playlist Programmdaten hat. Nur bei offenem Schalter (geschlossen: sofort zurück).
    func followSourceSignalEvents() async {
        guard kind == .live, EPGConsumerGuard.current.isEnforced else { return }
        await Self.followSignalEvents(ProgrammeGenerationEvents.events(), refresh: {
            // Ein sichtbares, geladenes Raster hat keine laufende Lesung, die es merkt: Das Ereignis erreicht es hier.
            epgGridStore?.publicationChanged()
            await refreshSourceProgrammeSignal()
        })
    }

    /// Die Schleife als reine Funktion, damit der Strom in Tests eingespeist werden kann.
    static func followSignalEvents<Event: Sendable>(
        _ events: AsyncStream<Event>, refresh: () async -> Void
    ) async {
        for await _ in events {
            if Task.isCancelled { return }
            await refresh()
        }
    }

    /// Liest das Quellsignal und liefert es nur, wenn der Auftrag noch gilt (`nil` = abgebrochen/ersetzt).
    ///
    /// Schreibstelle: Ein ersetzter Auftrag (Import-Ende, neue Sperr-Epoche) setzt kein Signal mehr — sonst könnte sein
    /// Abbruch den frisch gelesenen Wert des Nachfolgers mit „nicht lesbar“ überschreiben. Im Zweifel kein Raster
    /// (`hasProgrammes == false` auch bei einem Fehler); die Zeilenhöhe behandelt den Fehler dagegen als „Speicher
    /// lädt“ (`ChannelRowLayoutMode`). Als reine Funktion, damit die Abbruchentscheidung prüfbar ist.
    static func readSourceSignal(
        _ read: () async throws -> Bool,
        onFailure: (any Error) -> Void
    ) async -> SourceProgrammeSignal? {
        let result: Result<Bool, any Error>
        do {
            result = .success(try await read())
        } catch {
            result = .failure(error)
            onFailure(error)
        }
        guard !Task.isCancelled else { return nil }
        return SourceProgrammeSignal(readResult: result)
    }

    /// Ablauf des Lebenszyklusauftrags nach dem Quellsignal: Ein überholter Auftrag (Import-Ende, Sperr-Epoche) darf
    /// weder das Raster invalidieren noch `loadInitial()` starten — `loadInitial` erhöht die Ladeepoche und leert die
    /// Zeilen synchron und würde so den Aufbau des gültigen Nachfolgers verdrängen. Die Prüfung sitzt unmittelbar nach
    /// dem letzten `await`, vor der ersten Zustandsänderung; ohne `await` dazwischen ist sie an der Schreibstelle.
    static func runLifecycleReload(
        refreshSignal: () async -> Void,
        invalidateGrid: () -> Void,
        loadList: () async -> Void
    ) async {
        await runLifecycleReload(
            refreshSignal: refreshSignal, gridMarker: { nil }, invalidateGrid: { _ in invalidateGrid() }, loadList: loadList
        )
    }

    /// Mit Rasterstand (B-905 PR 5d, Z Q4): Die Marke wird **vor** dem ersten `await` erfasst; wurde das Raster seither
    /// ersetzt (Ereignis, Anker, anderer Import), leert dieser ältere Auftrag den frisch geladenen Stand nicht
    /// (`EPGGridViewStore.invalidateForLifecycle`). Die Liste lädt genau einmal je nicht abgebrochenem Auftrag.
    static func runLifecycleReload(
        refreshSignal: () async -> Void,
        gridMarker: () -> UInt64?,
        invalidateGrid: (UInt64?) -> Void,
        loadList: () async -> Void
    ) async {
        let marker = gridMarker()
        await refreshSignal()
        // Auch ein von einer neueren Kennung überholter Auftrag leert Raster und Liste nicht (B-985): Bei offenem Import startet
        // der Nachfolger gar nicht und erhöht keine Epoche.
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        invalidateGrid(marker)
        await loadList()
    }

    /// Die Spuren des Rasters — dieselbe Identität wie die Listenzeilen (`ChannelGroupIndexedRow`).
    var gridRows: [EPGGridRow] {
        Self.gridRows(for: channels)
    }

    /// Als reine Funktion, damit der Zap-Weg aus dem Raster prüfbar ist: `windowIndex` ist die
    /// Position in `channels` — genau der Wert, den `selectChannel(_:windowIndex:)` über
    /// `channelRawOffsets` in den rohen Katalog-Index übersetzt.
    static func gridRows(for channels: [CachedChannelSnapshot]) -> [EPGGridRow] {
        gridRows(entries: channels.enumerated().map { (channel: $0.element, windowIndex: $0.offset) })
    }

    /// **Plattformneutrales Spurmodell**: je sichtbarer Zeile Sender und
    /// Fensterposition. Die `id` zählt in der **sichtbaren** (ggf. gefilterten) Liste —
    /// `"\(position)|\(channel.id)"` wie die tvOS-Listenzeilen —, `windowIndex` bleibt die Position
    /// in `channels`: unter HD die wahre Fensterposition, unter ★ `nil`. So meint eine als „gleich"
    /// übersprungene Spur nie einen anderen Sender oder Zap-Startpunkt (Beweis wie `ChannelRow.==`).
    static func gridRows(entries: [(channel: CachedChannelSnapshot, windowIndex: Int?)]) -> [EPGGridRow] {
        entries.enumerated().map { position, entry in
            EPGGridRow(
                id: ChannelGroupIndexedRow(index: position, channel: entry.channel).id,
                channel: entry.channel,
                windowIndex: entry.windowIndex,
                lookup: LiveProgrammeLayout.channelLookup(
                    tvgID: entry.channel.tvgID, name: entry.channel.name, epgName: entry.channel.epgName,
                    shiftSeconds: entry.channel.epgShiftSeconds
                )
            )
        }
    }

    /// Eigener Zweig mit eigener View-Identität. Der Speicher entsteht beim ersten
    /// Betreten und bleibt für die Lebensdauer des Bildschirms dieselbe Instanz.
    @ViewBuilder
    func liveGridBranch(title: String) -> some View {
        #if os(tvOS)
        liveGridContent()
        #else
        // R8a-2 (N6): Titel und Umschalter stehen im Raster fest über dem Raster, ohne Fläche (`liveGridHeader`).
        VStack(spacing: 0) {
            liveGridHeader(title: title)
            liveGridContent()
        }
        #endif
    }

    @ViewBuilder
    private func liveGridContent() -> some View {
        if let store = epgGridStore {
            #if os(tvOS)
            tvGridBranch(store: store)
            #else
            EPGGridBranch(
                store: store,
                rows: gridRows,
                favoriteStreamIDs: favoriteStreamIDs,
                isPlayerPresented: selectedPlayback != nil,
                onStart: { row in selectChannel(row.channel, windowIndex: row.windowIndex) },
                onLoadMore: { Task { await loadMore() } },
                onToggleFavorite: { toggleFavorite($0) }
            )
            #endif
        } else {
            ProgressView()
                .onAppear {
                    if epgGridStore == nil {
                        epgGridStore = EPGGridViewStore(container: modelContext.container, sourceID: sourceID)
                    }
                }
        }
    }
}

#if !os(tvOS)
/// Das Raster samt Info-Blatt und den Auslösern für den Anker (Erscheinen, Vordergrund, Player zu).
private struct EPGGridBranch: View {
    let store: EPGGridViewStore
    let rows: [EPGGridRow]
    let favoriteStreamIDs: Set<String>
    let isPlayerPresented: Bool
    let onStart: (EPGGridRow) -> Void
    let onLoadMore: () -> Void
    let onToggleFavorite: (CachedChannelSnapshot) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var info: EPGGridInfoItem?
    /// „Sender jetzt ansehen" im Blatt: Der Player startet erst NACH dem Schließen des Blatts
    /// (`onDismiss`), sonst kollidieren Blatt und Player-Cover.
    @State private var pendingStart: EPGGridRow?

    var body: some View {
        let window = store.window
        EPGGridView(
            rows: rows,
            window: window,
            scrollToNowRequest: store.scrollToNowRequest,
            onReachEnd: onLoadMore
        ) { row, metrics, render in
            EPGGridLaneHost(
                row: row, store: store, window: window, metrics: metrics, render: render,
                isFavorite: favoriteStreamIDs.contains(row.channel.streamID),
                onActivate: handle,
                onToggleFavorite: { onToggleFavorite(row.channel) }
            )
        }
        .onAppear { store.resume() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.refreshAnchorIfNeeded() }
        }
        .onChange(of: isPlayerPresented) { _, presented in
            // Auch nach dem Schließen des Players kann der Anker veraltet sein.
            if !presented { store.refreshAnchorIfNeeded() }
        }
        .sheet(item: $info, onDismiss: startPendingChannel) { item in
            EPGProgrammeInfoSheet(item: item, store: store) {
                pendingStart = item.row
                info = nil
            }
        }
    }

    private func handle(_ activation: EPGGridActivation) {
        switch activation {
        case .startChannel(let row): onStart(row)
        case .showInfo(let row, let programme): info = EPGGridInfoItem(row: row, programme: programme)
        case .scrollToNow: store.requestScrollToNow()
        }
    }

    private func startPendingChannel() {
        guard let row = pendingStart else { return }
        pendingStart = nil
        onStart(row)
    }
}
#endif

/// Bindet eine Spur an ihre Box im Speicher und meldet sie an und ab.
///
/// **Abgemeldet wird genau der Schlüssel, der angemeldet wurde** (Muster `NowNextRegistration`,
/// B-707): Der Merker gleicht eine Umbenennung beim Anbieter aus, ohne dass die Spur neu entsteht.
/// Nach einer Invalidierung muss sich nichts neu anmelden — der Speicher reiht seine sichtbaren
/// Spuren selbst neu ein.
struct EPGGridLaneHost: View {
    let row: EPGGridRow
    let store: EPGGridViewStore
    let window: Range<Date>
    let metrics: EPGGridMetrics
    let render: EPGGridRenderState
    let isFavorite: Bool
    let onActivate: (EPGGridActivation) -> Void
    let onToggleFavorite: () -> Void
    #if os(tvOS)
    let focus: FocusState<EPGGridFocusID?>.Binding
    let axis: EPGGridFocusAxis
    /// Inhaltsstand dieser Spur hat sich geändert — die Hülle richtet einen
    /// Fokus in dieser Spur dann einmal auf die Cursor-Zeit aus.
    let onContentChange: (String, EPGFocusCoordination.LaneVersion) -> Void
    #endif

    @State private var registered: LiveProgrammeLayout.ChannelLookup?

    var body: some View {
        // Beobachtet wird nur die Box DIESER Spur.
        let state = row.lookup.map { store.box(for: $0).state } ?? store.emptyLane
        // Den sichtbaren Zeitraum beobachtet nur eine Spur mit mehr Segmenten als Deckel.
        let dense: Bool = if case .loaded(let data) = state { data.segments.count > render.maxCount } else { false }
        laneView(state: state, dense: dense)
            .onAppear(perform: register)
            .onChange(of: row.lookup) { register() }
            .onDisappear {
                guard let registered else { return }
                store.laneDisappeared(registered)
                self.registered = nil
            }
    }

    @ViewBuilder
    private func laneView(state: EPGGridLaneState, dense: Bool) -> some View {
        #if os(tvOS)
        EPGGridLaneView(
            row: row, state: state, window: window, metrics: metrics,
            render: render.render(dense: dense, fallback: window),
            isFavorite: isFavorite, onActivate: onActivate, onToggleFavorite: onToggleFavorite,
            focus: focus
        )
        .equatable()
        // Zeit-Cursor: Jede Spur ist ein eigener Fokusbereich. Wer sie von oben oder
        // unten betritt, landet auf der Zelle zur Cursor-Zeit — nicht auf der geometrisch
        // nächsten, die bei einer langen Sendung weit außerhalb des Bilds läge. Gelesen wird der
        // Cursor nur HIER, nicht in der (übersprungenen) Spur selbst.
        .focusSection()
        .defaultFocus(focus, focusTarget(in: state), priority: .userInitiated)
        .onChange(of: laneVersion(state)) { _, version in
            onContentChange(row.id, version)
        }
        #else
        EPGGridLaneView(
            row: row, state: state, window: window, metrics: metrics,
            render: render.render(dense: dense, fallback: window),
            isFavorite: isFavorite, onActivate: onActivate, onToggleFavorite: onToggleFavorite
        )
        .equatable()
        #endif
    }

    #if os(tvOS)
    private func laneVersion(_ state: EPGGridLaneState) -> EPGFocusCoordination.LaneVersion {
        let loaded: Bool = if case .loaded = state { true } else { false }
        return EPGFocusCoordination.LaneVersion(epoch: store.epoch, isLoaded: loaded)
    }

    private func focusTarget(in state: EPGGridLaneState) -> EPGGridFocusID {
        EPGGridFocusID.target(lane: row.id, state: state, cursor: axis.cursor, now: .now)
    }
    #endif

    private func register() {
        guard let lookup = row.lookup, registered != lookup else { return }
        let previous = registered
        registered = lookup
        store.laneAppeared(lookup, replacing: previous)
    }
}

// B-898 R8b-2 — Testnähte der Senderliste, Muster `parentalGateResolveOverride`. Beide sind in der App
// immer `nil` und ändern dort nichts; sie tragen weder Zustand noch einen Ladeweg. Die gehosteten Tests brauchen sie,
// um den Quellsignal-Wechsel am echten Bildschirm durchzuspielen und die beiden Speicher zu beobachten.

/// Träger der Testnaht „Quellsignal“: ersetzt **nur die Abfrage** `hasVisibleProgrammes` in
/// `ChannelGroupScreen.refreshSourceProgrammeSignal`. Abbruchprüfung, Abbildung auf `SourceProgrammeSignal` und alles
/// danach bleiben der produktive Weg. (Ein Verweistyp, damit die Umgebung ihn über seine Identität vergleichen kann.)
final class SourceSignalReadOverride: Sendable {
    let read: @Sendable () async throws -> Bool

    init(_ read: @escaping @Sendable () async throws -> Bool) {
        self.read = read
    }
}

/// Träger der Testnaht „Speicher“: Der Bildschirm meldet hier die Instanzen seiner beiden Speicher an, sobald sie
/// entstehen. Der Test hält die Verweise und liest ihren Zustand selbst; der Bildschirm liest nichts zurück.
@MainActor
final class ChannelGroupStoreProbe {
    private(set) var nowNext: NowNextViewStore?
    private(set) var grid: EPGGridViewStore?

    func report(nowNext: NowNextViewStore?, grid: EPGGridViewStore?) {
        if let nowNext { self.nowNext = nowNext }
        if let grid { self.grid = grid }
    }
}

extension View {
    /// Testnaht: meldet die Speicher an, sobald sie entstehen (ohne Zuhörer geschieht nichts).
    func reportingStores(to probe: ChannelGroupStoreProbe?, nowNext: NowNextViewStore?, grid: EPGGridViewStore?) -> some View {
        onChange(of: nowNext.map(ObjectIdentifier.init), initial: true) { probe?.report(nowNext: nowNext, grid: grid) }
            .onChange(of: grid.map(ObjectIdentifier.init), initial: true) { probe?.report(nowNext: nowNext, grid: grid) }
    }
}

extension EnvironmentValues {
    /// Testnaht: ersetzt die Quellabfrage der Senderliste. `nil` (Vorgabe, und in der App immer) heißt: die echte Abfrage.
    @Entry var sourceSignalReadOverride: SourceSignalReadOverride?
    /// Testnaht: nimmt die Speicher der Senderliste entgegen. `nil` (Vorgabe, und in der App immer) heißt: niemand hört zu.
    @Entry var channelGroupStoreProbe: ChannelGroupStoreProbe?
}

private enum SignalTurnPhase { case waiting, cancelled, granted }

/// **Das Tor des Quellsignals bei offenem Schalter** (B-905 PR 5d, V-21, Fix-Plan Z Q2).
///
/// Beide Einstiege (Lebenszyklusauftrag nach Import-Ende, Ereignis-Abo) lesen über `refresh` — **strikt nacheinander**:
/// Wer ankommt, während eine Lesung läuft, wartet in der Reihenfolge seiner Ankunft (Warteliste aus Fortsetzungen) und
/// liest danach selbst. Damit weist die später gestartete Lesung auch später zu; eine überholte Antwort gibt es nicht
/// mehr. Jede Runde erfasst die Veröffentlichungsepoche vor der Lesung und prüft sie über die eine Annahme
/// (`EPGStandVerdict`) im selben synchronen Abschnitt wie `assign`; eine überquerte Antwort wird höchstens zweimal
/// neu erfragt. Ein Abbruch — auch beim Warten — schreibt und liest nichts. Ein Lesefehler bleibt `.unreadable` (V7).
@MainActor
final class SourceSignalGate {
    enum Outcome: Equatable { case assigned, exhausted, cancelled }

    /// Wer wartet, kann abgebrochen werden, bevor er an der Reihe ist; die Phase entscheidet endgültig, wer zuerst kommt.
    private final class Ticket: Sendable {
        private let phase = Mutex(SignalTurnPhase.waiting)
        var isCancelled: Bool { phase.withLock { $0 == .cancelled } }
        func cancel() -> Bool {
            phase.withLock { phase in
                guard phase == .waiting else { return false }
                phase = .cancelled
                return true
            }
        }
        func grant() -> Bool {
            phase.withLock { phase in
                guard phase == .waiting else { return false }
                phase = .granted
                return true
            }
        }
    }

    private struct Waiter {
        let ticket: Ticket
        let continuation: CheckedContinuation<Bool, Never>
    }

    private var running = false
    private var waiters: [Waiter] = []
    private static let maxAsks = 3

    @discardableResult
    func refresh(
        read: () async throws -> Bool,
        consumerGuard: EPGConsumerGuard,
        onFailure: (any Error) -> Void,
        assign: (SourceProgrammeSignal) -> Void
    ) async -> Outcome {
        guard await takeTurn() else { return .cancelled }
        defer { passTurn() }
        for _ in 0..<Self.maxAsks {
            let asked = EPGAskStamp(published: consumerGuard.epoch)
            guard let signal = await ChannelGroupScreen.readSourceSignal(read, onFailure: onFailure) else { return .cancelled }
            // Ab hier bis `assign` gibt es keine Suspension.
            switch EPGStandVerdict.judge(
                // Ein von einer neueren Kennung überholter `restartingTask`-Lauf zählt als abgebrochen (B-985).
                asked: asked, now: EPGAskStamp(published: consumerGuard.epoch),
                isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun, isActive: true
            ) {
            case .current:
                assign(signal)
                return .assigned
            case .askAgain: continue
            case .drop: return .cancelled
            }
        }
        return .exhausted
    }

    private func takeTurn() async -> Bool {
        if !running {
            running = true
            return true
        }
        let ticket = Ticket()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                waiters.append(Waiter(ticket: ticket, continuation: continuation))
            }
        } onCancel: {
            if ticket.cancel() { Task { @MainActor in self.dropCancelledWaiters() } }
        }
    }

    /// Nur für Tests: läuft nach der einen Durchsicht der Warteliste und vor dem Entfernen; in der App `nil`.
    var afterCancelledScanForTesting: (@MainActor () -> Void)?

    /// **Eine Durchsicht, ein Zustand**: Die Warteliste wird in einem Durchlauf aufgeteilt; jede
    /// entfernte Fortsetzung wird genau einmal fortgesetzt. Wer nach der Durchsicht abgebrochen wird, bleibt mit
    /// abgebrochenem Ticket in der Liste: Seine eigene Aufräum-Task beziehungsweise die Übergabe findet ihn und setzt ihn fort.
    private func dropCancelledWaiters() {
        var kept: [Waiter] = []
        var dropped: [Waiter] = []
        for waiter in waiters {
            if waiter.ticket.isCancelled { dropped.append(waiter) } else { kept.append(waiter) }
        }
        afterCancelledScanForTesting?()
        waiters = kept
        for waiter in dropped { waiter.continuation.resume(returning: false) }
    }

    /// Gibt das Tor an den Ersten weiter, der noch wartet; sonst wird es frei.
    private func passTurn() {
        while !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            if waiter.ticket.grant() {
                waiter.continuation.resume(returning: true)
                return
            }
            waiter.continuation.resume(returning: false)
        }
        running = false
    }
}
