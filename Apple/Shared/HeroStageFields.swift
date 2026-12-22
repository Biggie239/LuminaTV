import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData

/// **Was der Anbieter einer Bühnen-Folie beisteuert** (B-902 PR 4b): Beschreibung, Jahr,
/// Genre und Querbild — teils schon beim Aufbau bekannt (Playlist-Text, gespeichertes Querbild), teils
/// erst nach dem Anbieterabruf (B-840). Die Werte liegen an der Folie, damit jede spätere Auswertung
/// dieselben Zutaten sieht, egal in welcher Reihenfolge TMDB-Treffer und Anbieterabruf eintreffen.
struct HeroProviderValues: Equatable {
    var plot: String?
    var yearText: String?
    var genreText: String?
    /// Das lebende Anbieter-Querbild (tote Adressen schon entfernt, B-753).
    var backdropURL: String?
    /// Kennung und Jahr aus den Anbieterangaben (B-975): Die Detailseite ordnet den Titel damit zu; ohne sie
    /// hielte die Bühne dieselbe Zeile für unsicher und zeigte einen anderen Titel.
    var tmdbID: Int?
    var year: Int?
    /// Der Name in den Anbieterangaben; unter ihm legt die Detailseite ihre Zeile ab.
    var detailTitle: String?
    /// Laufzeit des Anbieters in Sekunden (B-974).
    var runtimeSeconds: Int?
}

extension HeroProviderValues {
    /// Übernimmt die Anbieterangaben eines Films — die eine Abbildung für den Abruf und den gespeicherten Stand. Das
    /// Querbild setzt der Aufrufer (tote Adressen).
    mutating func adopt(_ metadata: ItemMetadata) {
        // Ohne Tausendertrennung.
        if let year = metadata.year, year > 0 { yearText = String(year) }
        adoptIdentity(of: metadata)
        runtimeSeconds = metadata.durationSeconds
        if let genre = metadata.displayGenre(enrichedGenre: nil), !genre.isEmpty { genreText = genre }
        if let plot = metadata.plot, !plot.isEmpty { self.plot = plot }
    }

    /// Nur, womit die Detailseite den Titel zuordnet.
    mutating func adoptIdentity(of metadata: ItemMetadata) {
        tmdbID = metadata.tmdbID
        year = metadata.year
        detailTitle = metadata.title
    }

    /// **Kennung und Jahr, wie sie die Detailseite dieses Eintrags zuletzt vom Anbieter bekam** — rein lokal, unabhängig vom
    /// Alter: beim Film aus den Anbieterangaben, bei der Xtream-Serie aus der gespeicherten Folgenliste. M3U-Einträge haben
    /// keine; ihre Detailseite ordnet wie die Bühnen allein über den Namen zu.
    static func storedIdentity(
        kind: ChannelKind, sourceID: UUID?, streamID: String, container: ModelContainer
    ) async -> HeroProviderValues {
        var values = HeroProviderValues()
        guard let sourceID else { return values }
        if kind == .series {
            let series = await SeriesEpisodeListCache.make(modelContainer: container)
                .storedSeries(sourceID: sourceID, seriesID: streamID)
            values.detailTitle = series?.name
            values.tmdbID = series?.providerTMDBID
            values.year = series?.releaseYear
        } else if let entry = try? await ProviderDetailCache.make(modelContainer: container)
            .entry(sourceID: sourceID, streamID: streamID) {
            values.adoptIdentity(of: entry.metadata)
        }
        return values
    }

    /// **Die gespeicherten Anbieterangaben beim Aufbau** (B-972): Sonst kennte die Bühne nach einem Neustart Kennung und
    /// Jahr erst nach dem Anbieterabruf, hielte die Zuordnung der Detailseite bis dahin für unsicher und stünde mit dem
    /// Katalognamen da. Eine abgelaufene Zeile ordnet nur zu; ihre Angaben holt der Abruf neu.
    mutating func adopt(stored entry: ProviderDetailEntry) {
        if entry.isFresh { adopt(entry.metadata) } else { adoptIdentity(of: entry.metadata) }
    }

