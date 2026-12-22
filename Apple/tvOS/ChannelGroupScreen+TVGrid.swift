import SwiftUI
import IPTVEPG
import IPTVModels
import IPTVSync
import IPTVDesignSystem
import IPTVPresentation

// MARK: - Raster auf dem Apple TV (B-878 D)

/// **tvOS-Fokuskennung einer Rasterzelle** (B-878 D).
///
/// - `.now`: das **eine jetzt-verankerte Fokusziel** jeder Spur, das den Sender startet — die
///   laufende Sendung, die Lücke mit „jetzt", die Leerspur eines Senders ohne EPG und, solange die
///   Spur noch lädt (oder ihr Lesen scheiterte), ein Platzhalter über das ganze Fenster. So hat
///   jede Spur in jedem Zustand genau ein startendes Ziel, und dessen Kennung bleibt beim
///   Übergang „lädt" → „geladen" dieselbe. Ausgerichtet auf die Cursor-Zeit wird beim Fertigladen
///   über ein eigenes Ereignis (`EPGFocusCoordination`), nicht über diese Kennung.
/// - `.programme(start)`: jede andere Sendung, über ihren Segmentbeginn — stabil über
///   Nachladen und Invalidierung, solange die Sendung dieselbe ist.
nonisolated struct EPGGridFocusID: Hashable, Sendable {
    enum Slot: Hashable, Sendable {
        case now
        case programme(Date)
    }

    let lane: String
    let slot: Slot

    /// Die Kennung eines Segments: startet es den Sender, ist es das Jetzt-Ziel der Spur.
    static func slot(for segment: EPGGridLayout.Segment, laneHasProgrammes: Bool, at now: Date) -> Slot {
        let presentation = EPGGridCellPresentation.make(segment: segment, laneHasProgrammes: laneHasProgrammes, at: now)
        return presentation.activation == .startChannel ? .now : .programme(segment.range.lowerBound)
    }

    /// Das Fokusziel einer Spur zur Cursor-Zeit. Ohne geladene Sendungen das
    /// Jetzt-Ziel (Platzhalter oder Leerspur), das den ganzen Zeitraum abdeckt.
    static func target(lane: String, state: EPGGridLaneState, cursor: Date, now: Date) -> EPGGridFocusID {
        let fallback = EPGGridFocusID(lane: lane, slot: .now)
        guard case .loaded(let data) = state,
              let index = EPGFocusCursor.focusTarget(in: data.segments, cursor: cursor, now: now) else {
            return fallback
        }
        return EPGGridFocusID(
            lane: lane, slot: slot(for: data.segments[index], laneHasProgrammes: data.hasProgrammes, at: now)
        )
    }
}

extension ChannelGroupScreen {
    /// Das Raster als eigener Zweig mit denselben Filtern wie die Liste: Alle/HD aus
    /// dem geladenen Fenster, ★ aus dem Favoriten-Bestand.
    func tvGridBranch(store: EPGGridViewStore) -> some View {
        tvFilteredContent {
            TVEPGGridBranch(
                store: store,
                rows: tvGridRows,
                favoriteStreamIDs: favoriteStreamIDs,
                isPlayerPresented: selectedPlayback != nil,
                onStart: { row in selectChannel(row.channel, windowIndex: row.windowIndex) },
                onLoadMore: { Task { await tvLoadMoreForFilter() } },
                onReturnToToggle: { tvLayoutFocusRequest += 1 }
            )
            // R8a-3: Mit Rand 80 ab Fensterkante (`tvCanvasEdges`) malte die Zeitachse in den leeren Rand (Zellen und Trennlinien
            // bei x < 80, am Simulator gesehen): Die Rasterfläche zieht ihren Zuschnitt bis an die Fensterkante. Der äußere Zuschnitt
            // hält sie auf der Rasterfläche (Rand 80, dieselbe Zahl wie der Innenabstand der Hülle); die Hülle selbst bleibt unberührt.
            .mask { Rectangle().padding(.horizontal, tvEdge) }
        }
    }
}

