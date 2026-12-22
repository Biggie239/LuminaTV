import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **Der gezielte Bild-Refresh der Startseite** (B-481) — aus `HomeScreen+RailData.swift`
/// herausgelöst, weil diese Datei mit B-775 ihre Längengrenze überschritt (T-007-Muster).
/// Reine Verschiebung: kein Verhaltensunterschied, nur die Sichtbarkeit der drei Member, die der
/// Rail-Neuaufbau aufruft, ist jetzt modulweit statt dateiweit (SE-0169 — `private` in einer
/// Extension reicht nur innerhalb einer Datei).
///
/// Der Grundgedanke bleibt: Ein eintreffendes Plakat adressiert über einen Rückwärts-Index genau
/// die Karten, die es betrifft, statt den ganzen `railData`-Schnappschuss neu zu bauen.
extension HomeContent {

    /// Lädt Szenenbilder nur für Hero-Slides (Karten/Rails bleiben beim Plakat).
    /// Nach jedem `await` Cancellation prüfen — sonst kann ein abgebrochener Alt-Lauf nach
    /// Quellwechsel das Szenenbild des alten Slides auf den neuen Index schreiben
    /// (gleiches Muster wie der Poster-Callback in `rebuildRails`).
    func loadHeroBackdrops(
        store: RailArtworkStore, index: [EnrichmentDisplayKey: [RailCardRef]], budget: HeroLookupBudget?
    ) async {
        // B-882: „Plakat pur" zeigt nie ein Szenenbild — dafür keine Anfragen.
        guard stageBuildPlan.loadsBackdrops else { return }
        for slide in shownRailData.heroSlides {
            if !isBuildAlive { return }
            let before = heroBackdropURL(for: slide.content, store: store)
            // B-902 PR 4b: aus demselben Vorrat wie das Warm-up — die Bühne kostet je Aufbau
            // höchstens `HeroSlideSelection.slideLimit` Anfragen.
            _ = await loadHeroBackdropWithinBudget(slide.content, store: store, budget: budget)
            guard isBuildAlive, isRailDataPermitted else { return }
            guard before == nil, heroBackdropURL(for: slide.content, store: store) != nil else { continue }
            // B-902 PR 4b: durch dieselbe Auswahl wie beim Aufbau — ein schwacher Treffer
            // verdrängt kein Anbieter-Querbild, und Wertung und Texte ziehen mit.
            await reresolveHeroSlide(id: slide.id, store: store)
        }
    }

    // MARK: - Gegenbild der Bühne (B-898 R3b)

    /// Letzter Schritt der Bühne eines Aufbaus: jede Folie einmal neu auswerten, **dann** — erst jetzt stehen die
    /// Adressen fest — das Gegenbild nur auf die Platte holen.
    func settleHeroStage(store: RailArtworkStore, epoch: ContentLockEpoch) async {
        await reresolveHeroSlides(store: store)
        await warmStageCounterparts(epoch: epoch)
    }

    /// **Das Gegenbild der Bühnenfolien nur auf die Platte holen** (B-898 R3b, Plan 3.5) — damit das Drehen
    /// unter „Automatisch“ ohne Netz auskommt. Nur unter „Automatisch“, nur für die gezeigten Folien
    /// (`shownRailData`, höchstens `HeroSlideSelection.slideLimit`), mit den Riegeln der Nachbarschritte
    /// (Abbruch, Lese-Epoche). Die Adresse kommt aus `imageRequest` der Maße des anderen Aufbaus
    /// (`HomeStageMetrics.counterpartImageURLString`), nie von Hand gebaut. Es entsteht kein Eintrag im
    /// Arbeitsspeicher; wer früher dreht, bekommt einmal Nachladen mit dem üblichen Platzhalter.
    func warmStageCounterparts(epoch: ContentLockEpoch) async {
        #if !os(tvOS)
        guard artworkChoice == .automatic else { return }
        let metrics = heroStageMetrics(topSafeInset: topSafeInsetMeasured)
        let store = artworkLoaderProvider.sharedArtworkStore
        for slide in shownRailData.heroSlides {
            guard !Task.isCancelled, isRailBuildCurrent(epoch) else { return }
            guard let address = metrics.counterpartImageURLString(
                for: slide.item, isUnavailable: { store.isPosterUnavailable($0) }
            ), let url = URL(string: address) else { continue }
            _ = await PosterImagePreheater.shared.warmDisk(url: url)
        }
        #endif
    }