    /// **Die Anbieterwerte einer Folie beim Aufbau** (B-898 R3b): Die Beschreibung aus der Playlist
    /// trägt die Folie nur, wenn der Aufbauplan es sagt (`HomeStageBuildPlan.carriesProviderPlot`) — nur auf dem
    /// Apple TV, dort in beiden Darstellungen. Der Aufbau und der Test gehen durch dieselbe Stelle.
    init(channel: CachedChannel, plan: HomeStageBuildPlan, backdropURL: String?) {
        self.init(
            plot: plan.carriesProviderPlot ? DisplayArtworkPriority.usable(channel.plot) : nil,
            backdropURL: backdropURL
        )
    }
}

/// **Was eine Bühnen-Folie an Bild und Meta-Feldern zeigt** (B-902 PR 4b, Plan 5.1 und 5.2) — als
/// eigener Wert, damit die Verdrahtung an der sichtbaren Ausgabe prüfbar ist und nicht in der
/// dateiprivaten Zusammenbaustelle der Startseite steckt.
///
/// **Eine Auswahl für jeden Zeitpunkt**: Erstaufbau, eintreffender TMDB-Treffer und
/// eintreffende Anbieterangaben gehen alle durch `resolve` — sonst hinge das Ergebnis davon ab, was
/// zuerst ankommt.
///
/// **TMDB ist ab Werk an, ohne Schalter.** Die Felder kommen aus der gespeicherten TMDB-Zeile (rein
/// lesend, nie über das Netz — der Abruf gehört der Karte) und folgen der Güte der Zuordnung
/// (`TMDBMatchQuality`): vertrauenswürdig gewinnt TMDB, bei schwacher Zuordnung gewinnt der Anbieter
/// und TMDB füllt nur Lücken. Die Beschreibung folgt bei vertrauenswürdiger Zuordnung `PlotSelection`
/// (TMDB in Inhaltssprache → Anbieter → TMDB englisch, Plan 5.1).
struct HeroStageFields: Equatable {
    /// Derselbe Titel wie auf der Detailseite (B-975, `MetadataPriority.title`), schon bereinigt.
    var title: String
    var backdropURL: String?
    var ratingText: String?
    var genreText: String?
    var overviewText: String?
    var yearText: String?
    /// `true`, wenn die TMDB-Felder aus einer **schwachen** Zuordnung stammen (Plan 5.2).
    var isWeakMatch = false
    /// Laufzeit, Altersfreigabe, Herkunft der Wertung und Fremdwertungen (B-974) — nach denselben Regeln wie die
    /// Detailseite und nur aus dem Speicher.
    var runtimeMinutes: Int?
    var ageRatingText: String?
    var ratingOrigin: TMDBCardRules.RatingOrigin?
    var externalRatings: ExternalRatings?
    /// Die MDBList-Schlüsselgeneration, unter der `externalRatings` gelesen wurde. Die Bühne zeigt die
    /// Kapseln nur, solange sie die aktuelle ist — gleich, auf welchem Weg die Folie veröffentlicht wird.
    var externalRatingsGeneration: Int?
    /// Das TMDB-Werk, aus dem die Felder stammen (B-972); `nil`, wenn alles vom Anbieter kommt.
    var workID: Int?
    /// Das Plakat dieses Werks.
    var workPosterURL: String?

    /// - Parameters:
    ///   - ratings: der Wertungsdienst für die **gespeicherten** Fremdwertungen; hier entsteht nie ein Abruf. `nil`, wo
    ///     die Bühne keine Kapseln zeigt (Apple TV).
    ///   - ratingsGeneration: die Schlüsselgeneration **vor** dem Lesen; ein Wechsel währenddessen macht das Ergebnis
    ///     ungültig.
    @MainActor
    static func resolve(
        for channel: CachedChannel, store: RailArtworkStore?, provider: HeroProviderValues,
        ratings: MDBListService? = nil, ratingsGeneration: Int = 0
    ) async -> HeroStageFields {
        await resolve(
            subject: Subject(
                name: channel.name, identity: store?.backdropIdentity(for: channel), sourceID: channel.sourceID,
                // Die Wertung folgt derselben Regel wie die Karten: vertrauenswürdige TMDB-Wertung (ab
                // Mindeststimmen) vor dem Anbieter, sonst der Anbieter, TMDB nur als Lückenfüller.
                cardRatingText: store?.ratingText(for: channel) ?? channel.providerRatingText,
                providerRating: channel.providerRating
            ),
            store: store, provider: provider, ratings: ratings, ratingsGeneration: ratingsGeneration
        )
    }

