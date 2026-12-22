import Synchronization
import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

// B-908 P6-8a-2 (Plan §30.r.5.1 „Raster“, Verdrahtung): Die Raster der Filme/Xtream-Serien und der M3U-Serien hängen an den Werten aus
// `GridTitleFavorites.swift`. Ein Lauf startet **nur bei offenem Schreib-Tor** (`basis.star.titleWide`), liest einmal über die
// Gruppenlesung und übernimmt ausschließlich über `settle`; angezeigt wird nur über `Held.value(under:lockEpoch:)`. Ein ersetzter oder
// abgebrochener Lauf setzt nichts. Ohne Betriebsart (Lese-Tor zu, Schalter aus, Live) ist der Modifier ohne Wirkung, die Karten zeigen
// wörtlich den heutigen Weg.

/// Was ein Raster dem Lauf liefert: Quelle, Art, Signatur der geladenen Karten, die Karten selbst und die Favoriten der Abfrage der Fläche.
struct GridTitleFavoritesInput {
    let sourceID: UUID
    let kind: ChannelKind
    /// Verzeichnisform (M3U-Serien): Die Abfrage der Fläche nimmt nur Zeilen mit Serienschlüssel; die Stream-Form (Filme, Xtream-Serien) nimmt
    /// alle Zeilen der Quelle und Art (auch Serien über die Stream-ID). **Dieselbe Auswahl** gilt für die frische Lesung des Laufs.
    let directoryForm: Bool
    let loaded: GridLoadedSignature
    /// Die geladenen Karten, erst beim Start eines Laufs gebaut (der Aufgabenschlüssel braucht sie nicht).
    let cards: () -> GridCards
    let favorites: [FavoriteChannel]
}

/// Der Besuch eines Rasters als `Sendable`-Wert: Der Annahmepunkt des Repositorys liest ihn unter dem Schreib-Tor, nach den Aktorsprüngen.
final class GridVisitToken: Sendable {
    private let value = Mutex<Int?>(nil)
    var current: Int? { value.withLock { $0 } }
    func set(_ visit: Int?) { value.withLock { $0 = visit } }
}

/// Die gehaltenen Werte eines Rasters samt Wiederholungszustand und den beiden Zählern, die einen Lauf ersetzen (Ausblendungs-Tick,
/// Ladezähler der einen Wiederholung). Die Werte setzt allein `apply`, und das nur für ein Ergebnis, das `settle` übernommen hat.
@MainActor @Observable
final class GridTitleFavoritesModel {
    private(set) var titles: TitleFavoriteHeld<GridTitlesKey, Set<GridFormIdentity>>?
    private(set) var cards: TitleFavoriteHeld<GridCardsKey, GridCardIdentities>?
    @ObservationIgnored private(set) var retry = TitleFavoriteRetry<GridSubject>()
    private(set) var hiddenTick = 0
    private(set) var reload = 0
    /// Die Runden der Menü-Tipps dieses Rasters (eine je Tipp, ein späterer macht jeden früheren wirkungslos).
    @ObservationIgnored let rounds = TitleFavoriteRounds()
    /// **Der Besuch dieses Rasters** (`nil`, solange es nicht sichtbar ist). Jede Menüentscheidung trägt ihn; eine Aktion gilt nur im
    /// Besuch, in dem ihr Menü gebaut wurde. Das Verlassen widerruft ihn, entwertet offene Runden und bricht laufende Menü-Aufträge ab.
    private(set) var visit: Int?
    /// Derselbe Besuch für den Annahmepunkt unter dem Schreib-Tor (hinter Aktorgrenzen lesbar).
    @ObservationIgnored let visitToken = GridVisitToken()
    @ObservationIgnored private var visitCount = 0
    @ObservationIgnored private var running: [UUID: Task<Void, Never>] = [:]

    func beginVisit() {
        visitCount += 1
        visit = visitCount
        visitToken.set(visit)
    }

    func endVisit() {
        visit = nil
        visitToken.set(nil)
        rounds.retire()
        running.values.forEach { $0.cancel() }
        running = [:]
    }

    /// Startet einen Menü-Auftrag, der mit dem Besuch endet (Abbruch beim Verlassen).
    func launch(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        running[id] = Task { [weak self] in
            await work()
            self?.running[id] = nil
        }
    }

