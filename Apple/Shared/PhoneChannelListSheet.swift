#if os(iOS)
import IPTVDesignSystem
import IPTVPlayerSession
import IPTVModels
import IPTVSync
import SwiftData
import SwiftUI

/// Senderliste der geöffneten Live-Gruppe (B-562). Promo-Zeilen werden mit
/// `ChannelTitleFilter.visiblePage` ausgeblendet; Vorwärts- und Rückwärts-Cursor laufen über
/// rohe Katalogoffsets.
///
/// Sheet-Rahmen (Breite/Glass-Hintergrund/Header-Stil) wiederverwendet aus Task 2
/// (`PhonePlayerTrackSheet`) — der Inhalt selbst ist eine scrollbare, paginierte Liste statt zweier
/// fester Spalten. Zeilen wiederverwenden `ChannelRow` (Muster `ChannelGroupScreen`) + eine EIGENE
/// `NowNextViewStore`-Instanz (eigener Lebenszyklus, NICHT die private Instanz in
/// `PlayerZapController`, die dem 9a/11c-Banner-Pfad gehört).
///
/// **Dark-Overlay-Kontrast:** `.environment(\.colorScheme, .dark)` auf dem Listenbereich erzwingt
/// lesbare Dark-System-Textfarben für `ChannelRow` (das Sheet liegt immer auf dunklem Video-Scrim,
/// unabhängig vom App-Modus) — reine Wiederverwendung, kein `ChannelRow`-Fork.
///
/// **Auswahl:** Die vorbereitete V2-Ansicht zentriert das Fenster auf den gewählten absoluten Index
/// und meldet danach den frisch geladenen Snapshot an ihren Aufrufer.
struct PhoneChannelListSheet: View {
    let sourceID: UUID
    let groupTitle: String?
    let zapController: PlayerZapController
    let onSelect: (Int) async -> Bool
    let onClose: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parentalControl
    @State private var channels: [CachedChannelSnapshot] = []
    /// Rohe Katalogposition je sichtbarer Zeile — parallel zu `channels`, nie die
    /// gefilterte Display-Position (B-607 / B-562).
    @State private var channelRawOffsets: [Int] = []
    @State private var isLoadingInitial = true
    @State private var isLoadingMore = false
    @State private var reachedEnd = false
    /// Nächster absoluter Offset fürs Vorwärts-Nachladen am Listenende.
    @State private var offset = 0
    /// Absoluter Index von `channels[0]`: Die Liste startet um den laufenden Sender
    /// herum statt bei 0, deshalb ist die lokale Array-Position NICHT mehr der absolute Index —
    /// `indexedChannels` rechnet ihn über `baseOffset` zurück (Markierung/Auswahl/Scroll brauchen ihn).
    @State private var baseOffset = 0
    /// Rückwärts-Pagination: `channels[0]` ist am Gruppenanfang angekommen.
    @State private var reachedStart = false
    @State private var isLoadingPrevious = false
    /// Erst nach echtem Nutzer-Scroll rückwärts nachladen — der programmatische Scroll-zum-aktuellen
    /// beim Öffnen darf kein rückwärtiges Vorladen auslösen.
    @State private var userHasScrolled = false
    @State private var nowNextStore: NowNextViewStore?
    /// In-Flight-Guard (Muster jüngerer Fixes im Projekt, z. B. B-525 Doppel-Submit-Schutz):
    /// verhindert überlappende Auswahl-Läufe bei einem versehentlichen Doppel-Tap.
    @State private var isSelecting = false
    /// Scrollt genau EINMAL pro Sheet-Öffnung zum aktuellen Sender — kein wiederholtes Springen
    /// bei jedem Nachladen/Re-Render.
    @State private var didScrollToCurrent = false

    private static let pageSize = 200
    /// Gleiche Breite wie `PhonePlayerTrackSheet` (Task 2) — beide Sheets docken visuell konsistent
    /// am selben Rand (s. `PhonePlayerOverlay.isAnySheetOpen`-Trailing-Berechnung, die dieselbe
    /// Konstante wiederverwendet statt einer zweiten).
    static var width: CGFloat { PhonePlayerTrackSheet.width }

    private static var headerTextColor: Color { PlayerChromePalette.textPrimary }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            sheetContent
                .frame(width: Self.width)
                // R8a-1: Das Blatt hat feste Breite 340 → Klasse S, aus der Breite, nicht der Size Class.
                .logoFieldClass(windowWidth: Self.width)
                .frame(maxHeight: .infinity)
                .designMeasured("player.sheet")
                .background(PlayerSheetBackdrop())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .task {
            if nowNextStore == nil {
                nowNextStore = NowNextViewStore(container: modelContext.container, sourceID: sourceID)
            }
            await loadInitial()
        }
    }
}

// MARK: - Hintergrund/Rahmen (Muster `PhonePlayerTrackSheet`, Task 2)

private extension PhoneChannelListSheet {
    /// B-876: dieselbe Sichtbarkeitsregel wie beim Zappen (Platzhalter und einzeln gesperrte Sender
    /// entfallen); die rohen Positionen laufen mit, die Zählung bleibt roh. Der Stand wird bei jeder
    /// Seite frisch gelesen.
    var sheetVisibility: (CachedChannelSnapshot) -> Bool {
        PlayerZapController.visibility(contentLock: parentalControl.snapshotBox)
    }

