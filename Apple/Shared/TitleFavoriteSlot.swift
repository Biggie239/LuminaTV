import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

// MARK: - TVTitleFavorite

/// **Was eine Seite dem Stern-Platz der Apple-TV-Knopfreihe mitgibt** (B-908 P5b-3c, Plan §29.23.3 D). Der Wert steht, wenn die
/// Hülle arbeitet, die Auswahl-Naht (`titleStarGate`) offen und der Nutzerschalter an ist — **unabhängig vom Deck**. Das Deck
/// selbst kommt und geht (`current`); der Platz bleibt, damit der Fokus nicht wandert.
struct TVTitleFavorite {
    /// Die eigene Fassung der Seite: worauf der heutige Stern wirkt, solange kein Deck gilt.
    enum Base: Equatable {
        case channel(streamID: String, sourceID: UUID, kind: ChannelKind)
        case series(sourceID: UUID, groupTitle: String?, seriesKey: String)
    }

    /// Das Deck unter dem Stempel von jetzt samt Token der Darstellung und Ursprung der Seite (nie eine Folge).
    struct Current {
        let deck: TitleFavoriteDeck
        let token: DetailVersionToken
        let origin: TitleEntryRef
    }

    let base: Base
    /// **Live gelesen** (nie gemerkt): `nil` heißt Basis-Modus (Deck lädt, nur eine Fassung, Deck entwertet).
    let current: @MainActor () -> Current?
    /// Der Stand von jetzt für den Tipp (Besuch, Einstieg, Lese-Tor, Stempel, Deck); die Geste prüft das Token dagegen.
    let now: @MainActor () -> TitleFavoriteNow?
    /// **Lebt die Seite noch?** Lebender Besuch und lebender Einstieg der Hülle, live gelesen. Der Titel-Tipp
    /// prüft beides über `now`; der Basis-Tipp fragt hier, damit auch er nur unter der Identität seiner Entstehung wirkt.
    let alive: @MainActor () -> Bool
    let rounds: TitleFavoriteRounds
    /// Prüfnaht (nur Tests und Prüfstand), in der App `nil`.
    var probe: (any TitleFavoriteObserving)?
    /// Zählnaht (nur Tests): Wird je Erscheinen des Knopfs gerufen; ein Neuaufbau der Ansicht (neue Identität) zählt mit.
    var onAppear: (@MainActor () -> Void)?
    /// **Das Deck ohne Fassungsdarstellung** (B-908 P6-7b-2, Plan §30.q.1 B): auch bei nur einer freien Fassung, live gelesen. Es
    /// dient der Lesung der entfernten Fassungen; der Titel-Modus gilt über `single` nur bei geltender, nicht leerer Menge.
    var single: @MainActor () -> Current? = { nil }
    /// Der Leser der entfernten Anker (Vorgabe: im Hintergrund-Kontext; Tests tauschen ihn über die Prüfnaht).
    var readGone: TitleFavoriteGoneReader = DetailVersionReading.liveGone
}

// MARK: - TitleFavoriteSlot