    var state: GridTitleFavoritesState { GridTitleFavoritesState(titles: titles, cards: cards, retry: retry) }

    func noteHiddenChange() { hiddenTick += 1 }

    /// Ein Menü-Tipp hat nichts oder nicht alles geschrieben: Die Seite liest ausdrücklich neu (Ladezähler im Schlüssel).
    func noteMenuNotApplied() { reload += 1 }

    /// Mit der Betriebsart endet der Wiederholungszustand sofort; die Rückkehr gilt als neuer Auftrag (Muster `FavoritesTitleList`).
    func leaveMode() {
        retry = TitleFavoriteRetry()
        rounds.retire()
    }

    /// **Die eine Schreibstelle.** Ein verworfener Lauf (ersetzt, abgebrochen, gesperrt) setzt weder Werte noch Wiederholungszustand.
    /// Die anderen drei Ergebnisse gehören dem aktuellen Lauf: Er hat nach dem letzten `await` ohne weitere Unterbrechung `settle`
    /// durchlaufen, und `apply` folgt auf demselben Aktor.
    func apply(_ finished: GridTitleFavorites.Finished) {
        if case .discarded = finished.outcome { return }
        retry = finished.retry
        switch finished.outcome {
        case .adopted(let newTitles, let newCards):
            titles = newTitles
            cards = newCards
        case .basis:
            titles = nil
            cards = nil
        case .retry:
            reload += 1
        case .discarded:
            break
        }
    }

    /// Das Schreib-Tor von jetzt (Grundsatz 5); in Debug-Builds über die Prüfnaht ersetzbar. Der Wecker liest die beobachtbare Generation des
    /// Öffners (nicht den rohen Debug-Schlüssel, den der Wächter `TitleGroupingWriteGateTests` in Produktionsdateien verbietet).
    static func writeGate(sourceID: UUID) -> TitleGroupingReleaseGate.Snapshot {
        #if DEBUG
        _ = TitleGroupingReleaseGate.debugWriteWake.generation
        if let gate = GridTitleFavoritesProbe.hooks[sourceID]?.writeGate { return gate() }
        #endif
        return TitleGroupingReleaseGate.snapshot
    }

    /// Der Lauf von jetzt aus der Abfrage der Fläche (Auslöser und Anzeige); `nil` ohne Betriebsart **und bei geschlossenem Schreib-Tor**: Der
    /// Aufgabenschlüssel ist nur aktiv, wenn ein Lauf etwas liest (VR1); sonst gibt es weder Lauf noch Fetch noch Tick-Lauscher. Die Favoriten stehen nach ID
    /// geordnet in der Signatur, damit Abfrage und frische Lesung dasselbe ergeben.
    func run(_ input: GridTitleFavoritesInput, favorites: [FavoriteChannel], parental: ParentalControlModel) -> GridTitleFavoritesRun? {
        guard let basis = TitleFavoriteBasis.current(
            sourceID: input.sourceID, kind: input.kind, parentalControl: parental, gate: { Self.writeGate(sourceID: input.sourceID) }
        ), basis.trigger != nil, basis.star.titleWide else { return nil }
        let signature = GridTitleFavorites.signature(of: favorites.sorted { $0.id.uuidString < $1.id.uuidString })
        return GridTitleFavoritesRun(
            basis: basis, extra: GridRunExtra(favorites: signature, hiddenTick: hiddenTick, loaded: input.loaded, reload: reload),
            lockEpoch: parental.lockEpoch
        )
    }

    /// Der Auflöser für einen Rasteraufbau: Die Werte und der Lauf von jetzt werden **einmal** gelesen, je Karte bleibt nur der Vergleich.
    func resolver(now: GridTitleFavoritesRun?) -> GridBadgeResolver { GridBadgeResolver(state: state, now: now, visit: visit) }
}

/// Was eine Karte über Favoriten weiß, aus **einer** Entscheidung (`GridTitleFavorites.resolve`): der Stern (titelweit) und das Kartenmenü
/// (Text, Symbol **und** Aktion). Das Menü folgt derselben Quelle von jetzt wie der Stern; nur der Basisweg (keine Betriebsart, keine
/// Kennung, eigene Zeile außerhalb der Titel, F-7) bleibt je Fassung.
struct GridCardFavorite: Equatable {
    let star: Bool
    let menu: GridMenu
}

