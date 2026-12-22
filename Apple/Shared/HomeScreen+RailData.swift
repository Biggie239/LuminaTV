import SwiftUI
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVDesignSystem
import IPTVSync

/// Fertige Home-Reihen als Snapshot (B-472 Phase 2): der `HomeContent`-Body liest NUR noch diesen
/// Wert, statt Weiterschauen-/Favoriten-Joins und Poster-Reads selbst im View-Body auszuführen.
/// Gefüllt vom Hintergrund-Task `rebuildRails` — dadurch laufen die Joins einmal pro echter
/// Datenänderung (nicht mehrfach pro Body-Durchlauf) und eine nachladende Poster-URL frischt
/// gezielt die betroffene Karte auf, ohne den ganzen Body über den `@Observable`-Store zu
/// invalidieren (Spike 2026-07-14, Befund A inkl. Verstärker 1).
struct HomeRailData {
    var heroSlides: [HomeContent.HeroSlide] = []
    var homeRails: [HomeRail] = []
    /// **B-780 PR 3** — „Diese Woche im Trend" (Filme/Serien), zwischen Bestand und Entdecken.
    /// `publishTopShelfStage` liest weiterhin NUR `discoverRails` (Negativliste: keine
    /// Top-Shelf-Einträge aus Trend-Reihen).
    var trendingRails: [HomeRail] = []
    var discoverRails: [HomeRail] = []

    /// Bestand-Rails zuerst (Weiterschauen/Favoriten), dann Trend, dann Entdecken — Position
    /// exakt „nach Weiterschauen/Favoriten, vor den übrigen Entdecken-Reihen" (Design-Entwurf).
    var allRails: [HomeRail] { homeRails + trendingRails + discoverRails }

    /// B-876 PR 7b: Die Lese-Epoche, unter der diese Reihen gebaut wurden. `nil` = noch nie gebaut;
    /// unter greifender Sperre zeigt die Ansicht sie dann nicht (`HomeContent.isRailDataPermitted`).
    var epoch: ContentLockEpoch?

    /// B-972: Woraus `heroSlides` entstand. Gleicher Wert heißt: Ein neuer Aufbau hätte keinen Anlass, die Folien zu wechseln.
    var stageKey: HomeContent.RailRebuildTaskID?

    /// B-918: Kannte der Aufbau dieser Reihen ein gültiges Entdecken-Ergebnis? Ein Aufbau, der vor
    /// dem ersten Abschluss startete oder dessen Sektionen unter der jetzigen Sperr-Epoche verworfen
    /// sind, kennt die Entdecken-Reihen noch nicht — leer heißt dann „noch nicht gebaut", nicht
    /// „Katalog leer". Die neutrale Fläche (`HomeRailData()`) trägt `false`.
    var reflectsCompletedDiscover = false

    /// B-908 P6-3c: Die gefalteten Favoriten für die Übersicht (ungedeckelt) samt der Erfassung, unter der sie entstanden;
    /// **nur in Betriebsart** (`nil` = der heutige Weg). Die Übersicht übernimmt sie nur bei gleicher frischer Erfassung.
    var favoriteOverview: FavoriteOverviewSnapshot?

    /// B-908 P6-7c-2b: Die Karten „nur entfernt“ der Reihe unter Erfassung und Epoche ihres Aufbaus (`HomeFavoriteGone.swift`).
    var favoriteGone: TitleFavoriteHeld<FavoriteOverviewStamp?, Set<String>>?

    /// B-918: Die Ableitung für `reflectsCompletedDiscover`, im selben synchronen Schritt gelesen wie
    /// `visibleDiscoverSections`. Der Abschluss-Zähler allein reicht nicht: Er bleibt nach dem
    /// Wieder-Sperren positiv, während die Sektionen bis zum neuen Lauf verworfen sind.
    static func reflectsCompletedDiscover(hasCompletedRun: Bool, isDiscoverDataPermitted: Bool) -> Bool {
        hasCompletedRun && isDiscoverDataPermitted
    }

    /// B-918: Der Leer-Hinweis steht nur über Reihen, die den Katalog wirklich abbilden. Vorher
    /// prüfte die Ansicht `discoverLoad.hasCompletedRun` — der wird sofort wahr, wenn Entdecken
    /// fertig ist, während `railData` noch vom Aufbau davor stammt. In dieser Lücke blitzte der
    /// Leerzustand beim Neuaufbau der Startseite unter Kopfleiste oder Bühne auf.
    var showsCatalogEmptyState: Bool {
        reflectsCompletedDiscover && heroSlides.isEmpty && allRails.isEmpty
    }
}