/// **Die tvOS-Hülle des Rasters:** Fokus, Zeit-Cursor, Menü-Taste, Fußzeile und Info-Blatt. Das
/// Raster selbst ist das geteilte `EPGGridView` (kein eigener tvOS-Nachbau).
///
/// **Fokusmodell:**
/// - Jede Spur ist ein eigener Fokusbereich mit genau einem jetzt-verankerten Ziel, das den Sender
///   startet (`EPGGridFocusID.Slot.now`) — auch solange sie lädt oder keine Programmdaten hat.
/// - Hoch/runter: Der Zeit-Cursor bleibt stehen; die neue Spur fokussiert die Zelle zur Cursor-Zeit
///   (`.defaultFocus` mit `.userInitiated` in `EPGGridLaneHost`).
/// - Links/rechts: Das System wandert zur Nachbarzelle derselben Spur; danach setzt diese Hülle den
///   Cursor (`EPGFocusCursor.cursor(afterMovingTo:…)`).
/// - Die waagerechte Achse folgt dem Cursor in der Zeitdomäne (`EPGFocusCursor.leadingTime`) und
///   wird vom Raster festgehalten — das System-Fokusscrollen hätte eine Sechs-Stunden-Sendung nach
///   eigenem Ermessen ausgerichtet und die Achse um Stunden verschoben.
///
/// **Menü-Taste:** Steht der Fokus im Raster, holt der erste Druck ihn auf den Ansicht-Umschalter
/// (`onExitCommand` hängt nur am Raster). Steht er dort, gilt die Taste wieder dem System: Der
/// zweite Druck verlässt die Kategorie.
struct TVEPGGridBranch: View {
    let store: EPGGridViewStore
    let rows: [EPGGridRow]
    let favoriteStreamIDs: Set<String>
    let isPlayerPresented: Bool
    let onStart: (EPGGridRow) -> Void
    let onLoadMore: () -> Void
    let onReturnToToggle: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focusedCell: EPGGridFocusID?
    @State private var axis = EPGGridFocusAxis(cursor: .now)
    @State private var info: EPGGridInfoItem?
    /// „Sender jetzt ansehen" im Blatt: Der Player startet erst NACH dem Schließen (`onDismiss`),
    /// sonst kollidieren Blatt und Player-Cover.
    @State private var pendingStart: EPGGridRow?
    /// Zuletzt verbuchter Fokus samt Inhaltsstand seiner Spur — Grundlage, um Nutzerbewegung von
    /// datengetriebenen Fokuswechseln zu unterscheiden (`EPGFocusCoordination.classify`).
    @State private var focusRecord: FocusRecord?
    /// Eine Zelle, auf die diese Hülle den Fokus selbst gesetzt hat. Kommt er dort an, wird das
    /// verbucht, aber weder als Bewegung gedeutet noch erneut umgelenkt.
    @State private var expectedFocus: EPGGridFocusID?
    /// Rückfokus nach dem Player, an dessen Lebenszyklus gebunden.
    @State private var restore = EPGFocusRestore<EPGGridFocusID>()
    /// Zuletzt verbuchte Zelle — bleibt stehen, wenn der Fokus das Raster verlässt (Player-Start).
    @State private var lastFocused: EPGGridFocusID?

    private struct FocusRecord: Equatable {
        let id: EPGGridFocusID
        let version: EPGFocusCoordination.LaneVersion
    }