/// Entscheidet je Karte, ob das Abzeichen leuchtet und was das Menü tut: nur Wertvergleiche, keine Abfrage.
struct GridBadgeResolver {
    let state: GridTitleFavoritesState
    let now: GridTitleFavoritesRun?
    var visit: Int?

    @MainActor
    func isFavorite(_ card: GridCard, ownRow: Bool) -> Bool {
        GridTitleFavorites.badge(card: card, ownRow: ownRow, state: state, now: now)
    }

    @MainActor
    func favorite(_ card: GridCard, ownRow: Bool) -> GridCardFavorite {
        GridTitleFavorites.resolve(card: card, ownRow: ownRow, state: state, now: now, visit: visit)
    }
}

/// Der Lauf der Abzeichen: eine Aufgabe je Lauf von jetzt (`wake`), die nur bei offenem Schreib-Tor etwas liest.
private struct GridTitleFavoritesRunner: ViewModifier {
    let model: GridTitleFavoritesModel
    let wake: GridTitleFavoritesRun?
    let input: @MainActor () -> GridTitleFavoritesInput

    @Environment(\.modelContext) private var modelContext
    @Environment(ParentalControlModel.self) private var parental
    @Environment(\.modelSaveTicks) private var saveTicks

    func body(content: Content) -> some View {
        content
            .onAppear { model.beginVisit() }
            .onDisappear {
                model.endVisit()
                #if DEBUG
                GridTitleFavoritesProbe.hooks[input().sourceID]?.visitEnded?()
                #endif
            }
            // `restartingTask` statt `.task(id:)`: Ein verworfener Neustart ließe veraltete Sterne stehen (B-985). Ein überholter Lauf
            // verwirft seine Lesung in `TitleFavoriteSettle`.
            .restartingTask(id: wake) { await load() }
            .task(id: wake != nil) {
                guard wake != nil else { return }
                for await _ in saveTicks.stream(["HiddenGroup"]) { model.noteHiddenChange() }
            }
    }

    private func freshFavorites(_ input: GridTitleFavoritesInput) -> [FavoriteChannel]? {
        #if DEBUG
        GridTitleFavoritesProbe.hooks[input.sourceID]?.fetched?()
        #endif
        return GridTitleFavoritesModel.freshFavorites(input, in: modelContext)
    }

    private func freshRun() -> GridTitleFavoritesRun? {
        let input = input()
        return freshFavorites(input).flatMap { model.run(input, favorites: $0, parental: parental) }
    }

    @MainActor
    private func load() async {
        guard !Task.isCancelled else { return }
        guard wake != nil else {
            model.leaveMode()
            return
        }
        guard let run = freshRun(), run.basis.star.titleWide else { return }
        let wanted = input().cards()
        guard !wanted.streams.isEmpty || !wanted.directories.isEmpty else { return }
        let (container, sourceID, context) = (modelContext.container, run.basis.sourceID, modelContext)
        let hands = GridTitleFavorites.Hands(
            read: { request in
                #if DEBUG
                let hooks = GridTitleFavoritesProbe.hooks[sourceID]
                hooks?.started?(request)
                do {
                    if let hook = hooks?.groupRead, let reading = try await hook(request) { return .success(reading) }
                } catch { return .failure(error) }
                #endif
                return await GridTitleFavorites.liveRead(request, container: container)
            },
            now: {
                TitleFavoriteSettle.Now(
                    key: { freshRun()?.key }, lockEpoch: { parental.lockEpoch },
                    mark: { GridTitleFavoritesModel.freshMark(sourceID: sourceID, in: context) }
                )
            }
        )
        let finished = await GridTitleFavorites.run(run, cards: wanted, held: model.cards, retry: model.retry, hands: hands)
        model.apply(finished)
        #if DEBUG
        GridTitleFavoritesProbe.hooks[sourceID]?.ran?(finished)
        #endif
    }
}

