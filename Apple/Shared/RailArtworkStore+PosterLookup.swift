import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync

extension EnrichmentIdentity {
    /// Die Identität einer Katalog-Zeile — Kennung aus `providerTMDBID`, Medienart aus `kind`.
    /// `nil` für Live-Kanäle und Zeilen ohne brauchbaren Namen. **Der eine Einstieg** für jeden
    /// kanalbasierten Leser und Schreiber; Schlüssel werden nicht mehr aus Einzelteilen gebaut.
    init?<Channel: CatalogDisplayable>(channel: Channel) {
        guard let mediaType = TitleMediaType(channelKind: channel.kind) else { return nil }
        self.init(title: channel.name, mediaType: mediaType, providerTMDBID: channel.providerTMDBID)
    }
}

/// **Genau ein Katalogeintrag** (B-975): Quelle, Art und Kennung beim Anbieter. Der Name allein genügt nicht — zwei
/// gleichnamige Einträge können verschiedene Werke sein. Er gehört trotzdem dazu: Der gezeigte Titel hängt an ihm.
struct CatalogEntryKey: Hashable {
    let sourceID: UUID?
    let kind: ChannelKind
    let entryID: String
    let catalogTitle: String

    init(sourceID: UUID?, kind: ChannelKind, entryID: String, catalogTitle: String) {
        self.sourceID = sourceID
        self.kind = kind
        self.entryID = entryID
        self.catalogTitle = catalogTitle
    }

    init<Channel: CatalogDisplayable>(channel: Channel) {
        self.init(sourceID: channel.sourceID, kind: channel.kind, entryID: channel.streamID, catalogTitle: channel.name)
    }

    /// Eintrag des M3U-Serienverzeichnisses.
    init(series: CachedSeriesSnapshot) {
        self.init(sourceID: series.sourceID, kind: .series, entryID: series.id, catalogTitle: series.displayTitle)
    }

    /// Der aktuelle Katalogstand der Quelle; jeder Import hebt ihn an.
    @MainActor var catalogGeneration: Int {
        sourceID.map { DetailCatalogGeneration.shared.current(for: $0) } ?? 0
    }
}

/// Der Titel einer besuchten Detailseite samt dem Katalogstand, aus dem er stammt.
struct VisitedDetailTitle: Equatable {
    let title: String
    /// Was die Seite von TMDB zeigt; `nil` ohne Treffer. Trägt eine Bühne ein anderes Werk, folgt sie damit ganz (B-972).
    let tmdb: MovieTMDBState?
    let catalogGeneration: Int

    /// Der Stand der Seite, wenn er vertrauenswürdig ein anderes Werk zeigt als `workID`; sonst `nil`. Ohne Werk stammt
    /// alles vom Anbieter desselben Eintrags, außer `hasForeignPoster` sagt anderes.
    func otherWork(than workID: Int?, hasForeignPoster: Bool = false) -> MovieTMDBState? {
        guard workID != nil || hasForeignPoster,
              let tmdb, tmdb.match.quality == .trusted, tmdb.match.details.tmdbID != workID else { return nil }
        return tmdb
    }
}

/// **Der Poster-Nachschlag als Wert** (B-775) — bewusst neben `RailArtworkStore`, damit die
/// Hauptdatei unter ihrer Längengrenze bleibt.
///
/// Der Rail-Aufbau fragt seine Plakate seit B-775 mehrere gleichzeitig an statt eines nach dem
/// anderen. Dafür braucht er zwei Dinge, die es vorher nicht gab: einen Auftrag, der **ohne
/// SwiftData-Zeile** auskommt (`@Model`-Objekte gehören ihrem Kontext und dürfen nicht in eine
/// nebenläufige Aufgabe wandern), und eine Stelle, die entscheidet, was als **neuer** Treffer
/// zählt — die lag bis hierher zweimal im Bildschirm-Code. Der Auftrag ist seit PR #551 eine
/// `EnrichmentIdentity`: Aus ihr entstehen Disk- und Anzeige-Schlüssel, nirgends sonst.
extension RailArtworkStore {
    /// Die Identität, unter der eine Karte ihr TMDB-Plakat bekommt — `nil`, wenn sie gar keines
    /// bekommen kann (Live, kein brauchbarer Name).
    func posterIdentity<Channel: CatalogDisplayable>(for channel: Channel) -> EnrichmentIdentity? {
        // B-902 (F4): Jede Film- und Serienkachel bekommt ihren TMDB-Treffer, auch mit Anbieter-Cover.
        EnrichmentIdentity(channel: channel)
    }