extension HomeContent {
    /// Änderungs-Signatur des Home-Datenflusses (B-472 Phase 2): aus den ROHEN `@Query`-Daten,
    /// dem Quellen-Anzeigenamen, der TMDB-Schlüsselgeneration und den bereits geladenen
    /// Entdecken-Sektionen. Löst BEWUSST keinen Kanal-Join aus (anders als die früheren
    /// computed-Pfade `artworkTaskID`/`homeRails`) — sonst liefe der teure Join erneut bei jeder
    /// `.task(id:)`-Auswertung im Body. `.task` baut `railData` nur neu, wenn sich hier etwas ändert.
    ///
    /// NICHT getrackt (bewusster Trade-off): reine Kanal-Metadaten-Änderungen
    /// (Name/Logo/Gruppe) OHNE strukturelle Änderung an Fortschritt/Favoriten/Entdecken — die
    /// stecken erst im Join-Ergebnis, nicht in den Roh-`@Query`-Zeilen, und wären nur über einen
    /// (teuren) Vor-Join erkennbar. Ein Katalog-Refresh ändert praktisch immer auch Struktur (neue/
    /// entfernte Zeilen bzw. Import-Zyklus) und löst darüber einen Rebuild aus; ein reiner
    /// In-Place-Rename bliebe bis zum nächsten Trigger kurz veraltet (selten, kosmetisch).
    struct HomeDataChangeID: Equatable {
        let progress: [String]
        let favorites: [String]
        let hiddenGroups: [String]
        let sources: [String]
        let discover: [String]
        let tmdbPolicyFingerprint: String
        /// B-512: getrennte Bühnen-Kategorie — ändert die Slides ohne Entdecken anzufassen.
        let heroGroupSelectionRevision: Int
        /// B-542: Hintergrund-Serien-Heal fertig — Favoriten-Rail neu joinen.
        let seriesHealRevision: Int
        /// B-786 Teil 2: Ein Schalter im Blatt „Startseite anpassen" muss die Reihen sofort neu
        /// bauen — ohne diesen Wert bliebe die Änderung bis zum nächsten anderen Auslöser liegen.
        let homeSectionVisibilityRevision: Int
        /// B-877: Ein- oder Ausblenden eines Inhaltsbereichs baut die Reihen sofort neu.
        let contentSectionVisibilityRevision: Int
        /// B-876 PR 7b: Eine neue Lese-Epoche (Wieder-Sperren, Entsperren, Import unter greifender
        /// Sperre) baut die Reihen neu. Ohne greifende Sperre konstant — kein zusätzlicher Aufbau.
        let lockEpoch: ContentLockEpoch
        /// B-908 P6-3c: Betriebsart der Titel-Listen samt Katalogzähler (`nil` ohne Betriebsart, dann kein zusätzlicher
        /// Aufbau). Ein Wechsel von Lese-Tor, Nutzerschalter oder Katalog baut die Reihen neu.
        let titleList: TitleListTrigger?
        /// B-908 P6-7c-2b: Schreib-Tor samt Generation; jeder Wechsel baut neu.
        let writeGate: TitleGroupingReleaseGate.Snapshot
        /// B-908 P6-7c-2b: **Auslöser = Erfassung:** die ganze Erfassung der Favoriten; jede Größe, die einen Aufbau verwirft, startet einen neuen.
        let favoritesKey: FavoriteOverviewStamp?
    }

    var homeDataChangeID: HomeDataChangeID {
        HomeDataChangeID(
            progress: watchProgressRows.map { row in
                let sid = row.sourceID?.uuidString ?? "-"
                let updated = row.updatedAt.timeIntervalSinceReferenceDate
                let flags = "\(row.finished ? 1 : 0)\(row.hiddenFromContinueWatching ? 1 : 0)"
                return "\(row.streamID)|\(row.kind.rawValue)|\(sid)|\(updated)|\(flags)"
            },
            favorites: favorites.map { favorite in
                let sid = favorite.sourceID?.uuidString ?? "-"
                let added = favorite.addedAt.timeIntervalSinceReferenceDate
                return "\(favorite.channelStreamID)|\(favorite.kindRawValue)|\(sid)|\(added)"
            },
            hiddenGroups: hiddenGroups.map { hidden in
                let sid = hidden.sourceID?.uuidString ?? "-"
                return "\(hidden.groupTitle ?? "-")|\(hidden.kind.rawValue)|\(sid)"
            },
            // Quellen-Anzeigename mit hinein: ein Rename ändert den Karten-Untertitel,
            // wäre über die reine ID aber unsichtbar geblieben.
            sources: sources.map { "\($0.id.uuidString)|\($0.displayName)" },
            discover: discoverSections.map { section in
                // B-528 Fall A: Sektions-Identität je Nutzlast — Kanäle wie bisher, Serien über
                // die Verzeichnis-`id` (`CachedSeriesSnapshot.id`).
                let identities: [String]
                switch section.payload {
                case .channels(let channels): identities = channels.map(cardIdentity)
                case .series(let seriesList): identities = seriesList.map(\.id)
                }
                return section.id + "#" + identities.joined(separator: ",")
            },
            // B-780 PR 3 (dieselbe Lehre wie B-709): Ohne die Schlüssel-Generation liefe der
            // Nachschlag bei ausbleibender Änderung nie neu an, sobald der zentrale TMDB-Schlüssel
            // Sekunden nach dem Start eintrifft. Sie ist der einzige Anreicherungs-Wert hier — die
            // Schalter, deren Umschalten früher einen Rebuild auslösen musste (B-596), sind entfallen.
            tmdbPolicyFingerprint: "\(tmdbKeyGeneration)",
            heroGroupSelectionRevision: heroGroupSelectionRevision,
            seriesHealRevision: seriesHealRevision,
            homeSectionVisibilityRevision: homeSectionVisibilityRevision,
            contentSectionVisibilityRevision: contentSectionVisibilityRevision,
            lockEpoch: currentLockEpoch,
            titleList: titleListTrigger,
            writeGate: homeWriteGate,
            favoritesKey: currentFavoriteOverviewStamp
        )
    }