    var body: some View {
        let window = store.window
        VStack(alignment: .leading, spacing: 0) {
            EPGGridView(
                rows: rows,
                window: window,
                scrollToNowRequest: store.scrollToNowRequest,
                onReachEnd: onLoadMore,
                focusAxis: axis
            ) { row, metrics, render in
                EPGGridLaneHost(
                    row: row, store: store, window: window, metrics: metrics, render: render,
                    // Die Spalte zeigt den Stern; umgeschaltet wird in der Listenansicht (Plan §4).
                    isFavorite: favoriteStreamIDs.contains(row.channel.streamID),
                    onActivate: handle,
                    onToggleFavorite: {},
                    focus: $focusedCell,
                    axis: axis,
                    onContentChange: laneContentChanged
                )
            }
            // Betritt man die Kategorie mit gespeichertem Raster, landet der erste Fokus auf dem
            // Jetzt-Ziel der ersten Spur — ohne diese Vorgabe nahm das System die erste gebaute
            // Zelle, eine längst gelaufene Sendung links außerhalb des Bilds (Fokusprotokoll).
            // Nur `.automatic`: Beim Umschalten bleibt der Fokus auf dem Umschalter.
            .defaultFocus($focusedCell, rows.first.map { EPGGridFocusID(lane: $0.id, slot: .now) })
            // Nur hier, nicht am Bildschirm: Steht der Fokus auf dem Umschalter, verlässt die
            // Menü-Taste die Kategorie wie gewohnt.
            .onExitCommand(perform: onReturnToToggle)
            footer
        }
        .padding(.horizontal, Spacing.s80)
        .onChange(of: focusedCell) { old, new in
            follow(from: old, to: new)
        }
        .onAppear { store.resume() }
        .onDisappear { restore.invalidate() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { store.refreshAnchorIfNeeded() }
        }
        .onChange(of: isPlayerPresented) { _, presented in
            if presented {
                restore.presentationStarted(focused: focusedCell ?? lastFocused, epoch: store.epoch)
            } else {
                store.refreshAnchorIfNeeded()
                if let saved = restore.presentationEnded(
                    currentFocus: focusedCell, epoch: store.epoch, isAvailable: { focusedRange(of: $0) != nil }
                ) {
                    move(to: saved)
                }
            }
        }
        .sheet(item: $info, onDismiss: startPendingChannel) { item in
            TVEPGProgrammeInfoSheet(item: item, store: store) {
                pendingStart = item.row
                info = nil
            }
        }
    }