    /// Serien-Fassung (B-481/B-213) — immer `.tv` über den Serientitel.
    func posterIdentity(seriesTitle: String, providerPosterURL: String? = nil) -> EnrichmentIdentity? {
        EnrichmentIdentity(title: seriesTitle, mediaType: .tv)
    }

    /// Die Identität für Szenenbilder — OHNE `logoURL`-Guard: Ein Sender-Logo ersetzt kein
    /// Szenenbild (B-474). Opt-in-gebunden wie Poster.
    func backdropIdentity<Channel: CatalogDisplayable>(for channel: Channel) -> EnrichmentIdentity? {
        guard policy().allowsArtwork else { return nil }
        return EnrichmentIdentity(channel: channel)
    }

    /// Serien-Fassung von `backdropIdentity(for:)` — Weiterschauen-Episoden haben keinen Kanal,
    /// ihr Szenenbild ist das der Serie.
    func backdropIdentity(seriesTitle: String) -> EnrichmentIdentity? {
        guard policy().allowsArtwork else { return nil }
        return EnrichmentIdentity(title: seriesTitle, mediaType: .tv)
    }

    /// Anzeige-Schlüssel für `channel` — identisch zu dem, unter dem `posterURL(for:)`/
    /// `loadIfNeeded(for:)` ablegen (B-481, gezielter Poster-Refresh). `nil`, wenn der Kanal
    /// keinen TMDB-Poster bekommen kann — solche Karten brauchen keinen Refresh-Index-Eintrag.
    func displayKey<Channel: CatalogDisplayable>(for channel: Channel) -> EnrichmentDisplayKey? {
        posterIdentity(for: channel)?.displayKey
    }

    /// Serien-Fassung des Anzeige-Schlüssels (B-481/B-213).
    func displayKey(seriesTitle: String, providerPosterURL: String? = nil) -> EnrichmentDisplayKey? {
        posterIdentity(seriesTitle: seriesTitle, providerPosterURL: providerPosterURL)?.displayKey
    }

    /// Anzeige-Schlüssel für Backdrops — derselbe wie der des Posters derselben Karte, nur ohne
    /// die Anbieter-Cover-Bedingung (siehe `backdropIdentity(for:)`).
    func backdropDisplayKey<Channel: CatalogDisplayable>(for channel: Channel) -> EnrichmentDisplayKey? {
        backdropIdentity(for: channel)?.displayKey
    }

    /// Die gespeicherte Anreicherung einer Karte für Bühne, Katalog-Kopf und Fokus-Zeile —
    /// **cache-only**, über die eine Leseregel des Laders. Die Policy greift an der
    /// Zusammenbaustelle des Aufrufers.
    func cachedDetails(for identity: EnrichmentIdentity) async -> TMDBTitleDetails? {
        await loader.cachedDetails(identity)
    }

    /// Die gespeicherte Zeile **samt Güte** der Zuordnung zu `channel` — cache-only, wie `cachedDetails`.
    /// Bühne und Katalog-Kopf wählen daran zwischen TMDB und Anbieter (B-902 PR 4b, Plan 5.2).
    /// `catalogYear`: das Jahr aus den Anbieterangaben, falls bekannt (sonst das Jahr im Titel).
    func cachedMatch(for identity: EnrichmentIdentity, catalogYear: Int? = nil) async -> TMDBMatch? {
        await loader.cachedMatch(identity, catalogYear: catalogYear)
    }