    // **Grund: durchscheinendes Schwarz ohne Weichzeichner — Nutzerentscheid am 2026-08-24** (hier lag bis dahin
    // zusätzlich ein `.ultraThinMaterial`; ein Weichzeichner über laufendem Video muss in jedem Videobild neu
    // berechnet werden, die schwarze Deckung von 78 % hat ohnehin fast nichts durchgelassen). Seit R9-3 teilen alle
    // drei Blätter diesen Grund (`PlayerSheetBackdrop`, N5); mit „Transparenz reduzieren“ oder „Kontrast erhöhen“
    // ist er deckend (Fassung 2, F3: bewusste Verbesserung, vorher zeichnete die Senderliste immer 78 %).

    var sheetContent: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            header
                .padding(.horizontal, PlayerChromeMetrics.sheetEdge)
            listContent
        }
        .padding(.top, PlayerChromeMetrics.sheetTopInset)
        .padding(.bottom, PlayerChromeMetrics.sheetEdge)
    }

    var header: some View {
        HStack {
            Text("Sender")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(Self.headerTextColor)
                .lineLimit(2)
            Spacer(minLength: Spacing.s12)
            PlayerSheetCloseButton(action: onClose)
        }
    }
}

// MARK: - Liste (gedeckelt, paginiert)

private extension PhoneChannelListSheet {
    @ViewBuilder
    var listContent: some View {
        if isLoadingInitial {
            VStack {
                Spacer(minLength: 0)
                ProgressView().tint(.white)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if channels.isEmpty {
            VStack {
                Spacer(minLength: 0)
                Text("Keine Kanäle")
                    .foregroundStyle(Self.headerTextColor.opacity(0.7))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(indexedChannels) { indexed in
                        row(for: indexed)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
                            .id(indexed.id)
                            // Ein-Schuss-Nachladen: vorwärts an der letzten, rückwärts an der ersten
                            // GELADENEN Zeile (absoluter Index; Rückwärts-Guard in `loadPrevious`).
                            .task {
                                if indexed.index == channelRawOffsets.last {
                                    await loadMore()
                                }
                                if indexed.index == channelRawOffsets.first {
                                    await loadPrevious(proxy: proxy)
                                }
                            }
                    }
                    if isLoadingMore {
                        HStack {
                            Spacer()
                            ProgressView().tint(.white)
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // Dark-Overlay-Kontrast (Typ-Doku oben): erzwingt lesbare System-Textfarben für
                // `ChannelRow`, unabhängig vom App-weiten Hell/Dunkel-Modus.
                .environment(\.colorScheme, .dark)
                // Erst ein echter Nutzer-Drag schaltet die Rückwärts-Pagination frei — der
                // programmatische Scroll-zum-aktuellen beim Öffnen ist KEIN Drag.
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in userHasScrolled = true })
                .task {
                    guard !didScrollToCurrent, let currentIndex = zapController.currentIndex else { return }
                    // Marker erst bei echtem Treffer setzen: sonst würde ein noch
                    // nicht geladener aktueller Sender den Ein-Schuss-Scroll verbrauchen. `loadInitial`
                    // lädt die Zeile vor dem ersten Render bereits, dieser Guard bleibt defensiv.
                    if let match = indexedChannels.first(where: { $0.index == currentIndex }) {
                        didScrollToCurrent = true
                        proxy.scrollTo(match.id, anchor: .center)
                    }
                }
            }
        }
    }

    func row(for indexed: PhoneSheetIndexedChannelRow) -> some View {
        let isCurrent = indexed.index == zapController.currentIndex
        return ChannelRow(
            channel: indexed.channel,
            nowNextStore: nowNextStore,
            onTap: { selectChannel(indexed.channel, absoluteIndex: indexed.index) }
        )
        // B-732: Erst das hier lässt SwiftUI die Zeile überspringen — die blosse
        // `Equatable`-Konformität genügt ihm nicht. Bedingung und Belege stehen am `==` in
        // `ChannelRow`. Die Fläche und der Haken für den laufenden Sender liegen bewusst
        // AUSSERHALB und bleiben deshalb aktuell, obwohl sie nicht Teil des Vergleichs sind.
        .equatable()
        .padding(.vertical, Spacing.s4)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: Radius.touch.medium, style: .continuous)
                    .fill(PlayerChromePalette.activeRowGround)
            }
        }
        .overlay(alignment: .trailing) {
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(.footnote, weight: .semibold))
                    .dynamicTypeSize(.large)
                    .foregroundStyle(PlayerChromePalette.checkmark)
                    .padding(.trailing, Spacing.s12)
                    .accessibilityHidden(true)
            }
        }
        .disabled(isSelecting)
        // Zustand nie nur über Fläche und Häkchen — VoiceOver sagt „ausgewählt" selbst an
        // (Muster `PhonePlayerTrackSheet.row`).
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    var indexedChannels: [PhoneSheetIndexedChannelRow] {
        zip(channelRawOffsets, channels).map { PhoneSheetIndexedChannelRow(index: $0, channel: $1) }
    }
}