/// **Der Stern-Platz der Apple-TV-Knopfreihe** (B-908 P5b-3c): **eine** Ansicht mit **einem** Knopf in jedem Zustand. Nur die
/// Daten wechseln (Abfrage, Anzeige, Tipp-Weg), nie der Baum; so behält der Knopf seine Identität und der Fokus bleibt, wenn
/// ein Deck eintrifft, entfällt oder wiederkehrt (UT1).
///
/// - **Titel-Modus** (`current` vorhanden): Anzeige über `TitleFavoriteMembership` (dieselbe Regel wie im Repository), Tipp über
///   `TitleFavoriteGesture.fire` — dort liegen alle Prüfungen am Tipp (Token, Besuch und Einstieg über `now`).
/// - **Basis-Modus**: Anzeige und Tipp wie der heutige Stern auf der eigenen Fassung (`toggle`, `toggleSeries`).
///
/// **Alte Aktionen (D6):** Eine gemerkte Titel-Aktion nach Deckverlust tut nichts (das Token der Geste passt nicht mehr). Eine
/// gemerkte Basis-Aktion, nachdem ein Deck eingetroffen ist, tut ebenfalls nichts: Sie meldet „nicht angenommen“ und schreibt
/// nichts, damit nie beide Wege zugleich wirken. Eine Aktion wirkt also nur in dem Modus, in dem sie entstand.
///
/// Beschriftungen und Optik wie `DetailFavoriteToggle` (keine neuen Texte). Die Datei kompiliert für beide Plattformen,
/// damit gehostete Tests sie prüfen; auf dem iPhone steht sie nie in der Oberfläche.
struct TitleFavoriteSlot: View {
    let input: TVTitleFavorite
    /// Der Modus dieses Bildes aus der Fassungsdarstellung (aus dem Stand beim Bauen).
    private let shown: TVTitleFavorite.Current?
    /// Das Deck ohne Darstellung (Einzel-Fall); wird zum Titel-Modus, sobald die Menge entfernter Fassungen für es gilt.
    private let single: TVTitleFavorite.Current?

    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query private var candidates: [FavoriteChannel]
    @State private var hold = TitleFavoriteGoneHold()