    // MARK: - Anbieterangaben der Bühne (B-840)

    /// **Jahr, Genre und Beschreibung der Bühnen-Titel vom Anbieter** (B-840, Nutzerentscheid
    /// 2026-10-28).
    ///
    /// Bis hierher kamen die drei Angaben nur aus dem früheren TheTVDB-Speicher (`buildHeroSlides`). Seit
    /// TheTVDB abgeschaltet ist (B-832), blieb die Bühne ohne Jahr und Genre, während die
    /// Detailseite beides zeigte. Jetzt nimmt die Bühne denselben Weg wie die Detailseite:
    /// `CachedProviderDetailProvider` mit DERSELBEN Basis und Drossel (`MovieDetailScreen`) — erst
    /// der lokale 30-Tage-Speicher, sonst ein gedrosselter `get_vod_info`. Höchstens ein Abruf je
    /// Slide (≤ `HeroSlideSelection.slideLimit`), nur Xtream-Filme; M3U hat keine Anbieterquelle.
    ///
    /// B-902 PR 4b: Die Werte landen an der Folie (`providerValues`); was angezeigt wird, entscheidet
    /// `HeroStageFields.resolve` — bei vertrauenswürdiger TMDB-Zuordnung füllen sie Lücken, bei schwacher
    /// gehen sie vor. Die Zuordnung läuft über die Slide-Kennung statt über die Position, und nach jedem
    /// `await` gilt der Abbruch-Riegel (Muster `loadHeroBackdrops`).
    func loadHeroProviderMeta() async {
        let snapshots = Dictionary(
            sources.map { ($0.id, SourceSnapshot(copying: $0)) }, uniquingKeysWith: { first, _ in first }
        )
        let jobs: [HeroProviderMetaJob] = shownRailData.heroSlides.compactMap { slide in
            // B-889: Fehlt nur das Szenenbild (Bühne mit Querbild), genügt das als Anlass.
            // B-974: Die Beschreibung zählt nur, wo die Bühne sie zeigt (Apple TV); sonst die Laufzeit.
            guard slide.yearText == nil || slide.genreText == nil
                    || (stageBuildPlan.carriesProviderPlot ? slide.overviewText == nil : slide.runtimeMinutes == nil)
                    || (stageBuildPlan.loadsBackdrops && slide.item.backdropURLString == nil)
                    // B-902 PR 4b: Bei schwacher Zuordnung gehen die Anbieterangaben vor (Plan 5.2).
                    || slide.tmdbMatchIsWeak,
                  // Nur Filme: Serien-Folien holen keine Anbieterangaben (B-979 PR 2, kein neuer Netzweg).
                  let channel = slide.content.movieChannel,
                  let sourceID = channel.sourceID,
                  let source = snapshots[sourceID], source.kind == .xtream else { return nil }
            return HeroProviderMetaJob(slideID: slide.id, streamID: channel.streamID, source: source)
        }
        guard !jobs.isEmpty else { return }
        let provider = CachedProviderDetailProvider(
            base: MovieDetailScreen.sharedBaseProvider,
            cache: ProviderDetailCache.make(modelContainer: modelContext.container),
            throttle: MovieDetailScreen.sharedProviderDetailThrottle
        )
        for job in jobs {
            guard isBuildAlive else { return }
            // Ein Fehler (Netz, Drosselung) lässt nur diesen Slide ohne Angaben — kein Abbruch.
            guard let metadata = try? await provider.metadata(for: job.streamID, source: job.source),
                  isBuildAlive, isRailDataPermitted,
                  let index = railData.heroSlides.firstIndex(where: { $0.id == job.slideID }) else { continue }
            // B-902 PR 4b: Die Anbieterwerte kommen an die Folie; was angezeigt wird, entscheidet
            // dieselbe Auswahl wie beim Aufbau (`HeroStageFields.resolve`, nach Güte der Zuordnung).
            railData.heroSlides[index] = merging(metadata, into: railData.heroSlides[index])
            await reresolveHeroSlide(id: job.slideID, store: artworkLoaderProvider.sharedArtworkStore)
        }
    }