    /// Baut `railData` neu (B-472 Phase 2). Ablauf:
    ///  1. Joins EINMAL ausführen (Weiterschauen/Favoriten) — die Ergebnisse leben lokal über die
    ///     gesamte Poster-Ladeschleife, kein erneuter Join pro Poster.
    ///  2. Rails/Hero-Slides mit den aktuell bekannten Postern zusammensetzen und sofort zeigen.
    ///  3. Fehlende Poster nachladen; jeder NEUE Treffer setzt `railData` gezielt neu zusammen —
    ///     der Body rendert dann eine einzelne aktualisierte Karte (billig), statt bei jeder
    ///     Poster-Ankunft komplett neu zu rechnen.
    /// Hintergrund-Wartung rund um das Serien-Verzeichnis — beides fire-and-forget, weil derselbe
    /// Voll-Scan den tvOS-Kaltstart schon einmal in den Watchdog laufen ließ (B-503/B-528).
    ///
    /// B-590: Die Migration der Alt-Favoriten (einzelne Folge → Serie) hängt hier mit dran. Der
    /// Koordinator wartet intern erst die Heilung ab: Ohne sie trägt `CachedChannel.seriesKey` auf
    /// Bestands-Installationen noch nichts, und die Migration liefe folgenlos.
    func scheduleSeriesMaintenance(sourceIDs: [UUID]) {
        let container = modelContext.container
        SeriesDirectoryHealCoordinator.shared.schedule(container: container, sourceIDs: sourceIDs)
        FavoriteEpisodeMigrationCoordinator.shared.schedule(container: container, sourceIDs: sourceIDs)
    }

    /// Verzeichnis-Heilung VOR dem Favoriten-Join (B-463) — ausgelagert
    /// aus `rebuildRails` (B-780 PR 3, SwiftLint `function_body_length`-Cap dort), reine
    /// Verschiebung, kein Verhaltensunterschied.
    ///
    /// `favoriteEntries` löst Serien-Identitäten synchron über eigene Punkt-Lookups auf; ohne den
    /// Anstoß blieben gesyncte Serienfavoriten auf Geräten mit Alt-Cache unsichtbar. NUR Quellen
    /// mit tatsächlichen Serienfavoriten (R5: kein Legacy-Voll-Scan, wenn es gar nichts
    /// aufzulösen gibt). Fehler sind unkritisch (Anzeige-Komfort).
    ///
    /// Auch Zeilen OHNE `seriesKey` zählen — genau die sind die
    /// Alt-Favoriten, die B-590 umschreiben will. Eine Quelle mit ausschließlich solchen wäre
    /// sonst nie dabei, und die Migration liefe erst beim Öffnen des Favoriten-Tabs. Der
    /// `.series`-Filter bleibt (kein Voll-Scan ohne Anlass, R5).
    ///
    /// Nicht awaiten — derselbe Voll-Scan killte den tvOS-Kaltstart (Watchdog). Koalesziert mit
    /// Entdecken über `SeriesDirectoryHealCoordinator`; Revision steckt in `homeDataChangeID` und
    /// triggert nach Abschluss einen zweiten `rebuildRails()`.
    private func scheduleSeriesMaintenanceIfNeeded() {
        let seriesFavoriteSources = Set(
            favorites.compactMap { $0.kind == .series ? $0.sourceID : nil }
        ).intersection(visibleSourceIDs)
        guard !seriesFavoriteSources.isEmpty else { return }
        scheduleSeriesMaintenance(sourceIDs: Array(seriesFavoriteSources))
    }

    /// Die ausgeblendeten Bereiche, synchron gelesen. `homeSectionVisibilityRevision` steht im
    /// Änderungs-Fingerabdruck, also baut ein Umschalten die Startseite neu auf.
    ///
    /// **B-877: die effektive Menge** — die gewählten Bereiche plus die, deren Art ausgeblendet ist
    /// (Filme aus nimmt Bühne, Beliebte Filme und Filme entdecken mit).
    var hiddenSections: Set<HomeSection> {
        ContentSectionVisibility.effectiveHomeSections(
            homeHidden: HomeSectionVisibility.hidden(), visible: ContentSectionVisibility.visible()
        )
    }