    /// **Die Auswertung einer Bühnen-Folie jeder Art** (B-979 PR 2): Film und Xtream-Serie über die Kanalzeile, die
    /// M3U-Serie über ihren Verzeichnistitel (TMDB-`tv`-Zuordnung aus dem gespeicherten Bestand, kein Anbieterwert).
    @MainActor
    static func resolve(
        for content: HomeContent.HeroContent, store: RailArtworkStore?, provider: HeroProviderValues,
        ratings: MDBListService? = nil, ratingsGeneration: Int = 0
    ) async -> HeroStageFields {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel):
            return await resolve(
                for: channel, store: store, provider: provider, ratings: ratings, ratingsGeneration: ratingsGeneration
            )
        case .m3uSeries(let series):
            return await resolve(
                subject: Subject(
                    name: series.displayTitle, identity: store?.backdropIdentity(seriesTitle: series.displayTitle),
                    sourceID: series.sourceID, cardRatingText: store?.ratingText(seriesTitle: series.displayTitle),
                    providerRating: nil
                ),
                store: store, provider: provider, ratings: ratings, ratingsGeneration: ratingsGeneration
            )
        }
    }

    /// Was die Auswertung vom Titel braucht — bei Kanal und M3U-Serie je anders gewonnen, danach dieselbe Regel.
    private struct Subject {
        let name: String
        let identity: EnrichmentIdentity?
        let sourceID: UUID?
        /// Die Wertung der Karte (TMDB vor Anbieter), falls keine Zeile zur Folie gespeichert ist.
        let cardRatingText: String?
        let providerRating: String?
    }

    @MainActor
    private static func resolve(
        subject: Subject, store: RailArtworkStore?, provider: HeroProviderValues,
        ratings: MDBListService?, ratingsGeneration: Int
    ) async -> HeroStageFields {
        var fields = HeroStageFields(
            title: DetailHeroTitle.display(subject.name),
            backdropURL: provider.backdropURL,
            ratingText: subject.cardRatingText,
            genreText: provider.genreText,
            overviewText: provider.plot,
            yearText: provider.yearText,
            runtimeMinutes: MetadataPriority.runtimeMinutes(
                enriched: nil, richMinutes: nil, providerSeconds: provider.runtimeSeconds
            )
        )
        guard let store, let identity = subject.identity,
              let match = await cachedMatch(for: identity, store: store, provider: provider) else { return fields }
        fields.adopt(
            match, rich: await store.cachedRichDetail(for: match, sourceID: subject.sourceID), name: subject.name,
            providerRating: subject.providerRating, provider: provider
        )
        fields.externalRatings = await ratings?.stored(
            tmdbID: match.details.tmdbID, mediaType: match.details.mediaType, quality: match.quality
        )
        fields.externalRatingsGeneration = fields.externalRatings == nil ? nil : ratingsGeneration
        return fields
    }

    /// Die Folie ganz aus dem Stand der besuchten Detailseite (B-972), Lücken nur vom Anbieter desselben Eintrags.
    static func showing(
        _ state: MovieTMDBState, for content: HomeContent.HeroContent, provider: HeroProviderValues
    ) -> HeroStageFields {
        let (name, rating): (String, String?) = switch content {
        case .movie(let channel), .xtreamSeries(let channel): (channel.name, channel.providerRating)
        case .m3uSeries(let series): (series.displayTitle, nil)
        }
        var fields = HeroStageFields(title: DetailHeroTitle.display(name))
        fields.adopt(state.match, rich: state.rich, name: name, providerRating: rating, provider: provider)
        return fields
    }

    /// Die Felder eines Treffers nach seiner Güte — die eine Regel für Auswertung und Detailbesuch.
    private mutating func adopt(
        _ match: TMDBMatch, rich: TMDBRichDetail?, name: String, providerRating: String?, provider: HeroProviderValues
    ) {
        let details = match.details
        workID = details.tmdbID
        workPosterURL = DisplayArtworkPriority.usable(details.posterURL)
        title = DetailHeroTitle.display(MetadataPriority.title(
            enriched: match, providerTitle: name, contentLanguage: .current
        ) ?? name)
        // Die Wertung aus DERSELBEN Zeile — die Karten-Speicher kennen eine Bühnenfolie
        // nicht, deren Titel in keiner Reihe steht.
        let rating = TMDBCardRules.ratingWithOrigin(match: match, providerRating: providerRating)
        ratingText = PosterRatingBadge.text(for: rating?.value)
        ratingOrigin = rating?.origin
        runtimeMinutes = MetadataPriority.runtimeMinutes(
            enriched: match, richMinutes: rich?.runtimeMinutes, providerSeconds: provider.runtimeSeconds
        )
        ageRatingText = MetadataPriority.ageRatingText(value: rich?.ageRating, region: rich?.ageRatingRegion)
        let tmdbBackdrop = DisplayArtworkPriority.usable(details.backdropURL)
        let tmdbGenre = details.genre.flatMap { $0.isEmpty ? nil : $0 }
        // Jahreszahl ohne Tausendertrennung — `String(describing:)` liefert für ein `Int` die reine
        // Ziffernfolge; eine Zahlformatierung würde „2.024" schreiben.
        let tmdbYear = TMDBCardRules.year(match: match, providerYear: nil).map { String($0) }
        switch match.quality {
        case .trusted:
            backdropURL = tmdbBackdrop ?? provider.backdropURL
            genreText = tmdbGenre ?? provider.genreText
            yearText = tmdbYear ?? provider.yearText
            overviewText = details.plot(contentLanguage: .current, providerText: provider.plot)
        case .weak:
            isWeakMatch = true
            backdropURL = provider.backdropURL ?? tmdbBackdrop
            genreText = provider.genreText ?? tmdbGenre
            yearText = provider.yearText ?? tmdbYear
            overviewText = provider.plot ?? details.plot(contentLanguage: .current)
        }
    }

    /// Die gespeicherte Zuordnung einer Bühnen-Folie — ohne Netz. Auch das Nachladen (B-974 Teil 2) fragt hier, damit
    /// es die Wertungen zu genau der Zuordnung holt, unter der die Bühne sie liest.
    @MainActor
    static func stageMatch(
        for channel: CachedChannel, store: RailArtworkStore, provider: HeroProviderValues
    ) async -> TMDBMatch? {
        guard let identity = store.backdropIdentity(for: channel) else { return nil }
        return await cachedMatch(for: identity, store: store, provider: provider)
    }

    /// Die gespeicherte Zeile mit derselben Zuordnung wie auf der Detailseite: zuerst mit Kennung und Jahr aus
    /// den Anbieterangaben, sonst die Zeile der Karte. Auch der Katalog-Kopf liest hier (B-972).
    @MainActor
    static func cachedMatch(
        for identity: EnrichmentIdentity, store: RailArtworkStore, provider: HeroProviderValues
    ) async -> TMDBMatch? {
        guard let detailed = EnrichmentIdentity(
            title: identity.title, mediaType: identity.mediaType, providerTMDBID: provider.tmdbID
        ), detailed.providerTMDBID != nil else {
            let card = await store.cachedMatch(for: identity, catalogYear: provider.year)
            // Ohne Kennung zählt die Zeile unter Anbietername und Anbieterjahr, erst danach die der Karte.
            guard provider.year != nil || provider.detailTitle != nil, identity.providerTMDBID == nil,
                  let match = await store.cachedDetailMatch(for: identity, detailTitle: provider.detailTitle, year: provider.year)
            else { return card }
            // Eine schwache Zeile eines anderen Werks mischt sich nicht unter Plakat und Wertung der Karte; deren Werk
            // füllt dann nur Lücken, weil die Detailseite es nicht bestätigt (B-972).
            guard match.quality == .weak, let card, card.details.tmdbID != match.details.tmdbID else { return match }
            return TMDBMatch(details: card.details, quality: .weak)
        }
        if let match = await store.cachedMatch(for: detailed, catalogYear: provider.year) { return match }
        // Die Zeile der Karte gehört zu einer anderen Nummer als die Anbieterangaben: Die Detailseite löst die des
        // Anbieters auf. Bis dahin füllt die fremde Zeile nur Lücken und liefert keinen Titel.
        return await store.cachedMatch(for: identity, catalogYear: provider.year)
            .map { TMDBMatch(details: $0.details, quality: .weak) }
    }

    /// Das Plakat einer Bühnen-Folie: das Plakat des Kartenspeichers (TMDB vor Anbieter bei
    /// vertrauenswürdiger Zuordnung, schwach nur ohne wirksames Anbieter-Cover — `posterURL(for:)`
    /// trägt die Güte), sonst das brauchbare Anbieterbild (`provider`, tote Adressen schon entfernt).
    @MainActor
    static func posterURL(for channel: CachedChannel, provider: String?, store: RailArtworkStore?) -> URL? {
        DisplayArtworkPriority.usable(store?.posterURL(for: channel) ?? provider)
            .flatMap { URL(string: $0) }
    }
}