    /// Legt die Anbieterangaben an die Folie (`providerValues`); das Querbild zusätzlich als Ersatzkandidat —
    /// auch ein gerade totes, als Szenenbild aber nur ein lebendes.
    private func merging(_ metadata: ItemMetadata, into slide: HeroSlide) -> HeroSlide {
        var slide = slide
        slide.providerValues.adopt(metadata)
        if let backdrop = DisplayArtworkPriority.usable(metadata.providerBackdropURL) {
            if slide.item.providerBackdropURLString == nil { slide.item = slide.item.withProviderBackdrop(backdrop) }
            if !artworkLoaderProvider.sharedArtworkStore.isPosterUnavailable(backdrop) {
                slide.providerValues.backdropURL = backdrop
            }
        }
        return slide
    }

    /// B-889: Das gespeicherte Anbieter-Querbild eines Bühnen-Titels (nur Xtream-Filme, rein lokal).
    /// `known` ist der Ersatzkandidat für den Fall, dass das gewählte Szenenbild ausfällt; `alive` dasselbe
    /// Bild, solange es nicht als tot gemeldet ist — nur das darf als Szenenbild gewählt werden.
    /// Welches Szenenbild gilt, entscheidet `HeroStageFields.resolve` nach Güte (B-902 PR 4b).
    func heroProviderBackdrop(_ stored: String?) -> (alive: String?, known: String?) {
        guard let known = stored, !known.isEmpty else { return (nil, nil) }
        let alive = artworkLoaderProvider.sharedArtworkStore.isPosterUnavailable(known) ? nil : known
        return (alive, known)
    }

    /// **Wertet eine Bühnen-Folie neu aus** (B-902 PR 4b) — mit dem jetzigen TMDB-Bestand und
    /// den an der Folie liegenden Anbieterwerten, durch dieselbe Auswahl wie beim Aufbau. Aufgerufen, wenn
    /// ein Szenenbild-Treffer oder Anbieterangaben eintreffen und am Ende des Aufbaus. Adressiert über die
    /// Kennung; ist die Folie inzwischen weg oder ersetzt, passiert nichts.
    ///
    /// `isCurrent` (B-974 Teil 2): die Zulassung eines Aufrufers, der nur unter einer Bedingung schreiben darf (Bühne
    /// aktiv, Lauf nicht abgebrochen) — geprüft unmittelbar vor der Zuweisung, nach dem letzten `await`.
    func reresolveHeroSlide(id: String, store: RailArtworkStore, isCurrent: () -> Bool = { true }) async {
        guard var slide = railData.heroSlides.first(where: { $0.id == id }) else { return }
        // B-974: Ein Schlüsselwechsel bei MDBList macht die gelesenen Fremdwertungen ebenso ungültig.
        var ratingsKey = mdblistKeyGeneration
        var fields = await HeroStageFields.resolve(
            for: slide.content, store: store, provider: slide.providerValues, ratings: stageRatingsService,
            ratingsGeneration: ratingsKey
        )
        // Haben sich die Anbieterwerte während des Lesens geändert (paralleler
        // Anbieterabruf), mit dem neuen Stand erneut auswerten — eine überholte Auswertung stellt nichts zu.
        // Gedeckelt: Jeder Durchgang braucht eine echte Änderung, und es gibt nur einen Anbieterabruf je Folie.
        for _ in 0..<3 {
            guard isBuildAlive, isRailDataPermitted,
                  let neu = railData.heroSlides.first(where: { $0.id == id }) else { return }
            guard neu.providerValues != slide.providerValues || ratingsKey != mdblistKeyGeneration else { break }
            slide = neu
            ratingsKey = mdblistKeyGeneration
            fields = await HeroStageFields.resolve(
                for: slide.content, store: store, provider: slide.providerValues, ratings: stageRatingsService,
                ratingsGeneration: ratingsKey
            )
        }
        guard ratingsKey == mdblistKeyGeneration,
              let replacement = railData.heroSlides.resolvedReplacement(
                  for: id, fields: fields, resolvedWith: slide.providerValues,
                  loadsBackdrops: stageBuildPlan.loadsBackdrops,
                  isPermitted: { isBuildAlive && isRailDataPermitted && isCurrent() }
              ) else { return }
        railData.heroSlides[replacement.index] = replacement.slide
    }

    /// Die Folien, wie die Bühne sie zeigt: mit dem Titel der in dieser Sitzung besuchten Detailseite (B-975) und
    /// **aus einem Werk** (`HeroSlide.showingOneWork`, B-972).
    func adoptingDetailTitles(_ slides: [HeroSlide]) -> [HeroSlide] {
        let store = artworkLoaderProvider.sharedArtworkStore
        return slides.map { slide in
            slide.showingOneWork(
                visited: visitedDetail(for: slide.content, store: store),
                provider: providerStagePoster(for: slide.content, store: store),
                isUnavailable: store.isPosterUnavailable
            )
        }
    }