    /// **Ein Schnappschuss der sichtbaren Bestand-Einträge** (B-786 Teil 2).
    ///
    /// Ausgeblendetes wird gar nicht erst gebaut, nicht beim Rendern ausgelassen. Entscheidend ist,
    /// dass **beide** Verbraucher aus derselben Quelle lesen: der Reihenbau und das Plakat-Laden.
    /// Genau daran ist es beim ersten Anlauf auseinandergelaufen — die Reihen
    /// waren gefiltert, `loadArtwork` bekam aber weiterhin die vollen Listen und holte Bilder für
    /// Karten, die niemand sieht.
    ///
    /// **Entdecken steht nicht darin, hat aber seit B-797 seinen eigenen Riegel** — an zwei
    /// Stellen, und beide werden gebraucht: `loadDiscover` holt eine ausgeschaltete Art gar nicht
    /// erst, `visibleDiscoverSections` hält einen noch nicht ersetzten Schnappschuss sofort vom
    /// Bildschirm. Eine frühere Fassung dieses PRs hatte nur den Lade-Riegel und behauptete, der
    /// genüge; er wirkt aber erst nach dem asynchronen Lauf.
    struct VisibleHomeInputs {
        let continueEntries: [ContinueWatchingEntry]
        let favorites: [HomeFavoriteEntry]
        /// B-908 P6-3c: Dieselben Favoriten ohne den Bereichs-Filter der Startseite, für die Übersicht, samt ihrer Erfassung
        /// (`nil` ohne Betriebsart).
        let favoriteOverview: FavoriteOverviewSnapshot?
        /// B-908 P6-3c: Die Betriebsart der Titel-Listen, **einmal je Reihenbau** gelesen (`nil` = der heutige Weg).
        let titleMode: TitleListMode?
        /// B-908 P6-7c-2b: Die Kennungen der Karten „nur entfernt“ in `favorites`.
        let goneCardIDs: Set<String>
        /// B-874: Entdecken-Stand beim Start des Aufbaus — derselbe Schnappschuss wie die Sektionen.
        let discoverCompletedRuns: UInt64
    }

    func visibleHomeInputs(
        locks: ContentLockSnapshot, unresolvedEpisodeAllowed: ((ProgressKey) -> Bool)? = nil, gone: HomeFavoriteGone = .none
    ) -> VisibleHomeInputs {
        // Die Betriebsart wird **einmal je Reihenbau** gelesen und reist zu Weiterschauen und Favoriten (Plan §30.o F-15).
        let mode = TitleListMode.current
        let titleMode: TitleListMode? = mode.isGrouping ? mode : nil
        let continueEntries = continueWatchingEntries(
            from: continueCandidates(locks: locks), unresolvedEpisodeAllowed: unresolvedEpisodeAllowed,
            titles: titleMode.map { ContinueTitleMode(mode: $0, locks: locks) }
        )
        // Die Erfassung wird im selben synchronen Schritt gelesen wie die Faltung (kein `await` dazwischen).
        let stamp = favoriteOverviewStamp(mode: titleMode)
        let fold = favoriteFold(locks: locks, mode: titleMode, gone: gone)
        let folded = filteredByVisibleKinds(fold.entries)
        return VisibleHomeInputs(
            // Arten filtert `continueWatchingEntries` selbst, vor dem Deckel.
            continueEntries: HomeSectionVisibility.visibleEntries(continueEntries, for: .continueWatching),
            favorites: HomeSectionVisibility.visibleEntries(folded, for: .favorites),
            favoriteOverview: stamp.map { FavoriteOverviewSnapshot(entries: folded, stamp: $0) },
            titleMode: titleMode,
            goneCardIDs: Set(fold.goneEntries.map(favoriteCardID)),
            discoverCompletedRuns: discoverLoad.completedRuns
        )
    }