// MARK: - Laden (gedeckelt, DB-seitig gefiltert — Muster `ChannelGroupScreen`)

private extension PhoneChannelListSheet {
    func loadInitial() async {
        isLoadingInitial = true
        isLoadingMore = false
        channels = []
        channelRawOffsets = []
        reachedEnd = false
        // NICHT von Offset 0 bis zum laufenden Sender vorladen (bei großen Gruppen
        // ~100 sequenzielle Cache-Reads + fast die ganze Liste materialisiert + EPG-Prewarm für alle
        // übersprungenen Zeilen — verletzt die gedeckelte Katalog-Pagination, Regel 7). Stattdessen
        // genau EINE Seite um den laufenden Sender laden (Fensteranfang eine halbe Seite davor, sodass
        // er zentriert erscheint), danach wie gehabt am Listenende weiter. `baseOffset` hält den
        // absoluten Index von `channels[0]` fürs Markieren/Auswählen/Scrollen.
        let current = zapController.currentIndex ?? 0
        baseOffset = max(0, current - Self.pageSize / 2)
        offset = baseOffset
        reachedStart = baseOffset == 0
        isLoadingPrevious = false
        await fetchPage()
        isLoadingInitial = false
    }

    func loadMore() async {
        guard !isLoadingMore, !reachedEnd else { return }
        isLoadingMore = true
        await fetchPage()
        isLoadingMore = false
    }

    /// Lädt EINE Seite VOR dem Fensteranfang und stellt sie voran (Sender VOR dem
    /// laufenden erreichbar, ohne von 0 vorzuladen). Nur nach echtem Nutzer-Scroll; `scrollTo(alte
    /// erste Zeile, .top)` nach dem Voranstellen verhindert den sichtbaren Sprung.
    func loadPrevious(proxy: ScrollViewProxy) async {
        guard userHasScrolled, !isLoadingPrevious, !reachedStart else { return }
        isLoadingPrevious = true
        defer { isLoadingPrevious = false }
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        while !reachedStart {
            let newStart = max(0, baseOffset - Self.pageSize)
            let limit = baseOffset - newStart
            guard limit > 0 else { reachedStart = true; return }
            // B-903: dieselbe Ordnung wie Liste und Zap-Fenster — aus dem eingefrorenen Kontext.
            let page = try? await cache.liveChannelPage(
                sourceID: sourceID, groupTitle: groupTitle, order: zapController.context.order,
                limit: limit, offset: newStart
            )
            // B-633: Ein Fehler beim Rückwärtsladen ist nicht mit dem Gruppenanfang gleichzusetzen.
            // Fenster und Anker bleiben unverändert, damit ein späteres Scrollen erneut laden kann.
            guard let page else { return }
            guard !page.isEmpty else { reachedStart = true; return }
            let visible = ChannelTitleFilter.visiblePage(page, pageOffset: newStart, isVisible: sheetVisibility)
            baseOffset = newStart
            if newStart == 0 { reachedStart = true }
            if visible.elements.isEmpty { continue }
            let anchorID = indexedChannels.first?.id
            channels.insert(contentsOf: visible.elements, at: 0)
            channelRawOffsets.insert(contentsOf: visible.rawOffsets, at: 0)
            if let anchorID {
                proxy.scrollTo(anchorID, anchor: .top)
            }
            return
        }
    }

    func fetchPage() async {
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        let result = try? await cache.liveChannelPage(
            sourceID: sourceID, groupTitle: groupTitle, order: zapController.context.order,
            limit: Self.pageSize, offset: offset
        )
        guard let page = result else {
            // B-633: Ein fehlgeschlagener Cache-Read ist kein Listenende. Der nächste
            // Nachlade-Auslöser kann deshalb denselben Offset erneut versuchen.
            return
        }
        let visible = ChannelTitleFilter.visiblePage(page, pageOffset: offset, isVisible: sheetVisibility)
        channels.append(contentsOf: visible.elements)
        channelRawOffsets.append(contentsOf: visible.rawOffsets)
        offset += page.count
        if page.count < Self.pageSize {
            reachedEnd = true
        } else if visible.elements.isEmpty {
            await fetchPage()
        }
    }

    func selectChannel(_ channel: CachedChannelSnapshot, absoluteIndex: Int) {
        guard !isSelecting else { return }
        isSelecting = true
        Task {
            defer { isSelecting = false }
            _ = await onSelect(absoluteIndex)
        }
    }
}

/// Siehe `ChannelGroupScreen.PhoneSheetIndexedChannelRow` — `id` kombiniert
/// Fenster-Position und `channel.id`, damit Duplikat-`streamID`s innerhalb derselben Seite keine
/// `ForEach`-ID-Kollision auslösen. Eigene, dateilokale Kopie (der Typ dort ist `private`).
private struct PhoneSheetIndexedChannelRow: Identifiable {
    let index: Int
    let channel: CachedChannelSnapshot
    var id: String { "\(index)|\(channel.id)" }
}

#endif