    private var footer: some View {
        Text("◀ ▶ durch die Zeit · ▲ ▼ Sender · Halten: Info · Menü: zurück zum Umschalter")
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .lineLimit(1)
            .padding(.top, Spacing.s16)
            .padding(.bottom, Spacing.s8)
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

    // MARK: - Zeit-Cursor

    /// Nach jedem Fokuswechsel. Was er bedeutet, entscheidet `EPGFocusCoordination` aus Ereignissen:
    /// - Rückfokus nach dem Player hat Vorrang (nur der erste Systemfokus danach);
    /// - von außen (`entered`) oder nach einer Inhaltsänderung der Spur (`contentChanged`) wird auf
    ///   das Ziel zur Cursor-Zeit ausgerichtet, der Cursor bleibt;
    /// - nur `horizontal` (dieselbe Spur, unveränderter Inhalt) bewegt den Cursor.
    /// Danach hält die Achse den Fokuspunkt sichtbar — ohne Sprung, wenn er es schon ist.
    private func follow(from old: EPGGridFocusID?, to new: EPGGridFocusID?) {
        if let saved = restore.focusChanged(
            from: old, to: new, epoch: store.epoch, isAvailable: { focusedRange(of: $0) != nil }
        ) {
            move(to: saved)
            return
        }
        guard let new else {
            focusRecord = nil
            if let expected = expectedFocus, expected != old {
                // Eine eigene Zuweisung kam im selben Durchgang wie der Austausch der Ansicht nicht
                // an (beobachtet bei `invalidateAll()`: der Platzhalter entsteht erst mit diesem
                // Durchgang). Einmal nach dem Durchgang erneut setzen — ohne Wartezeit, und nur,
                // solange niemand sonst den Fokus genommen hat.
                Task { @MainActor in
                    guard focusedCell == nil, expectedFocus == expected, focusedRange(of: expected) != nil else {
                        return
                    }
                    focusedCell = expected
                }
                return
            }
            // Fokus hat das Raster verlassen (Umschalter, Blatt, Player).
            expectedFocus = nil
            return
        }
        let version = laneVersion(new.lane)
        var change = EPGFocusCoordination.classify(
            previous: focusRecord.map { (lane: $0.id.lane, version: $0.version) }, newLane: new.lane, current: version
        )
        if new == expectedFocus {
            // Selbst gesetzt: verbuchen, nicht deuten.
            expectedFocus = nil
            change = .vertical
        } else if change == .entered || change == .contentChanged {
            let target = target(inLane: new.lane)
            if target != new {
                move(to: target)
                return
            }
        }
        let previous = focusRecord?.id
        focusRecord = FocusRecord(id: new, version: version)
        lastFocused = new
        lockAxis(on: new, horizontalFrom: change == .horizontal ? previous : nil)
    }

    /// Eine Spur hat ihren Inhalt geändert (fertig geladen, geleert, neue Epoche). Steht der Fokus
    /// in ihr, wird er einmal auf das Ziel des **unveränderten** Cursors ausgerichtet — auch wenn das
    /// System die stabile Jetzt-Kennung behalten und keinen Fokuswechsel gemeldet hat. Geleert
    /// (`invalidateAll()`) ist das Ziel ihr Jetzt-Platzhalter: Der Fokus bleibt in der Spur, statt
    /// dass das System eine beliebige andere wählt; nach dem Neuladen folgt der Abgleich erneut.
    private func laneContentChanged(lane: String, version: EPGFocusCoordination.LaneVersion) {
        // Unabhängig vom Rasterfokus — während des Players gibt es keinen.
        restore.epochChanged(to: version.epoch)
        guard let record = focusRecord,
              EPGFocusCoordination.shouldAlignAfterContentChange(
                  focused: (lane: record.id.lane, version: record.version), changedLane: lane, current: version
              ) else { return }
        let target = target(inLane: lane)
        if focusedCell == target {
            focusRecord = FocusRecord(id: target, version: version)
            lockAxis(on: target, horizontalFrom: nil)
        } else {
            move(to: target)
        }
    }

    /// Setzt den Fokus selbst; `follow` verbucht die Ankunft, ohne sie als Bewegung zu deuten.
    private func move(to id: EPGGridFocusID) {
        expectedFocus = id
        focusedCell = id
    }

    /// Cursor (nur nach einer Bewegung links/rechts aus `previous`) und festgehaltener linker Rand.
    private func lockAxis(on id: EPGGridFocusID, horizontalFrom previous: EPGGridFocusID?) {
        guard let range = focusedRange(of: id) else { return }
        let window = store.window
        let visible = axis.visible ?? window
        var cursor = axis.cursor
        if let previous, previous != id, let before = focusedRange(of: previous) {
            let direction: EPGFocusCursor.Direction = range.lowerBound >= before.lowerBound ? .right : .left
            cursor = EPGFocusCursor.cursor(afterMovingTo: range, direction: direction, visible: visible)
            axis.moveCursor(to: cursor)
        }
        let leading = EPGFocusCursor.leadingTime(
            current: visible.lowerBound,
            visibleSpan: visible.upperBound.timeIntervalSince(visible.lowerBound),
            focusing: range, cursor: cursor, window: window
        )
        axis.lock(leading: leading)
    }

    private func laneVersion(_ lane: String) -> EPGFocusCoordination.LaneVersion {
        EPGFocusCoordination.LaneVersion(epoch: store.epoch, isLoaded: isLoaded(lane: lane))
    }

    private func state(ofLane lane: String) -> EPGGridLaneState? {
        guard let row = rows.first(where: { $0.id == lane }) else { return nil }
        return row.lookup.map { store.box(for: $0).state } ?? store.emptyLane
    }

    private func isLoaded(lane: String) -> Bool {
        if case .loaded = state(ofLane: lane) { return true }
        return false
    }

    private func target(inLane lane: String) -> EPGGridFocusID {
        EPGGridFocusID.target(
            lane: lane, state: state(ofLane: lane) ?? .notLoaded, cursor: axis.cursor, now: .now
        )
    }

    /// Der Zeitraum der Zelle hinter einer Fokuskennung. Das Jetzt-Ziel einer noch ladenden Spur
    /// deckt das ganze Fenster ab.
    private func focusedRange(of id: EPGGridFocusID) -> Range<Date>? {
        guard let state = state(ofLane: id.lane) else { return nil }
        guard case .loaded(let data) = state else { return store.window }
        let now = Date.now
        let segment = data.segments.first { segment in
            EPGGridFocusID.slot(for: segment, laneHasProgrammes: data.hasProgrammes, at: now) == id.slot
        }
        return segment?.range ?? (id.slot == .now ? store.window : nil)
    }
}

// MARK: - Info-Blatt

/// **Info-Blatt einer Sendung auf dem Apple TV** (B-878 D): Sender, Titel, Tag und Zeit, „Sender
/// jetzt ansehen" und die Beschreibung.
///
/// - Lange Beschreibungen bleiben erreichbar: Jeder Leseblock (höchstens rund 400 Zeichen,
///   `ProgrammeDescriptionBlocks`) ist ein fokussierbarer `TVReadingBlock` — auf tvOS bewegt sich ein Scrollbereich nur, wenn der Fokus wandert (B-789).
/// - Der Knopf schließt nur das Blatt; den Player startet die Hülle im `onDismiss`.
/// - Die Menü-Taste schließt das Blatt (System).
struct TVEPGProgrammeInfoSheet: View {
    let item: EPGGridInfoItem
    let store: EPGGridViewStore
    let onWatch: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var description: EPGDescriptionState = .loading