    /// B-876 PR 7b: Die sichtbaren Bestand-Einträge **unter einer Lese-Epoche**. Ohne greifende Sperre
    /// genau `visibleHomeInputs(locks:)` — keine zusätzliche Abfrage. Unter greifender Sperre legt der
    /// Aufbau dem Resolver die Folgen ohne erlaubte Katalogzeile vor (Urteil in dessen Klammer), merkt
    /// das Ergebnis für die Epoche (die Weiterschauen-Übersicht liest es) und baut erst dann.
    /// `nil`, wenn der Lauf währenddessen überholt wurde.
    func visibleHomeInputs(under run: RailBuildRun) async -> VisibleHomeInputs? {
        let epoch = run.epoch
        guard epoch.snapshot.isEnforcing else {
            // Entfernte Fassungen (nur bei offenem Schreib-Tor), gelesen vor der Faltung; kein `await` dazwischen.
            guard let gone = await readFavoriteGone(under: run) else { return nil }
            return visibleHomeInputs(locks: epoch.snapshot, gone: gone)
        }
        // Ist der Bereich ausgeblendet, verwirft `visibleEntries` ohnehin alles: Das Urteil über die Folgen
        // wird dann gar nicht erst gefällt (Reihenfolge „Bereich aus, dann nichts lesen").
        guard HomeSectionVisibility.isVisible(.continueWatching) else {
            return visibleHomeInputs(locks: epoch.snapshot, unresolvedEpisodeAllowed: { _ in false })
        }
        let prepared = continueCandidates(locks: epoch.snapshot)
        guard let allowed = await resolveContinueEpisodes(
            unresolvedEpisodeTargets(in: prepared), snapshot: epoch.snapshot
        ), isRailBuildCurrent(run) else { return nil }
        continueEpisodeVerdicts = ContinueEpisodeVerdicts(epoch: epoch, allowed: allowed)
        return visibleHomeInputs(
            locks: epoch.snapshot,
            unresolvedEpisodeAllowed: { continueEpisodeVerdicts.allows($0, under: epoch) }
        )
    }

    /// Trend-Reihen, sofern nicht beide ausgeblendet sind (B-786 Teil 2).
    ///
    /// Sind sie es, unterbleibt **der ganze Weg** — kein Dateilesen, kein Netzabruf, kein
    /// Vorwärmen der Auflösungen. Der Schalter spart Arbeit, nicht nur Anzeige. Die einzelne Wahl
    /// filtert danach `makeTrendingRails`.
    func makeVisibleTrendingRails(sourceID: UUID?, locks: ContentLockSnapshot) async -> [HomeRail] {
        guard HomeSectionVisibility.allowsTrending() else { return [] }
        return await makeTrendingRailsIfGated(sourceID: sourceID, locks: locks)
    }

    /// Bühnen-Slides, sofern die Bühne nicht ausgeblendet ist (B-786 Teil 2).
    /// Ausgeblendet bedeutet auch hier: gar nicht erst sammeln, keine Backdrops vorwärmen.
    func makeVisibleHeroSlides(
        build: HeroStageBuild, sourceIDs: [UUID], store: RailArtworkStore?, warmBackdrops: Bool,
        lookupBudget: HeroLookupBudget? = nil
    ) async -> [HeroSlide] {
        guard showsHeroStage(sourceID: sourceIDs.first, locks: build.epoch.snapshot) else { return [] }
        // B-882: Die Plakat-Bühne hat ihre eigenen zwei Durchgänge (Merkliste/Platte, dann Netz).
        let posterStage: PosterStageBuild? = usesPosterStage
            ? (warmBackdrops ? .networkPass(keeping: shownRailData.heroSlides) : .firstPass)
            : nil
        return await makeHeroSlides(
            build: build, sourceIDs: sourceIDs, store: store, warmBackdrops: warmBackdrops,
            posterStage: posterStage, lookupBudget: lookupBudget
        )
    }