extension CatalogHeroCandidate {
    /// **Derselbe Titel wie auf der Detailseite des Ziels** (B-975, `MetadataPriority.title`): übersetzter TMDB-Titel
    /// bei vertrauenswürdiger Zuordnung, sonst der Katalogname ohne Anbieter-Zusätze („EN - … (ITALIAN ENG-SUB)").
    /// Ein Trend-Platz hat keinen eigenen Weg: Es zählt die gespeicherte Zeile seines Ziels; ohne sie steht der
    /// Listeneintrag als Treffer ein, mit derselben Güteregel — die Detailseite löst in aller Regel dasselbe Werk auf.
    /// Scheitert ihr Abruf oder findet sie ein anderes Werk, gilt ab dem Besuch ihr Titel (Nutzerentscheid 2026-12-17).
    /// - Parameter detailCanResolve: `false` ohne TMDB-Schlüssel. Dann bleibt auch die Detailseite beim Katalognamen.
    func stageTitle(match: TMDBMatch?, detailCanResolve: Bool) -> String {
        let trendMatch = !detailCanResolve ? nil : target.titleIdentity.flatMap {
            trendEntry?.match(for: $0, contentLanguage: .current)
        }
        return target.stageTitle(enriched: match ?? trendMatch)
    }
}

extension CatalogHeroTarget {
    fileprivate var catalogTitle: String {
        switch self {
        case let .movie(versions), let .xtreamSeries(versions): versions.first.name
        case let .m3uSeries(versions): versions.first.displayTitle
        }
    }