    /// Die Zeile der Detailseite zu diesen Anbieterangaben — cache-only (B-972).
    func cachedDetailMatch(for identity: EnrichmentIdentity, detailTitle: String?, year: Int?) async -> TMDBMatch? {
        await loader.cachedDetailMatch(identity, detailTitle: detailTitle, year: year)
    }

    /// Die gespeicherten reichen Angaben (Laufzeit, Altersfreigabe) zu einem Treffer — cache-only (B-974).
    func cachedRichDetail(for match: TMDBMatch, sourceID: UUID?) async -> TMDBRichDetail? {
        await loader.cachedRichDetail(match, sourceID: sourceID)
    }

    // MARK: - Titel der besuchten Detailseite (B-975)

    /// Hält den Titel fest, den eine Detailseite nach ihrer fertigen Auflösung zeigt. Die Bühnen übernehmen ihn:
    /// Ihr eigener Stand ist älter als der Besuch und kann die Zuordnung noch nicht kennen.
    ///
    /// - Parameter generation: der Katalogstand **beim Start** des Ladelaufs. Hat ein Import ihn inzwischen gehoben,
    ///   kann die Zuordnung korrigiert sein; der überholte Titel wird weder geschrieben noch gelesen.
    func noteDetailTitle(_ title: String, showing tmdb: MovieTMDBState?, for entry: CatalogEntryKey, generation: Int) {
        let visited = VisitedDetailTitle(title: title, tmdb: tmdb, catalogGeneration: generation)
        guard entry.catalogGeneration == generation, detailTitles[entry] != visited else { return }
        detailTitles[entry] = visited
    }

    func visitedDetail(for entry: CatalogEntryKey) -> VisitedDetailTitle? {
        detailTitles[entry].flatMap { $0.catalogGeneration == entry.catalogGeneration ? $0 : nil }
    }

    /// Der Titel der in dieser Sitzung besuchten Detailseite, sonst `nil`.
    func detailTitle<Channel: CatalogDisplayable>(for channel: Channel) -> String? {
        visitedDetail(for: CatalogEntryKey(channel: channel))?.title
    }

    func visitedDetail(for target: CatalogHeroTarget) -> VisitedDetailTitle? {
        switch target {
        case let .movie(versions), let .xtreamSeries(versions): visitedDetail(for: CatalogEntryKey(channel: versions.first))
        case let .m3uSeries(versions): visitedDetail(for: CatalogEntryKey(series: versions.first))
        }
    }

    /// Welche dieser Identitäten haben im lokalen Bestand ein Szenenbild? (Bühnen-Fenster)
    func identitiesWithBackdrop(_ identities: [EnrichmentIdentity]) async -> Set<EnrichmentIdentity> {
        await loader.identitiesWithBackdrop(identities)
    }