    func rebuildRails() async {
        let store = ensureArtworkStore()
        // B-902 PR 4b (Plan 10.3): der Netzvorrat der Bühne für genau diesen Aufbau.
        let heroLookupBudget = HeroLookupBudget()
        scheduleSeriesMaintenanceIfNeeded()
        // B-876 PR 7b: Die Lese-Epoche dieses Aufbaus. Alles, was er veröffentlicht, trägt sie, und jede
        // Mutation von `railData` prüft sie (`isRailBuildCurrent`).
        // B-908 P6-7c-2b: Dazu die Erfassung der Favoriten, mit der er begann (`RailBuildRun`): Er schreibt nur, solange beide gelten.
        let run = RailBuildRun(epoch: currentLockEpoch, key: currentFavoriteOverviewStamp, stageKey: stageBuildKey)
        // EIN Schnappschuss für Reihenbau UND Hintergrundarbeit — siehe `visibleHomeInputs`.
        guard let sichtbar = await hydratedHomeInputs(under: run, store: store)
        else { return notifyProbeRebuilt(published: false, titleMode: nil) }
        let discover = visibleDiscoverSections
        // B-918: Ohne `await` dazwischen — dieselbe Momentaufnahme wie `discover`.
        let reflectsCompletedDiscover = HomeRailData.reflectsCompletedDiscover(
            hasCompletedRun: discoverLoad.hasCompletedRun, isDiscoverDataPermitted: isDiscoverDataPermitted
        )
        let discoverTargets = discoverArtworkTargets(from: discover)
        let heroSeed = heroSessionSeedStore.seed
        let sourceIDs = sources.map(\.id)
        let homeRails = makeHomeRails(
            continueEntries: sichtbar.continueEntries, favorites: sichtbar.favorites, store: store
        )
        let discoverRails = makeDiscoverRails(discover: discover, store: store)
        // B-780 PR 3: Durchgang 1 baut die Trend-Reihen NUR aus der gespeicherten Datei, nie aus
        // dem Netz (Plan „Wo das schiefgehen kann" Nr. 3) — ein fehlender/veralteter Stand stößt
        // hier lediglich einen Abruf im app-weiten Store an, blockiert diese Runde aber nicht.
        let trendingRails = await makeVisibleTrendingRails(sourceID: sourceIDs.first, locks: run.epoch.snapshot)

        // Pass 1: Cache-only — Rails sofort zeigen. Netz-Warm-up blockiert weder Rails noch Poster.
        let heroSlides = await makeVisibleHeroSlides(
            build: HeroStageBuild(seed: heroSeed, epoch: run.epoch), sourceIDs: sourceIDs, store: store,
            warmBackdrops: false
        )
        // Ein Riegel für BEIDE Awaits darüber (PR-#52-Klasse): ein Abbruch während des
        // Trend-Datei-Lesens ODER der Hero-Auswahl darf `railData` gleichermaßen nicht schreiben.
        // B-876 PR 7b: Dasselbe gilt für eine Epoche, die sich währenddessen geändert hat.
        guard await publish(HomeRailData(
            heroSlides: heroSlides, homeRails: homeRails, trendingRails: trendingRails,
            discoverRails: discoverRails, epoch: run.epoch, reflectsCompletedDiscover: reflectsCompletedDiscover,
            favoriteOverview: sichtbar.favoriteOverview, favoriteGone: sichtbar.favoriteGone(under: run.epoch)
        ), run: run, titleMode: sichtbar.titleMode) else { return }

        // Sofort nach dem Schreiben von `railData` starten (siehe unten bei `await trendingWarm`).
        async let trendingWarm: Void = warmTrendingResolutions(sourceID: sourceIDs.first)
        // B-840: Jahr, Genre und Beschreibung der Bühnen-Titel beim Anbieter — nebenläufig zur
        // Bilderkette, damit höchstens fünf Abrufe die Plakate der Reihen nicht aufhalten.
        async let heroProviderMeta: Void = loadHeroProviderMeta()

        guard await loadRailArtwork(
            sichtbar: sichtbar, discoverTargets: discoverTargets, store: store, run: run,
            heroLookupBudget: heroLookupBudget
        ) else { return }

        // B-780 PR 3: Der Abgleich lief zuerst hinter der Bilderkette — und die Trend-Reihen
        // erscheinen erst, wenn er fertig ist (`memoizedMatches`). Mit gesperrten Covern (viele
        // Nachschläge in `loadArtwork`) dauerte das Minuten. Er ist ein rein lokaler
        // Katalog-Scan und startet deshalb schon oben, nebenläufig zur Bilderkette. Ein Tipp vor
        // Abschluss wartet auf denselben Auftrag (Single-Flight im Store). Steigt dabei
        // `revision`, ersetzt der Neuaufbau diesen Lauf; der Scan selbst ist ein eigener Task des
        // Stores und überlebt das, der Folgelauf findet das Memo und erhöht `revision` nicht mehr.
        await trendingWarm

        // Pass 2: Kalter Cache — Fenster nachwärmen und Hero nachziehen, nachdem die Rails
        // bereits Poster nachladen konnten. Early-Stop im Warm-up, sobald genug Kandidaten da sind.
        let ranColdPass = needsColdHeroPass(slides: heroSlides, sourceID: sourceIDs.first, locks: run.epoch.snapshot)
        if ranColdPass {
            await warmColdHeroSlides(
                seed: heroSeed, sourceIDs: sourceIDs, store: store, run: run, lookupBudget: heroLookupBudget
            )
        }
        guard isRailBuildCurrent(run) else { return }
        // B-927: erst die Freigabe, auf iPhone/iPad danach die Film-Szenenbilder.
        await finishRailBuildThenLoadBackdrops(sichtbar: sichtbar, store: store, run: run)

        // B-840: Die Anbieterabrufe der Bühne warten ganz am Ende — „Startseite
        // steht" (`publishPreparedHomeIfComplete`) hängt damit nicht am Netz. Hat Durchgang 2 die
        // Slides ersetzt, füllt ein zweiter Lauf die neuen nach; für schon geholte Titel
        // antwortet er aus dem lokalen Speicher.
        await heroProviderMeta
        if ranColdPass, isRailBuildCurrent(run) {
            await loadHeroProviderMeta()
        }
        // B-902 PR 4b: Bilder- und Anbieterkette sind durch — jede Folie einmal durch dieselbe
        // Auswahl, damit später eingetroffene TMDB-Treffer auch bei voller Bühne ankommen.
        guard isRailBuildCurrent(run) else { return }
        await settleHeroStage(store: store, epoch: run.epoch)
        // B-747 PR 2: Die tvOS-Bühne bekommt genau den Stand, der jetzt auch auf dem
        // Bildschirm steht. Bewusst am ENDE und nicht nach Durchgang 1 — sonst schriebe ein
        // Lauf mit noch fehlenden Postern eine dünnere Bühne, als gleich sichtbar wird.
        // B-868: Hinter den Anbieterabrufen der Bühne, nicht davor — der Bühnenlauf kann jetzt
        // selbst Netz brauchen (fehlende Cover, ≤ 18 Abrufe) und darf diese Abrufe nicht aufhalten.
        await publishTopShelfStageThenPrefetch(run: run)
    }

