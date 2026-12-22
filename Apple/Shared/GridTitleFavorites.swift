import Foundation
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-8a-1 (Plan §30.r.5.1 „Raster“): Die Werte hinter den Stern-Abzeichen der Poster-Raster (Filme und Serien) auf dem Lesevertrag G1/G2.
// Rein und ohne Ansicht. Gelesen wird **einmal** über die Gruppenlesung (`titleFavoriteGroup`, Bedarf `.titles` mit den Karten des Rasters),
// übernommen wird **nur** über `TitleFavoriteSettle`; angezeigt wird nur über `TitleFavoriteHeld.value(under:lockEpoch:)`. Das Raster hat
// keine eigene Verwerfungsfunktion, keinen eigenen Fehlerpfad und kein eigenes Gültigkeitstupel. Ohne Betriebsart, ohne Kennung oder ohne
// geltende Lesung bleibt die Anzeige **wörtlich der heutige Weg** (die eigene Zeile entscheidet). Die Raster verdrahten das in 8a-2.

/// **Die Signatur der geladenen Karten eines Rasters** statt eines Seitenzählers (Nutzerentscheid 2026-12-12): Anhängen ändert Anzahl
/// und letzten Offset, Voranstellen den ersten, Sprung und Zurücksetzen die Lade-Epoche. Gleiche Anzahl, gleiche Ränder und anderer
/// Inhalt (Neuimport) gibt es nur mit neuer Epoche (`loadInitial` zählt sie) oder neuem Katalogzähler (Auslöser in der Basis).
struct GridLoadedSignature: Equatable {
    let epoch: Int
    let count: Int
    let firstOffset: Int?
    let lastOffset: Int?

    init(epoch: Int, count: Int, absoluteOffsets: [Int]) {
        self.epoch = epoch
        self.count = count
        firstOffset = absoluteOffsets.first
        lastOffset = absoluteOffsets.last
    }
}

/// Das Flächenspezifische eines Rasterlaufs (`TitleFavoriteRun.extra`): jede Größe, die den Lauf ersetzt, ohne in der Basis zu stehen.
struct GridRunExtra: Equatable {
    /// `ID|Anker|Kennung|Datum` je Favoritenzeile (F-9): Auch eine am Ort geänderte Kennung oder ein neues Datum ist ein anderer Auftrag.
    let favorites: [String]
    /// Zähler der Speicher-Ticks auf `HiddenGroup` (Ausblendung).
    let hiddenTick: Int
    let loaded: GridLoadedSignature
    /// Ladezähler: **nur** `.retry` erhöht ihn (Plan §30.r.5); er steht nie im fachlichen Schlüssel der Wiederholung.
    let reload: Int
}

typealias GridTitleFavoritesRun = TitleFavoriteRun<GridRunExtra>

/// Schlüssel der **Titelmarken**: Basis, Favoriten und Ausblendung, aber nicht die geladenen Karten (eine neue Seite macht die Marken der
/// schon gezeigten Karten nicht ungültig).
struct GridTitlesKey: Equatable {
    let basis: TitleFavoriteBasis
    let favorites: [String]
    let hiddenTick: Int
}

/// Schlüssel der **Kartenkennungen** (engerer Wiederverwendungsschlüssel, Plan §30.r.5 „Wecker“): Sie hängen nicht von den Favoriten ab.
struct GridCardsKey: Equatable {
    let basis: TitleFavoriteBasis
    let hiddenTick: Int
}

/// Der fachliche Auftrag der Wiederholung (`TitleFavoriteRetry`): alles außer dem Ladezähler und der Sperr-Epoche.
struct GridSubject: Equatable {
    let basis: TitleFavoriteBasis
    let favorites: [String]
    let hiddenTick: Int
    let loaded: GridLoadedSignature
}