extension GridTitleFavoritesModel {
    /// Die Favoriten der Quelle und Art **frisch** aus dem Speicher (nicht aus der Abfrage, die dem Speichern hinterherläuft); dieselbe
    /// Auswahl wie die Abfragen der Flächen. Ein Lesefehler ist `nil` und gleicht nie einem Wert.
    static func freshFavorites(_ input: GridTitleFavoritesInput, in context: ModelContext) -> [FavoriteChannel]? {
        let (sourceID, kindRaw) = (input.sourceID, input.kind.rawValue)
        let rows = try? context.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        ))
        return input.directoryForm ? rows?.filter { $0.seriesKey != nil } : rows
    }

    /// Die Ausblendungsmarke von jetzt; `nil` bei Abruffehler (nie „leere Menge“).
    static func freshMark(sourceID: UUID, in context: ModelContext) -> Set<HiddenGroupKey>? {
        #if DEBUG
        if let read = GridTitleFavoritesProbe.hooks[sourceID]?.markRead { return TitleListHiddenMark.fresh(sourceID: sourceID, in: context, read: read) }
        #endif
        return TitleListHiddenMark.fresh(sourceID: sourceID, in: context)
    }
}

extension View {
    /// Hängt den Lauf der Raster-Abzeichen an ein Raster: `wake` ist der Lauf von jetzt (Aufgabenschlüssel), `input` liest den Stand von jetzt.
    func gridTitleFavoritesRun(
        model: GridTitleFavoritesModel, wake: GridTitleFavoritesRun?, input: @escaping @MainActor () -> GridTitleFavoritesInput
    ) -> some View {
        modifier(GridTitleFavoritesRunner(model: model, wake: wake, input: input))
    }
}

#if DEBUG
/// Die Menüaktion einer Karte für die Prüfnaht samt der Auskunft, ob sie der Titelweg ist.
struct GridMenuTap {
    let isTitleWide: Bool
    let visit: Int?
    let action: @MainActor () -> Void
}

/// **Prüfnaht der Raster-Abzeichen** (nur Debug, Muster `FavoritesProbe`): je Quelle ein Beginn je Abruf, ein Ersatz der Gruppenlesung
/// (ein Wurf, ein Anhalten oder `nil` für die echte Lesung), die Quittung je Lauf, die Ersetzung von Schreib-Tor und Markenlesung und die
/// Abzeichen eines Rasteraufbaus. Ohne Eintrag ändert sie nichts; sie trägt weder Protokollzeilen noch Titel.
@MainActor enum GridTitleFavoritesProbe {
    struct Hooks {
        var started: ((TitleFavoriteGroupRequest) -> Void)?
        var groupRead: ((TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading?)?
        var ran: ((GridTitleFavorites.Finished) -> Void)?
        var writeGate: (() -> TitleGroupingReleaseGate.Snapshot)?
        var markRead: ((ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey>)?
        var shown: (([String: Bool]) -> Void)?
        /// Was das Kartenmenü je Karte als „eigene Zeile“ bekommt (`true`: „Aus Favoriten entfernen“).
        var menu: (([String: Bool]) -> Void)?
        /// Ein Fetch der Favoriten für einen Lauf (Zählnaht: bei geschlossenem Tor 0).
        var fetched: (() -> Void)?
        /// Die Menüaktion je Karte, genau die, die der Menüknopf des Aufbaus ausführt (der Test tippt über sie, nie an der Aktion vorbei).
        var taps: (([String: GridMenuTap]) -> Void)?
        /// Die im Rasteraufbau verwendete gemessene Breite (`gridWidth`); belegt, dass ein Aufbau die Größenänderung schon trägt.
        var built: ((CGFloat) -> Void)?
        /// Ersetzt die Deck-Lesung eines Menü-Tipps (ein Wurf, ein Anhalten oder `nil` für die echte Lesung).
        var deckRead: ((GridCard) async -> Result<TitleFavoriteDeck?, any Error>?)?
        /// Hält den Basisweg-Tipp vor dem Setzen an (Test: Verlassen vor dem Annahmepunkt).
        var baseRead: (() async -> Void)?
        /// Der Besuch des Rasters ist zu Ende (`onDisappear` lief).
        var visitEnded: (() -> Void)?
        /// Die Quittung je Menü-Tipp.
        var menuDone: ((GridTitleFavorites.MenuOutcome) -> Void)?
        /// Eine Ablehnung `.state`: an welcher Prüfung und in welchen Feldern die Entscheidung von jetzt abwich (nur Feldnamen).
        var menuStateRejected: ((GridTitleFavorites.MenuStateStage, [String]) -> Void)?
    }

    static var hooks: [UUID: Hooks] = [:]
}
#endif