    /// Der Schluss eines Aufbaus: erst die Top-Shelf-Bühne, dann (B-1000) die fehlenden Folgenlisten der
    /// Weiterschauen-Serien — bis zu zehn Anbieterabrufe nacheinander dürfen weder Freigabe, Quellenwechsel noch die
    /// Bühne aufhalten. Ausgelagert aus `rebuildRails` (Längengrenze).
    private func publishTopShelfStageThenPrefetch(run: RailBuildRun) async {
        guard isRailBuildCurrent(run) else { return }
        await publishTopShelfStage()
        guard isRailBuildCurrent(run) else { return }
        await prefetchContinueEpisodeLists(run: run)
    }

    /// Die Bilderkette eines Aufbaus (Poster, Szenenbilder, Folgenbilder, Vorwärmen) — ausgelagert aus
    /// `rebuildRails` (Längengrenze), Ablauf unverändert. `false`, wenn der Lauf überholt wurde
    /// (Abbruch oder andere Lese-Epoche): Dann endet der Aufbau.
    private func loadRailArtwork(
        sichtbar: VisibleHomeInputs, discoverTargets: DiscoverArtworkTargets, store: RailArtworkStore,
        run: RailBuildRun, heroLookupBudget: HeroLookupBudget
    ) async -> Bool {
        #if DEBUG
        // Nur Tests: hält den Aufbau nach dem ersten Durchgang an (`HomeRebuildProbe`).
        await HomeRebuildProbe.midRebuild(sceneID: sceneID)
        #endif
        // B-481: Rückwärts-Index einmal aus dem Snapshot. Szenenbilder der aktuellen Bühne
        // (≤6) vor dem Poster-Bulk — Above-the-fold, ohne 180er Warm-up.
        let posterIndex = buildPosterIndex(store: store)
        await loadHeroBackdrops(store: store, index: posterIndex, budget: heroLookupBudget)
        await probeSite("posters")
        guard isRailBuildCurrent(run) else { return false }
        probeWrote("posters")

        // Poster-Laden VOR dem kalten Hero-Warm-up (Runde nach #115):
        // Continue/Favoriten/Entdecken warten nicht auf bis zu drei Fenster à 60 Lookups.
        await loadArtwork(
            continueEntries: sichtbar.continueEntries, favorites: sichtbar.favorites,
            discoverTargets: discoverTargets, store: store, isCurrent: { isRailBuildCurrent(run) },
            onLookupEnded: { lookup in
                guard isRailBuildCurrent(run) else { return }
                if let key = lookup.newKey { applyResolvedPoster(key: key, store: store, index: posterIndex) }
                seriesLookupEnded(lookup.chain, store: store, index: posterIndex)
            }
        )
        guard isRailBuildCurrent(run) else { return false }
        applyCurrentCardValues(store: store, index: posterIndex)

        await loadContinueEpisodeArtwork()
        guard isRailBuildCurrent(run) else { return false }

        // Nur Apple TV: vor dem Vorladen, damit es die Szenenbilder der Weiterschauen-Karten
        // mitnimmt. iPhone/iPad laden sie erst nach der Freigabe (`finishRailBuildThenLoadBackdrops`),
        // sonst verzögerte eine offene Antwort den Quellenwechsel.
        #if os(tvOS)
        await loadContinueBackdrops(store: store)
        guard isRailBuildCurrent(run) else { return false }
        #endif

        // B-775: Jetzt stehen die Adressen aller Rail-Karten in `railData` — hier die
        // Bytes dazu holen. Bewusst VOR dem kalten Hero-Warm-up, aus demselben Grund wie der
        // Poster-Lauf darüber: Die Reihen sollen nicht auf bis zu drei Fenster à 60 Lookups
        // warten. Ohne diesen Schritt lädt eine nicht sichtbare Karte ihr Bild erst, wenn der
        // `LazyHStack` sie beim Schieben erzeugt.
        await preheatRailPosters()
        guard isRailBuildCurrent(run) else { return false }

        return true
    }