    /// Breite des Textblocks: Raster 1920 mit Rand 96 je Seite, höchstens die Fließtextbreite plus Streifen.
    private static let contentWidth = GridMetrics(windowWidth: 1920, isTV: true).readableTextWidth + Spacing.s96 * 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Spacing.s16) {
                    EPGChannelLogo(
                        logoURL: item.row.channel.logoURL, name: item.row.channel.name,
                        slot: EPGChannelLogo.tvInfoSheetSlot, epgIcon: item.row.channel.epgIconKey
                    )
                    if item.row.channel.isRadio {
                        RadioGlyph()
                    }
                    Text(verbatim: item.row.channel.name)
                        .font(TextRole.description.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .lineLimit(1)
                        // Das Symbol davor ist für VoiceOver versteckt — die Ansage trägt der Name.
                        .accessibilityLabel(Text(verbatim: item.row.channel.isRadio
                            ? "\(item.row.channel.name), \(String(localized: "Radio"))" : item.row.channel.name))
                }
                Text(verbatim: item.programme.title)
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(3)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .padding(.top, Spacing.s20)
                    .accessibilityAddTraits(.isHeader)
                TimelineView(.everyMinute) { context in
                    Text(verbatim: EPGGridText.infoTimeLine(for: item.programme, now: context.date))
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                .padding(.top, Spacing.s8)
                watchButton
                    .padding(.top, Spacing.s32)
                descriptionView
            }
            .frame(maxWidth: Self.contentWidth, alignment: .leading)
            .padding(.horizontal, Spacing.s96)
            .padding(.vertical, Spacing.s80)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DesignTokens.background(for: colorScheme))
        .task(id: EPGDescriptionTaskID(item: item.id, revision: store.descriptionRevision)) {
            // B10: Ein verworfener Rücklauf weist nichts zu; die Aufgabe startet neu, sobald die Spur wieder steht.
            if let loaded = await EPGDescriptionState.load(for: item, from: store) { description = loaded }
        }
    }

    @ViewBuilder
    private var descriptionView: some View {
        switch description {
        case .loading:
            EmptyView()
        case .none:
            Text("Keine Beschreibung vorhanden")
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.top, Spacing.s32)
        case .text(let text):
            VStack(alignment: .leading, spacing: Spacing.s4) {
                ForEach(Array(ProgrammeDescriptionBlocks.split(text).enumerated()), id: \.offset) { _, block in
                    TVReadingBlock(colorScheme: colorScheme) {
                        Text(verbatim: block)
                            .font(TextRole.body.font)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // Der Streifen des Leseblocks sitzt links neben dem Text, nicht über ihm.
            .padding(.leading, -Spacing.s32)
            .padding(.top, Spacing.s32)
        }
    }

    private var watchButton: some View {
        Button(action: onWatch) {
            Text("Sender jetzt ansehen")
        }
        .buttonStyle(.leinwandPrimary(controls: .tv))
        .accessibilityHint(Text("Startet, was auf diesem Sender gerade läuft"))
    }
}