    /// Alle Bühnen-Folien einmal neu auswerten — am Ende eines Aufbaus, wenn Bilder- und Anbieterkette durch
    /// sind (Bei voller Bühne läuft sonst kein zweiter Aufbau, der Treffer nachzieht).
    func reresolveHeroSlides(store: RailArtworkStore) async {
        for id in railData.heroSlides.map(\.id) {
            guard isBuildAlive else { return }
            await reresolveHeroSlide(id: id, store: store)
        }
    }

    /// Ein Abruf für `loadHeroProviderMeta`: welcher Slide, welcher Stream, welche Quelle.
    struct HeroProviderMetaJob {
        let slideID: String
        let streamID: String
        let source: SourceSnapshot
    }

    // MARK: - Szenenbilder der Weiterschauen-Reihe

    /// Hängt einer frisch gebauten Weiterschauen-Karte das schon geladene Szenenbild an —
    /// siehe `ContinueBackdropPlan.attachingCached`.
    func attachingCachedBackdrop(_ card: HomeCard, store: RailArtworkStore?) -> HomeCard {
        ContinueBackdropPlan.attachingCached(card, store: store)
    }

    static var continueBackdropScope: ContinueBackdropPlan.Scope {
        #if os(tvOS)
        .moviesAndEpisodes
        #else
        .moviesOnly
        #endif
    }

    /// **Szenenbilder für die Querkarten der Weiterschauen-Reihe** (Gerätebeobachtung 2026-10-10: Apple TV
    /// zeigte einen Streifen aus dem Hochkant-Plakat; B-927: iPhone zeigte bei Filmen das Plakat mittig
    /// auf grauem Grund).
    ///
    /// Seit B-898 R3 ist die Karte auf allen Plattformen quer; der Weg war bis B-927 auf tvOS beschränkt.
    /// Was geladen und wohin zugestellt wird, entscheidet `ContinueBackdropPlan`; hier steht nur die
    /// Anbindung an `railData` samt Abbruch-Riegel. **Umfang je Plattform:** Apple TV lädt Filme und
    /// Serien-Episoden, iPhone und iPad nur Filme — die Serien-Regel von B-902 PR 5b (M3U-Episoden
    /// behalten das Anbieterbild) bleibt dort unberührt.
    /// Liefert, ob mindestens ein Szenenbild zugestellt wurde — der iOS-Nachlauf wärmt nur dann
    /// erneut vor.
    @discardableResult
    func loadContinueBackdrops(store: RailArtworkStore) async -> Bool {
        let jobs = ContinueBackdropPlan.jobs(for: shownRailData.homeRails, store: store, scope: Self.continueBackdropScope)
        guard !jobs.isEmpty else { return false }
        var delivered = false
        await ContinueBackdropPlan.load(jobs, store: store) { result in
            guard isBuildAlive, isRailDataPermitted, mayChangeContinueImage(cardID: result.cardID) else { return }
            ContinueBackdropPlan.deliver(result, to: &railData.homeRails)
            delivered = true
        }
        return delivered
    }

    // MARK: - Gezielter Poster-Refresh (B-481)

    /// Position einer Karte/eines Hero-Slides im `railData`-Snapshot — Adressierung für den
    /// gezielten Poster-Refresh, statt den ganzen Snapshot neu zu bauen.
    enum RailCardRef {
        case hero(Int)
        case home(rail: Int, card: Int)
        case discover(rail: Int, card: Int)
    }