    /// iPhone/iPad (B-927): Szenenbilder der Weiterschauen-Karten NACH `finishRailBuild`, im
    /// selben abbrechbaren Aufbau (Abbruch- und Epochenriegel vor Zustellung und Vorwärmen). Danach nur die
    /// neuen Bilder vorwärmen — bereits geladene beantwortet der Bildspeicher ohne Netz. Apple TV lädt sie
    /// weiter vor der Freigabe (`loadRailArtwork`).
    private func finishRailBuildThenLoadBackdrops(
        sichtbar: VisibleHomeInputs, store: RailArtworkStore, run: RailBuildRun
    ) async {
        finishRailBuild(discoverRunsAtStart: sichtbar.discoverCompletedRuns)
        #if !os(tvOS)
        let delivered = await loadContinueBackdrops(store: store)
        guard delivered, isRailBuildCurrent(run) else { return }
        await preheatRailPosters()
        #endif
    }

    /// Durchgang 2 der Bühne: Fenster nachwärmen und die Slides nachziehen, wenn Durchgang 1 aus
    /// kaltem Cache zu wenige Kandidaten fand. Eigene Funktion seit B-775 Runde 2 — `rebuildRails`
    /// riss sonst die Längengrenze für Funktionsrümpfe; der Ablauf ist unverändert.
    private func warmColdHeroSlides(
        seed: UInt64, sourceIDs: [UUID], store: RailArtworkStore, run: RailBuildRun,
        lookupBudget: HeroLookupBudget
    ) async {
        let heroSlides = await makeVisibleHeroSlides(
            build: HeroStageBuild(seed: seed, epoch: run.epoch), sourceIDs: sourceIDs, store: store,
            warmBackdrops: true, lookupBudget: lookupBudget
        )
        guard isRailBuildCurrent(run) else { return }
        // Nur die Bühne ersetzen: Der Poster-Lauf hat seit Pass 1 einzelne Karten in `railData`
        // aktualisiert (B-544), und Reihen, Epoche und Herkunft (B-918) stammen aus Durchgang 1
        // desselben Aufbaus — der Riegel oben belegt, dass kein anderer Aufbau dazwischen schrieb.
        railData.heroSlides = keepingShownStage(heroSlides, run: run)
        #if DEBUG
        HomeRebuildProbe.secondPassPublished(sceneID: sceneID)
        #endif
        await loadHeroBackdrops(store: store, index: buildPosterIndex(store: store), budget: lookupBudget)
    }

    /// Reicht den app-weiten Anzeige-Speicher durch; die Rail-Logik nutzt ihn als Task-Identität.
    func ensureArtworkStore() -> RailArtworkStore {
        if let artworkStore { return artworkStore }
        let store = artworkLoaderProvider.sharedArtworkStore
        artworkStore = store
        return store
    }

    /// Das Ende eines Nachschlags: die Versuchskette der Karte und der Schlüssel, falls er etwas Neues brachte.
    struct PosterLookup: Sendable {
        let chain: [EnrichmentIdentity]
        let newKey: EnrichmentDisplayKey?
    }

    /// Poster für die sichtbaren Rail-Karten nachladen (B-472 Phase 2) — läuft im
    /// Hintergrund-Task `rebuildRails` über die BEREITS gejointen Einträge. Je NEUEM Treffer meldet
    /// `onLookupEnded` den Poster-Schlüssel (B-481: der Aufrufer aktualisiert darüber gezielt die
    /// betroffenen Karten); ohne neuen Treffer kommt das Ende des Nachschlags allein (B-972). Die Favoriten-Reihe lädt nur bis `favoritesRailLimit` (nur
    /// die sichtbare Reihe, nicht die vollständige „alle anzeigen"-Menge — deren Poster lädt die
    /// Übersicht separat). Cancellation-tolerant: ein ersetzter Alt-Lauf bricht vor der nächsten
    /// Ladung ab.
    func loadArtwork(
        continueEntries: [ContinueWatchingEntry],
        favorites: [HomeFavoriteEntry],
        discoverTargets: DiscoverArtworkTargets,
        store: RailArtworkStore,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        onLookupEnded: (PosterLookup) -> Void
    ) async {
        let jobs = posterJobs(
            continueEntries: continueEntries, favorites: favorites,
            discoverTargets: discoverTargets, store: store
        )
        // B-775: Fenster statt Schlange. Vorher lief je Karte ein `await` nach dem anderen — der
        // Bildschirm belegte damit EINEN der sechs Plätze, die der Lader seit B-714 anbietet, und
        // die Entdecken-Reihen standen am Ende der Reihe. Die Fenstergröße kommt aus dem Lader
        // selbst, damit hier keine zweite Kopie derselben Zahl entsteht.
        await BoundedArtworkRun.run(
            jobs,
            concurrency: CardArtworkLoader.defaultMaxConcurrentLookups,
            resolve: { [store] job -> PosterLookup? in
                let key = await Self.resolvedPosterKey(of: job, in: store, isCurrent: isCurrent)
                return Task.isCancelled ? nil : PosterLookup(chain: job, newKey: key)
            },
            onResult: onLookupEnded
        )
    }
}