extension TitleFavoriteRun where Extra == GridRunExtra {
    var titlesKey: GridTitlesKey { GridTitlesKey(basis: basis, favorites: extra.favorites, hiddenTick: extra.hiddenTick) }
    var cardsKey: GridCardsKey { GridCardsKey(basis: basis, hiddenTick: extra.hiddenTick) }
    var subject: GridSubject {
        GridSubject(basis: basis, favorites: extra.favorites, hiddenTick: extra.hiddenTick, loaded: extra.loaded)
    }
}

/// Die Kennungen der Karten, **inkrementell gesammelt**: Ein Lauf liest nur die Karten, für die der gehaltene Stand noch **keine bestätigte
/// Kennung** hat. Gemerkt wird ausschließlich ein Treffer; ein Leerfall (Karte ohne Kennung, auch eine vorübergehend ausgelassene
/// Kartenform) wird nie als „gelesen“ gemerkt, jede spätere gültige Lesung kann ihn nachtragen. Der Stand (Generation und Marke) gehört
/// zu den Kennungen; eine Lesung eines anderen Standes wird nie hinzugemischt.
struct GridCardIdentities: Equatable {
    var byStream: [String: TitleListIdentity]
    var byDirectory: [SeriesDirectoryRef: TitleListIdentity]
    let generation: UUID?
    let mark: Set<HiddenGroupKey>
}

/// Die Karten eines Rasters, für die ein Lauf Kennungen braucht.
struct GridCards: Equatable {
    var streams: [TitleListAnchors.Row]
    var directories: [SeriesDirectoryRef]
}

/// Eine Karte, deren Abzeichen entschieden wird.
enum GridCard: Equatable {
    case stream(String)
    case directory(SeriesDirectoryRef)
}

/// Die zwei gehaltenen Werte eines Rasters, je mit **eigenem** Schlüssel und Sperr-Epoche.
struct GridTitleFavoritesState {
    var titles: TitleFavoriteHeld<GridTitlesKey, Set<GridFormIdentity>>?
    var cards: TitleFavoriteHeld<GridCardsKey, GridCardIdentities>?
    var retry = TitleFavoriteRetry<GridSubject>()
}

@MainActor
enum GridTitleFavorites {
    // MARK: - Schlüssel

    /// `ID|Anker|Kennung|Datum` je Favoritenzeile, in der Reihenfolge der Zeilen.
    static func signature(of favorites: [FavoriteChannel]) -> [String] {
        favorites.map { favorite in
            let anchor = favorite.seriesKey.map { "d:\($0)|\(favorite.seriesGroupTitle ?? "-")" } ?? "s:\(favorite.channelStreamID)"
            return "\(favorite.id.uuidString)|\(anchor)|\(favorite.titleKey ?? "-")|\(favorite.addedAt.timeIntervalSinceReferenceDate)"
        }
    }

    // MARK: - Entscheidung (Stern, Menütext und Menüaktion aus EINER Quelle)

    /// **Die eine Entscheidung je Karte** (Plan §30.q.1 D, F-7). Beide Werte lesen über ihren Schlüssel **von jetzt** und die Sperr-Epoche
    /// (`Held.value`, Jugendschutz zuerst). Bei Titeln und Kennungen der Karte leuchtet sie, wenn (Kennung, Form) unter den Titeln steht
    /// **oder** die Karte eine eigene Zeile hat. Das Kartenmenü folgt **derselben** Entscheidung: titelweit („entfernen“, wenn der Titel
    /// leuchtet), außer die Karte hat eine eigene Zeile, aber (Kennung, Form) steht nicht unter den Titeln (F-7: über 500 Favoriten,
    /// fremde Kennung, unmittelbar nach dem eigenen Tipp): dann gilt für Anzeige **und** Menü der Basisweg. Sonst (keine Betriebsart,
    /// geschlossenes Schreib-Tor, keine Kennung, keine geltende Lesung): die eigene Zeile, wörtlich der heutige Weg. `now == nil` heißt:
    /// keine Betriebsart.
    static func resolve(
        card: GridCard, ownRow: Bool, state: GridTitleFavoritesState, now: GridTitleFavoritesRun?, visit: Int? = nil
    ) -> GridCardFavorite {
        let base = GridCardFavorite(star: ownRow, menu: .base(removes: ownRow, visit: visit))
        guard let now,
              let titles = state.titles?.value(under: now.titlesKey, lockEpoch: now.lockEpoch),
              let cards = state.cards?.value(under: now.cardsKey, lockEpoch: now.lockEpoch),
              let form = formIdentity(of: card, in: cards) else { return base }
        let lit = titles.contains(form)
        if ownRow && !lit { return base }
        let target = GridMenuTarget(
            card: card, identity: form.identity, removes: lit, titlesKey: now.titlesKey, cardsKey: now.cardsKey,
            generation: cards.generation, mark: cards.mark, visit: visit
        )
        return GridCardFavorite(star: lit, menu: .title(target))
    }