    /// Rückwärts-Index Poster-Schlüssel → Kartenpositionen aus dem aktuellen `railData`. Nur Karten,
    /// die überhaupt einen TMDB-Poster bekommen können (Anzeige-Schlüssel vorhanden), landen drin — Live-/
    /// Logo-Karten brauchen keinen Refresh.
    func buildPosterIndex(store: RailArtworkStore) -> [EnrichmentDisplayKey: [RailCardRef]] {
        var index: [EnrichmentDisplayKey: [RailCardRef]] = [:]
        func add(_ key: EnrichmentDisplayKey?, _ ref: RailCardRef) {
            guard let key else { return }
            index[key, default: []].append(ref)
        }
        for (slideIndex, slide) in railData.heroSlides.enumerated() {
            for key in heroDisplayKeys(for: slide.content, store: store) { add(key, .hero(slideIndex)) }
        }
        for (railIndex, rail) in railData.homeRails.enumerated() {
            for (cardIndex, card) in rail.cards.enumerated() {
                add(posterKey(for: card, store: store), .home(rail: railIndex, card: cardIndex))
            }
        }
        for (railIndex, rail) in railData.discoverRails.enumerated() {
            for (cardIndex, card) in rail.cards.enumerated() {
                add(posterKey(for: card, store: store), .discover(rail: railIndex, card: cardIndex))
            }
        }
        return index
    }

    /// Poster-Schlüssel einer Karte — Kanal-Karten über den Kanal, Episoden über den Serientitel.
    private func posterKey(for card: HomeCard, store: RailArtworkStore) -> EnrichmentDisplayKey? {
        switch card.target {
        case .channel(let channel): return store.displayKey(for: channel)
        case .episode(let row):
            // B-584: `posterSeriesTitle` zuerst — bei M3U-Episoden steht der Serienname NICHT am
            // Fortschritt, sondern kommt aus dem Verzeichnis-Nachschlag. Ohne ihn fand ein
            // eintreffendes Poster seine Karte nicht wieder.
            let title = card.posterSeriesTitle ?? row.episodeSeriesTitle
            return title.flatMap { store.displayKey(seriesTitle: $0) }
        case .series(let series):
            return store.displayKey(seriesTitle: series.displayTitle)
        // B-780 PR 3: Trend-Karten tragen ihr Plakat direkt aus der Liste — kein TMDB-Nachschlag,
        // deshalb kein Rückwärtsindex-Schlüssel.
        case .trending: return nil
        }
    }

    /// Setzt das aufgelöste Poster in ALLE Karten mit diesem Schlüssel — nur `posterURLString`/
    /// `posterIsArtwork` der betroffenen `CatalogItem`s ändern sich (`withPoster`), Fortschritt/
    /// Titel/Verlauf bleiben. Positionen sind stabil: der Refresh ändert keine Snapshot-Struktur.
    func applyResolvedPoster(
        key: EnrichmentDisplayKey, store: RailArtworkStore, index: [EnrichmentDisplayKey: [RailCardRef]]
    ) {
        guard isRailDataPermitted, let refs = index[key] else { return }
        // Je Karte entscheiden: Zugestellt wird nur ein **neu** aufgelöstes Plakat,
        // die Karte zeigt also noch ihr Anbieter-Cover (oder keines). Ein Plakat aus schwacher Zuordnung
        // verdrängt dieses Cover nicht (Plan 5.2).
        for ref in refs {
            switch ref {
            case .hero(let slideIndex):
                // B-902 PR 4b: Die Bühne liest TMDB ohne Tor; die Güte trägt `posterURL(forKey:)`.
                guard railData.heroSlides.indices.contains(slideIndex) else { continue }
                let slide = railData.heroSlides[slideIndex]
                guard let url = store.posterURL(
                    forKey: key, providerPoster: heroProviderPoster(for: slide.content, store: store)
                ), url != slide.item.posterURLString else { continue }
                railData.heroSlides[slideIndex].item = slide.item.withPoster(url)
            case .home(let railIndex, let cardIndex):
                updateCard(in: \.homeRails, rail: railIndex, card: cardIndex, key: key, store: store)
            case .discover(let railIndex, let cardIndex):
                updateCard(in: \.discoverRails, rail: railIndex, card: cardIndex, key: key, store: store)
            }
        }
    }

    /// **Das Anbieter-Cover einer Karte nach Zieltyp** — dieselbe Auswahl wie beim
    /// Aufbau, damit Erstaufbau und Zustellung dasselbe Plakat wählen. Nur Kanäle tragen ein echtes Cover;
    /// das `logoURL` einer M3U-Serie ist das Logo ihrer ersten Folge, bei Episoden oft ein Folgen-Still
    /// (B-584) — beide zählen beim Aufbau nicht als Cover (`RailArtworkStore.posterURL(seriesTitle:)`)
    /// und deshalb auch hier nicht. Das Bild, das die Karte gerade zeigt, wäre dafür der falsche Zeuge.
    private func providerCover(of card: HomeCard, store: RailArtworkStore) -> String? {
        switch card.target {
        case .channel(let channel): return store.effectiveProviderPosterURL(for: channel)
        case .episode, .series, .trending: return nil
        }
    }