    /// **Der Detail-Rückweg** (B-756): Ein Detail-Besuch hat die Anreicherung gefüllt, die Kachel
    /// im Raster soll das sofort sehen.
    /// (Die Kachel merkt das nicht von selbst: Ihre `.task(id:)`-Identität ändert sich durch einen
    /// Detail-Besuch nicht.)
    ///
    /// **Ausschließlich aus dem Bestand — nie ins Netz** (B-902 PR 5c): Die Detailseite hat ihr
    /// Anfragebudget (kalt 1/2/3, warm 0); ein Kartenabruf der Kachel-Identität obendrauf (Listen-Kennung A
    /// weicht von der Panel-Kennung B ab, oder ein warmer Besuch mit fehlendem Kartenwert) sprengte es. Die Kachel
    /// löst ihre eigene Identität beim nächsten Sichtbarwerden über ihren normalen Ladeweg auf.
    ///
    /// **Die Identität der Kachel zuerst** (Name plus Listen-Kennung, sonst der rohe Katalogname), dann der Name
    /// und Name plus Detail-Kennung — alle über `hydrateFromCache`. Die Detailzeile eines anderen Titels wird der
    /// Listen-Kennung nicht untergeschoben: Jede Adresse liest nur ihre eigene Zeile.
    func reloadFromEnrichment(
        title: String, mediaType: TitleMediaType, listTMDBID: Int?, detailTMDBID: Int?
    ) async {
        let byName = EnrichmentIdentity(title: title, mediaType: mediaType)
        let byListID = EnrichmentIdentity(title: title, mediaType: mediaType, providerTMDBID: listTMDBID)
        guard let card = byListID ?? byName else { return }
        await hydrateFromCache(card)
        let byDetailID = EnrichmentIdentity(
            title: title, mediaType: mediaType, providerTMDBID: detailTMDBID
        )
        var seen: Set<EnrichmentIdentity> = [card]
        for other in [byName, byDetailID].compactMap({ $0 }) where seen.insert(other).inserted {
            await hydrateFromCache(other)
        }
    }

    /// Lädt einen Nachschlag und meldet seinen Anzeige-Schlüssel — **nur wenn dadurch ein NEUER
    /// Treffer entstand.** Seit B-902 PR 4a zählt dazu auch ein reiner Wertungstreffer:
    /// Plakat und Wertung kommen aus demselben Abruf, und eine Karte ohne TMDB-Plakat muss ihre Zahl
    /// trotzdem nachziehen.
    ///
    /// Die Vorher-/Nachher-Prüfung lag bis B-775 doppelt im Bildschirm-Code (Kanal- und
    /// Serien-Fassung). Sie gehört hierher: Sie beschreibt, was dieser Speicher als „neu" zählt.
    /// Ein Cache-Treffer steckte schon im ersten Schnappschuss, ein Fehltreffer ändert nichts —
    /// beide melden `nil`.
    func resolvedPosterKey(_ identity: EnrichmentIdentity) async -> EnrichmentDisplayKey? {
        let key = identity.displayKey
        let vorher = hasCardValue(key)
        await loadIfNeeded(identity, providerPosterURL: nil)
        guard !vorher, hasCardValue(key) else { return nil }
        return key
    }

    /// **Die Versuchskette EINER Karte** — der erste Nachschlag mit einem neuen Treffer gewinnt;
    /// danach wird nicht weitergesucht.
    ///
    /// Weiterschauen-Episoden haben zwei Wege zu ihrem Bild: den Serientitel und, falls der nichts
    /// bringt, den gecachten Kanal. Beide gleichzeitig loszuschicken wäre die einfachere
    /// Umsetzung — und für jede Episode mit brauchbarem Serientitel eine zweite TMDB-Suche, die
    /// niemand braucht. Der zentrale Schlüssel ist geteilt; solche Anfragen gehen auf das Konto
    /// aller Nutzer.
    func resolvedPosterKey(anyOf identities: [EnrichmentIdentity]) async -> EnrichmentDisplayKey? {
        for identity in identities {
            if Task.isCancelled { return nil }
            if let key = await resolvedPosterKey(identity) { return key }
        }
        return nil
    }

    /// **Der Kartenwert einer Identität unter einem Netzvorrat** (B-902 PR 4b, Plan 10.3): erst aus
    /// dem Bestand (kein Netz, kein Vorrat), dann — nur wenn dort nichts liegt und der Vorrat reicht — über den
    /// Ladeweg der Karten. Für Flächen mit festem Anfragedeckel (Katalog-Kopf).
    func loadCardValue(_ identity: EnrichmentIdentity?, within budget: HeroLookupBudget) async {
        guard let identity else { return }
        await hydrateFromCache(identity)
        guard !hasCardValue(identity.displayKey), !Task.isCancelled, budget.take() else { return }
        await loadIfNeeded(identity, providerPosterURL: nil)
    }
}