    fileprivate var titleIdentity: EnrichmentIdentity? {
        switch self {
        case let .movie(versions), let .xtreamSeries(versions): EnrichmentIdentity(channel: versions.first)
        case .m3uSeries: EnrichmentIdentity(title: catalogTitle, mediaType: .tv)
        }
    }

    /// Der Titel der Detailseite zu dieser Zuordnung (`MetadataPriority.title`).
    func stageTitle(enriched match: TMDBMatch?) -> String {
        DetailHeroTitle.display(MetadataPriority.title(
            enriched: match, providerTitle: catalogTitle, contentLanguage: .current
        ) ?? catalogTitle)
    }
}

/// **Ein abzählbarer Vorrat an Netz-Nachschlägen** für einen Aufbau von Bühne oder Katalog-Kopf (B-902 PR 4b,
/// Plan 10.3: je Fläche 0–5). Jeder Aufbau legt seinen eigenen an und reicht ihn durch — ein
/// abgebrochener Aufbau kann so nicht vom Vorrat seines Nachfolgers zehren. Ohne Aktor-Bindung, damit er als
/// Vorgabewert taugt; benutzt wird er nur aus dem einen Aufbau heraus.
final class HeroLookupBudget {
    private var remaining: Int
    init(limit: Int = HeroSlideSelection.slideLimit) { remaining = max(0, limit) }
    /// Nimmt einen Nachschlag aus dem Vorrat; `false`, wenn er aufgebraucht ist.
    func take() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}