    /// Das Folgenbild einer Verzeichnisserie, sobald ihr Nachschlag ohne Plakat zu Ende ist.
    private func episodeStill(of card: HomeCard, key: EnrichmentDisplayKey, store: RailArtworkStore) -> String? {
        guard case .series(let series) = card.target, lookedUpSeries.contains(key) else { return nil }
        return store.effectiveProviderPosterURL(series.logoURL)
    }

    /// **Stellt bereits vorliegende Kartenwerte nach**: Der app-weite Speicher kann
    /// zwischen Aufbau der Reihen und dem eigenen Nachschlag gefüllt werden (etwa von einer Übersicht); der
    /// Nachschlag meldet dann nichts Neues, und die Karte behielte den Stand ihres Aufbaus. Ein Durchlauf
    /// über den Rückwärts-Index, rein im Speicher — geschrieben wird nur, was sich unterscheidet.
    func applyCurrentCardValues(store: RailArtworkStore, index: [EnrichmentDisplayKey: [RailCardRef]]) {
        for key in index.keys where store.hasCardValue(key) {
            applyResolvedPoster(key: key, store: store, index: index)
        }
    }

    /// Ersetzt Poster und Wertung einer einzelnen Karte in `railData` (B-481) — Bounds-geguardet; die
    /// Position bleibt stabil, da der Refresh keine Snapshot-Struktur ändert.
    ///
    /// **Wertung (B-902 PR 4a):** Die Karte trägt ihre Zahl aus dem Aufbau; beim kalten
    /// Aufbau ist das die Anbieter-Wertung. Trifft der TMDB-Treffer ein, liest die Karte ihre Zahl neu
    /// aus demselben Leser wie beim Aufbau (`RailArtworkStore.ratingText`). Nur Kanal-Karten außerhalb
    /// von Weiterschauen — dort zeigt keine Karte eine Wertung, und das bleibt so. Serien-Karten über
    /// ihren Titel (`RailArtworkStore.ratingText(seriesTitle:)`).
    private func updateCard(
        in keyPath: WritableKeyPath<HomeRailData, [HomeRail]>, rail: Int, card: Int,
        key: EnrichmentDisplayKey, store: RailArtworkStore
    ) {
        guard railData[keyPath: keyPath].indices.contains(rail),
              railData[keyPath: keyPath][rail].cards.indices.contains(card) else { return }
        let karte = railData[keyPath: keyPath][rail].cards[card]
        // B-972: Was man gerade sieht, bleibt; ein später Wert füllt nur leere Stellen.
        let holds = holdsShownCards
        if !(holds && karte.showsImage),
           let poster = store.posterURL(forKey: key, providerPoster: providerCover(of: karte, store: store))
               ?? episodeStill(of: karte, key: key, store: store),
           poster != karte.item.posterURLString {
            railData[keyPath: keyPath][rail].cards[card].item = karte.item.withPoster(poster)
        }
        guard railData[keyPath: keyPath][rail].id != HomeRail.continueRailID else { return }
        let wertung: String?
        switch karte.target {
        case .channel(let channel): wertung = store.ratingText(for: channel) ?? channel.providerRatingText
        // M3U-Serien bekommen ihre Wertung über den Serientitel.
        case .series(let series): wertung = store.ratingText(seriesTitle: series.displayTitle)
        case .episode, .trending: return
        }
        if wertung != karte.ratingText, !(holds && karte.ratingText != nil) {
            railData[keyPath: keyPath][rail].cards[card].ratingText = wertung
        }
    }
}

/// **Szenenbilder der Weiterschauen-Reihe als Werte** — welche Karten eines brauchen, wie es
/// geladen und an welche Karte es zugestellt wird. Vom Bildschirm getrennt, damit genau diese
/// drei Entscheidungen prüfbar sind.
///
/// Anders als der Plakat-Weg derselben Reihe fragt dieser auch für Karten mit Anbieter-Cover —
/// ein Anbieter liefert kein Szenenbild. Die Reihe ist auf `continueWatchingLimit` Karten
/// gedeckelt, geladen wird im Fenster des Laders; Plakat und Szenenbild eines Titels kommen aus
/// derselben gespeicherten TMDB-Antwort.
@MainActor
enum ContinueBackdropPlan {
    /// Ein Nachschlag und sein Ergebnis — über die Karten-Kennung adressiert, nicht über die
    /// Position: Die Reihe kann sich während des Ladens ändern.
    struct Job: Sendable, Equatable {
        let cardID: String
        let identity: EnrichmentIdentity
        var url: String?
    }