    /// **Leuchtet das Abzeichen?** Der Stern der einen Entscheidung (`resolve`).
    static func badge(
        card: GridCard, ownRow: Bool, state: GridTitleFavoritesState, now: GridTitleFavoritesRun?
    ) -> Bool {
        resolve(card: card, ownRow: ownRow, state: state, now: now).star
    }

    /// (Kennung, Form) einer Karte aus den gehaltenen Kennungen; `nil` ohne Kennung.
    private static func formIdentity(of card: GridCard, in cards: GridCardIdentities) -> GridFormIdentity? {
        switch card {
        case .stream(let id): cards.byStream[id].map { GridFormIdentity(identity: $0, form: .stream) }
        case .directory(let ref): cards.byDirectory[ref].map { GridFormIdentity(identity: $0, form: .directory) }
        }
    }

    // MARK: - Lesung

    /// **Die eine Gruppenlesung** eines Rasters auf einem Hintergrund-Repository, als `Result`: Der Fehler geht ungeprüft an
    /// `TitleFavoriteSettle.settle` (in `run`), nie über `try?` in einen leeren Stand.
    static func liveRead(
        _ request: TitleFavoriteGroupRequest, container: ModelContainer
    ) async -> Result<TitleFavoriteGroupReading, any Error> {
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: container)
        do { return .success(try await cache.titleFavoriteGroup(request)) } catch { return .failure(error) }
    }

    // MARK: - Lauf

    /// Die Hände des Laufs: die Lesung (die Fläche ruft `titleFavoriteGroup` auf einem Hintergrund-Repository) und die Größen von jetzt.
    struct Hands {
        var read: (TitleFavoriteGroupRequest) async -> Result<TitleFavoriteGroupReading, any Error>
        var now: @MainActor () -> TitleFavoriteSettle.Now<GridTitleFavoritesRun.Key?>
    }

    /// Was die Übernahme einer Lesung ergibt. Es gibt keinen Zweig, der außerhalb von `TitleFavoriteSettle` verwirft.
    enum Outcome {
        /// Übernehmen: beide gehaltenen Werte, je unter dem Schlüssel und der Epoche des Laufs.
        case adopted(titles: TitleFavoriteHeld<GridTitlesKey, Set<GridFormIdentity>>, cards: TitleFavoriteHeld<GridCardsKey, GridCardIdentities>)
        /// Der **aktuelle** Lauf ergibt die Basis (ungebündelt, also ohne Kennungen; Lesefehler; unlesbare Marke): nichts gehalten, die eigene Zeile entscheidet.
        case basis
        /// Der aktuelle Lauf, Marke weicht ab, Wiederholung erlaubt: Ladezähler +1 (nur hier).
        case retry
        /// Ersetzt, abgebrochen oder gesperrt: nichts setzen, kein Nachfolger aus dem Lauf.
        case discarded(TitleFavoriteSettle.Discard)
    }

    /// Das Ergebnis eines Laufs und der Wiederholungszustand danach (die Fläche schreibt ihn nur bei einem nicht verworfenen Lauf zurück).
    struct Finished {
        var outcome: Outcome
        var retry: TitleFavoriteRetry<GridSubject>
    }

    /// Was die Lesung für das Raster mitbringt (`map` von `settle`).
    private struct Read {
        let titles: Set<GridFormIdentity>
        let cards: TitleListAnchors.CardIdentities?
        let generation: UUID?
        let mark: Set<HiddenGroupKey>
    }

    /// **Ein Lauf:** nur bei offenem Schreib-Tor (sonst kein Abruf, Basis). Liest die Karten, die der gehaltene Stand noch nicht kennt
    /// (alle, wenn er nicht mehr gilt), **einmal** über die Gruppenlesung und übernimmt die Antwort ausschließlich über `settle`. Passt eine
    /// Lesung nicht zum gehaltenen Stand der Kennungen (Generation oder Marke), liest der Lauf einmal **alle** Karten neu.
    static func run(
        _ run: GridTitleFavoritesRun, cards: GridCards, held: TitleFavoriteHeld<GridCardsKey, GridCardIdentities>?,
        retry: TitleFavoriteRetry<GridSubject>, hands: Hands
    ) async -> Finished {
        var retry = retry
        guard run.basis.star.titleWide else { return Finished(outcome: .basis, retry: retry) }
        var kept = held?.value(under: run.cardsKey, lockEpoch: run.lockEpoch)
        for _ in 0..<2 {
            let need = missing(cards: cards, kept: kept)
            let request = TitleFavoriteGroupRequest(
                sourceID: run.basis.sourceID, kind: run.basis.kind, locks: run.lockEpoch.snapshot, star: run.basis.star,
                demand: .titles, cards: TitleListAnchors.CardRequest(streams: need.streams, directories: need.directories)
            )
            let result = await hands.read(request)
            let outcome = TitleFavoriteSettle.settle(
                result, runKey: run.key, runEpoch: run.lockEpoch, fach: run.subject, now: hands.now(), retry: &retry,
                map: { Read(titles: $0.titles, cards: $0.cardIdentities, generation: $0.stand?.generation, mark: $0.stand?.hiddenMark ?? []) }
            )
            switch outcome {
            case .discard(let reason): return Finished(outcome: .discarded(reason), retry: retry)
            case .retry: return Finished(outcome: .retry, retry: retry)
            case .needsBase: return Finished(outcome: .basis, retry: retry)
            case .adopt(let read):
                guard let identities = read.cards else { return Finished(outcome: .basis, retry: retry) }
                guard let merged = merged(kept: kept, read: read, identities: identities) else {
                    kept = nil
                    continue
                }
                let adopted = Outcome.adopted(
                    titles: TitleFavoriteHeld(key: run.titlesKey, builtFor: run.lockEpoch, value: read.titles),
                    cards: TitleFavoriteHeld(key: run.cardsKey, builtFor: run.lockEpoch, value: merged)
                )
                return Finished(outcome: adopted, retry: retry)
            }
        }
        return Finished(outcome: .basis, retry: retry)
    }

    /// Nur die Karten ohne bestätigte gehaltene Kennung; ohne gültigen Stand alle.
    static func missing(cards: GridCards, kept: GridCardIdentities?) -> GridCards {
        guard let kept else { return cards }
        return GridCards(
            streams: cards.streams.filter { kept.byStream[$0.streamID] == nil },
            directories: cards.directories.filter { kept.byDirectory[$0] == nil }
        )
    }

    /// Fügt die Kennungen der Lesung zum gehaltenen Stand. `nil`: Die Lesung gehört zu einem anderen Stand (Generation oder Marke), alles
    /// neu lesen. Die Titel kommen immer aus der neuen Lesung.
    private static func merged(
        kept: GridCardIdentities?, read: Read, identities: TitleListAnchors.CardIdentities
    ) -> GridCardIdentities? {
        var next = GridCardIdentities(
            byStream: [:], byDirectory: [:], generation: read.generation, mark: read.mark
        )
        if let kept {
            guard kept.generation == read.generation, kept.mark == read.mark else { return nil }
            next = kept
        }
        next.byStream.merge(identities.byStream) { _, new in new }
        next.byDirectory.merge(identities.byDirectory) { _, new in new }
        return next
    }
}