    init(_ input: TVTitleFavorite) {
        self.input = input
        let current = input.current()
        let single = input.single()
        self.shown = current
        self.single = single
        switch (current ?? single, input.base) {
        case (let deck?, _):
            // Alle Zeilen von Quelle und Art (kein Kennungsprädikat); die Regel und der Basis-Filter wählen.
            let sourceID = deck.deck.sourceID
            let kindRaw = deck.deck.kind.rawValue
            _candidates = Query(filter: #Predicate<FavoriteChannel> { $0.sourceID == sourceID && $0.kindRawValue == kindRaw })
        case (nil, .channel(let streamID, let sourceID, let kind)):
            let kindRaw = kind.rawValue
            _candidates = Query(filter: #Predicate<FavoriteChannel> {
                $0.channelStreamID == streamID && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            })
        case (nil, .series(let sourceID, _, let seriesKey)):
            let kindRaw = ChannelKind.series.rawValue
            _candidates = Query(filter: #Predicate<FavoriteChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.seriesKey == seriesKey
            })
        }
    }

    /// Das Deck, für das die Menge entfernter Fassungen gelesen wird.
    private var goneSource: TVTitleFavorite.Current? { shown ?? single }

    private var key: TitleFavoriteGoneKey? {
        goneSource.map { TitleFavoriteGoneRunner.key(token: $0.token, deck: $0.deck, rows: candidates) }
    }

    /// Die Menge, die für den Schlüssel von jetzt gilt (sonst `.none`).
    private var gone: TitleFavoriteGone {
        guard let goneSource else { return .none }
        return hold.applies(now: key, deck: goneSource.deck)
    }

    /// **Der Modus dieses Bildes:** Titel-Modus aus der Darstellung, oder im Einzel-Fall, sobald die Menge gilt; sonst Basis.
    private var mode: TVTitleFavorite.Current? { shown ?? (gone.isEmpty ? nil : single) }

    /// Die Zeilen der eigenen Fassung (Basis-Modus): der heutige Filter. Quelle und Art der Abfrage kommen im Einzel-Fall vom Deck,
    /// die der eigenen Fassung von der Basis; **Vorbedingung:** beide gleichen sich (Deck und Seite gehören zur selben Quelle und Art).
    /// Der Filter prüft sie deshalb mit, statt die Gleichheit anzunehmen.
    private var ownRows: [FavoriteChannel] {
        switch input.base {
        case .channel(let streamID, let sourceID, let kind):
            candidates.filter { $0.channelStreamID == streamID && $0.sourceID == sourceID && $0.kind == kind }
        case .series(let sourceID, _, let seriesKey):
            candidates.filter { $0.seriesKey == seriesKey && $0.sourceID == sourceID && $0.kind == .series }
        }
    }

    private var isFavorite: Bool {
        if let mode { return TitleFavoriteMembership.isFavorite(rows: candidates, deck: mode.deck, gone: gone) }
        switch input.base {
        case .channel:
            return !ownRows.isEmpty
        case .series(_, let groupTitle, _):
            let folded = FavoriteRepository.foldedSeriesGroup(groupTitle)
            return ownRows.contains { FavoriteRepository.foldedSeriesGroup($0.seriesGroupTitle) == folded }
        }
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = report()
        Button(action: tap) {
            Image(systemName: isFavorite ? "star.fill" : "star")
        }
        #if os(tvOS)
        .buttonStyle(.leinwandSecondary(controls: .tv))
        #endif
        .accessibilityLabel(Text(axLabel))
        .onAppear { input.onAppear?() }
        // Der Lauf hängt am Knopf selbst: Er bleibt in jedem Modus dieselbe Ansicht, der Fokus wandert nicht.
        .restartingTask(id: key) { await loadGone() }
    }

    @MainActor
    private func loadGone() async {
        guard let key, let deck = goneSource?.deck else { return }
        await TitleFavoriteGoneRunner.load(
            key, deck: deck, now: input.now, readGone: input.readGone, context: modelContext, hold: $hold, probe: input.probe
        )
    }

    private func report() {
        input.probe?.observeFavorite(isFavorite: isFavorite, tap: tap)
        if mode == nil { input.probe?.observeBaseStar() }
    }

    private var axLabel: LocalizedStringKey {
        isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen"
    }

    /// Ob für das Deck von jetzt eine Menge entfernter Fassungen gilt — frisch gebaut, nie aus dem Bild (D6 für die Menge).
    @MainActor
    private func goneAppliesNow() -> Bool {
        let now = input.now()
        guard let now else { return false }
        guard case .key(let fresh) = TitleFavoriteGoneRunner.freshKey(now: now, context: modelContext, probe: input.probe) else { return false }
        return !hold.applies(now: fresh, deck: now.deck).isEmpty
    }

    /// P7-4: die Wechsel-Epoche des Nutzerschalters beim Bauen dieses Platzes.
    private let switchGeneration = TitleGroupingUserSetting.generation

    @MainActor
    private func tap() {
        let container = modelContext.container
        if let mode {
            TitleFavoriteGesture.fire(
                token: mode.token, origin: mode.origin, now: input.now, candidates: candidates, gone: gone, rounds: input.rounds,
                container: container, probe: input.probe, switchGeneration: switchGeneration
            )
            return
        }
        // Eine Basis-Aktion nach Deckankunft schreibt nichts (D6): Seit dem Bauen gilt der Titel-Modus, auch über die Menge der
        // entfernten Fassungen. Eine Basis-Aktion einer ersetzten Seite (anderer Besuch oder Einstieg) schreibt ebenfalls nichts.
        guard input.alive(), input.current() == nil, !goneAppliesNow() else {
            input.probe?.noteFavoriteTap(accepted: false)
            return
        }
        input.probe?.noteFavoriteTap(accepted: true)
        let lockBox = parentalControl.snapshotBox
        switch input.base {
        case .channel(let streamID, let sourceID, let kind):
            Task {
                do {
                    try await FavoriteRepository.make(modelContainer: container).toggle(
                        channelStreamID: streamID, sourceID: sourceID, kind: kind, lockBox: lockBox
                    )
                } catch {
                    logQuietFailure(error, "TitleFavoriteSlot.toggle")
                }
            }
        case .series(let sourceID, let groupTitle, let seriesKey):
            let group = FavoriteRepository.foldedSeriesGroup(groupTitle)
            Task {
                do {
                    try await FavoriteRepository.make(modelContainer: container).toggleSeries(
                        sourceID: sourceID, groupTitle: group, seriesKey: seriesKey, lockBox: lockBox
                    )
                } catch {
                    logQuietFailure(error, "TitleFavoriteSlot.toggleSeries")
                }
            }
        }
    }
}