    /// Die Identität, unter der eine Weiterschauen-Karte ihr Szenenbild findet — der Kanal bei
    /// Filmen, der Serientitel bei Episoden (derselbe Titel wie beim Plakat, B-584).
    static func identity(for card: HomeCard, store: RailArtworkStore) -> EnrichmentIdentity? {
        switch card.target {
        case .channel(let channel): return store.backdropIdentity(for: channel)
        case .episode(let row):
            return (card.posterSeriesTitle ?? row.episodeSeriesTitle)
                .flatMap { store.backdropIdentity(seriesTitle: $0) }
        case .series, .trending: return nil
        }
    }

    /// Hängt einer frisch gebauten Karte das Szenenbild an, das schon im Anzeige-Speicher liegt
    /// — reines Lesen. Ohne das verlöre die Karte ihr Bild bei jedem Neuaufbau der Reihe (jeder
    /// gespeicherte Fortschritt löst einen aus) bis zum Nachladen.
    static func attachingCached(_ card: HomeCard, store: RailArtworkStore?) -> HomeCard {
        guard card.item.backdropURLString == nil, let store,
              let identity = identity(for: card, store: store),
              let url = store.backdropURL(forKey: identity.displayKey) else { return card }
        var copy = card
        copy.item = card.item.withBackdrop(url)
        return copy
    }

    /// Wer ein Szenenbild nachgeladen bekommt. Die Serien-Regel von B-902 PR 5b bleibt auf iPhone und
    /// iPad unberührt: Dort laden nur Filme (B-927); Episoden-Karten lädt nur der Apple TV.
    enum Scope: Sendable {
        case moviesOnly
        case moviesAndEpisodes
    }

    /// Obergrenze der Aufträge je Aufbau. **Produktionsgrenze ist der Reihendeckel**: Die Reihe wird
    /// schon bei der Emission auf `continueWatchingLimit` (40) Karten gekürzt; diese Konstante gilt nur
    /// für separat angelieferte, längere Reihen.
    ///
    /// **Aufträge sind keine HTTP-Anfragen.** Ein Auftrag fragt erst den Zwischenspeicher
    /// (`RailArtworkStore`, dahinter die TMDB-Zeilen); ein gespeichertes Szenenbild und ein gespeicherter
    /// Fehltreffer kosten kein Netz. Ein Auftrag kann mehr als eine Anfrage auslösen — fehlt der
    /// Anbieter-Bezug (TMDB-Kennung) oder wird er zurückgewiesen, folgt die Namenssuche. Gleichzeitig
    /// laufen höchstens `CardArtworkLoader.defaultMaxConcurrentLookups` (6); gleiche Titel teilen sich
    /// einen Abruf (Single-Flight). Wird dessen Eigentümer abgebrochen (Quellenwechsel, neuer Aufbau),
    /// ist nichts gespeichert, und der nächste Aufbau wiederholt den Abruf. Kein Laden beim Scrollen.
    static let maxJobs = HomeContent.continueWatchingLimit

    /// Die Aufträge der Weiterschauen-Reihe: jede Karte ohne Szenenbild, die eines bekommen kann.
    static func jobs(
        for rails: [HomeRail], store: RailArtworkStore, scope: Scope = .moviesAndEpisodes, limit: Int = maxJobs
    ) -> [Job] {
        guard let rail = rails.first(where: { $0.id == HomeRail.continueRailID }) else { return [] }
        let jobs: [Job] = rail.cards.compactMap { card in
            if case .episode = card.target, scope == .moviesOnly { return nil }
            guard card.item.backdropURLString == nil,
                  let identity = identity(for: card, store: store) else { return nil }
            return Job(cardID: card.id, identity: identity)
        }
        return Array(jobs.prefix(limit))
    }

    /// Lädt im Fenster des Laders und meldet jeden Treffer. Nach einem Abbruch wird nichts mehr
    /// gemeldet (Eigenschaft von `BoundedArtworkRun`).
    static func load(_ jobs: [Job], store: RailArtworkStore, onResult: (Job) -> Void) async {
        await BoundedArtworkRun.run(
            jobs,
            concurrency: CardArtworkLoader.defaultMaxConcurrentLookups,
            resolve: { [store] job -> Job? in
                await store.loadBackdropIfNeeded(job.identity)
                guard let url = store.backdropURL(forKey: job.identity.displayKey) else { return nil }
                return Job(cardID: job.cardID, identity: job.identity, url: url)
            },
            onResult: onResult
        )
    }

    /// Stellt ein Ergebnis der Karte mit dieser Kennung zu. Ist sie inzwischen aus der Reihe
    /// verschwunden, passiert nichts.
    static func deliver(_ result: Job, to rails: inout [HomeRail]) {
        guard let url = result.url,
              let railIndex = rails.firstIndex(where: { $0.id == HomeRail.continueRailID }),
              let cardIndex = rails[railIndex].cards.firstIndex(where: { $0.id == result.cardID })
        else { return }
        rails[railIndex].cards[cardIndex].item = rails[railIndex].cards[cardIndex].item.withBackdrop(url)
    }
}

extension HomeContent.HeroSlide {
    /// **Eine Folie zeigt ein Werk** (B-972). Löst die besuchte Detailseite vertrauenswürdig ein anderes auf als die Folie,
    /// folgt ihr alles; sonst nur der Titel. **Das Plakat folgt immer dem Werk der Felder**, nach derselben Güteregel wie
    /// auf der Karte — nie der Adresse, die Aufbau oder Zustellung aus dem Kartenspeicher an die Folie gelegt haben.
    func showingOneWork(
        visited: VisitedDetailTitle?, provider: HomeContent.ProviderStagePoster, isUnavailable: (String) -> Bool
    ) -> HomeContent.HeroSlide {
        var slide = self
        let poster = item.posterURLString
        slide.unassignedPosterURL = workID == nil && poster != provider.cover && poster != provider.fallback ? poster : nil
        if let other = visited?.otherWork(than: workID, hasForeignPoster: slide.unassignedPosterURL != nil) {
            let fields = HeroStageFields.showing(other, for: content, provider: providerValues)
            slide.adopt(fields)
            slide.unassignedPosterURL = nil
            slide.item.backdropURLString = fields.backdropURL
        }
        if let visited { slide.item = slide.item.withTitle(visited.title) }
        guard slide.workID != nil else { return slide }
        let ofWork = slide.workPosterURL.flatMap { isUnavailable($0) ? nil : $0 }
        let chosen = slide.tmdbMatchIsWeak ? provider.cover ?? ofWork : ofWork ?? provider.cover
        slide.item.posterURLString = chosen ?? provider.fallback
        slide.item.posterIsArtwork = chosen != nil && chosen == ofWork
        return slide
    }
}

extension [HomeContent.HeroSlide] {
    /// **Die Schreibstelle der Neuauswertung** (`HomeContent.reresolveHeroSlide`): die Folie mit der
    /// Auswertung oder `nil`. Die Zulassung wird hier gelesen, synchron unmittelbar vor dem Zusammensetzen — nach dem
    /// letzten `await` des Aufrufers. `nil` auch, wenn die Folie fehlt oder ihre Anbieterwerte nicht mehr die
    /// ausgewerteten sind.
    func resolvedReplacement(
        for id: String, fields: HeroStageFields, resolvedWith provider: HeroProviderValues, loadsBackdrops: Bool,
        isPermitted: () -> Bool
    ) -> (index: Int, slide: HomeContent.HeroSlide)? {
        guard isPermitted(), let index = firstIndex(where: { $0.id == id }), self[index].providerValues == provider
        else { return nil }
        var aktuell = self[index]
        let wechseltWerk = aktuell.workID != nil && aktuell.workID != fields.workID
        aktuell.item = aktuell.item.withTitle(fields.title)
        aktuell.adopt(fields)
        // Das Szenenbild des bisherigen Werks bleibt nicht unter einem anderen stehen (B-972).
        if loadsBackdrops, wechseltWerk { aktuell.item.backdropURLString = fields.backdropURL }
        // Ohne Szenenbild-Laden (Plakat-Regel) bleibt das Feld, wie es ist.
        if loadsBackdrops, let backdrop = fields.backdropURL, backdrop != aktuell.item.backdropURLString {
            aktuell.item = aktuell.item.withBackdrop(backdrop)
        }
        return (index, aktuell)
    }
}
