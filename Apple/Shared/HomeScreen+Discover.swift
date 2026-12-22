import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVMetadata
import IPTVSync

/// Entdecken-Daten für Start-Tab v2 (B-424):
/// je eine Poster-Reihe aus der GRÖSSTEN Filme- und Serien-Gruppe (vorberechnetes Gruppen-
/// Verzeichnis + indizierte Fenster-Abfrage, PR #51) — Home ist damit ab dem ersten Import
/// gefüllt, auch ohne Weiterschauen/Favoriten. Bewusst KEIN Live-Entdecken (User-Entscheid:
/// Live erscheint auf Home nur über die Favoriten-Rail). Der Hero-Slide-Aufbau selbst lebt seit
/// B-528 in `HomeScreen+HeroSlides.swift` (T-007-Muster, file_length-Cap dieser Datei); nur das
/// gemeinsame `HeroSlide`-Modell bleibt hier, weil auch die Entdecken-Sektion es referenziert.
extension HomeContent {
    /// **Der Inhalt einer Bühnen-Folie** (B-979 PR 2): ein Film, eine Xtream-Serie (Kanalzeile) oder eine M3U-Serie
    /// des Verzeichnisses (kein `CachedChannel`). Dieselben drei Fälle wie `CatalogHeroPickedTarget` im Katalog-Kopf.
    /// Die Kategorie-Bühne trägt nur `.movie`; Serien kommen aus den Favoriten.
    enum HeroContent {
        case movie(CachedChannel)
        case xtreamSeries(CachedChannel)
        case m3uSeries(CachedSeriesSnapshot)
    }

    /// Slide der Hero-Slideshow. `content` trägt das Routing (Play/Info-Aktionen), `item` das
    /// fertige Anzeige-`CatalogItem`. Seit B-472 Phase 2 wird `item` im Hintergrund-Task
    /// (`rebuildRails`) gebaut und in `railData` gelegt — nachgeladenes Artwork fließt über den
    /// gezielten `railData`-Neuaufbau ein, NICHT mehr über einen `@Observable`-Read im View-Body.
    struct HeroSlide: Identifiable {
        let id: String
        let content: HeroContent
        /// `var` (B-481): der gezielte Poster-Refresh ersetzt nur `item` in-place.
        var item: CatalogItem
        /// B-533 ①: Bühnen-Kategorie (tvOS-Handoff 8a, Badge „BÜHNE · <Kategorie>") — dieselbe
        /// B-512-Gruppenwahl, die die Slides bespielt (`resolution.selected?.groupTitle` in
        /// `makeHeroSlides`). iOS/iPadOS lesen das Feld nicht (dort bleibt `HeroBannerView` unverändert).
        var stageGroupTitle: String?
        /// B-533 ①: vorformatierter TMDB-Bewertungstext für die Bühnen-Meta-Zeile — aus dem BEREITS
        /// beim Bühnenbau gecachten Enrichment-Read (`buildHeroSlides`), kein zusätzlicher
        /// Netz-Request. `nil` ohne Cache-Treffer (die Meta-Zeile lässt den Chip dann einfach weg).
        var ratingText: String?
        /// B-594: Genre und Kurzbeschreibung für die tvOS-Vollbild-Bühne — aus DEMSELBEN bereits
        /// gecachten Enrichment-Read wie `ratingText`, kein zusätzlicher Cache- oder Netzzugriff.
        /// `nil` ohne Treffer; die Bühne lässt die Zeile dann geräuschlos weg. iOS/iPadOS lesen
        /// die Felder nicht.
        var genreText: String?
        var overviewText: String?
        /// B-597: Jahr der Meta-Zeile — NICHT aus `CatalogItem.year`, das dessen
        /// geteilter Bauer für alle Wege fest leer lässt (die tvOS-Bühne las es von dort und
        /// zeigte deshalb seit B-594 nie eines). Quelle und Policy wie bei `ratingText`.
        var yearText: String?
        /// B-974: die übrigen Angaben des Infoblocks auf iPhone und iPad; der Apple TV liest sie nicht.
        var runtimeMinutes: Int?
        var ageRatingText: String?
        var ratingOrigin: TMDBCardRules.RatingOrigin?
        var externalRatings: ExternalRatings?
        var externalRatingsGeneration: Int?
        /// B-902 PR 4b: Was der Anbieter beisteuert — beim Aufbau bekannt oder später
        /// nachgeladen (B-840). Jede Auswertung (`HomeContent.reresolveHeroSlide`) liest von hier.
        var providerValues = HeroProviderValues()
        /// Stammen die TMDB-Felder aus einer schwachen Zuordnung? Dann lohnt der Anbieterabruf auch bei
        /// vollen Feldern — seine Werte gehen vor (Plan 5.2).
        var tmdbMatchIsWeak = false
        /// B-972: das Werk der TMDB-Felder und sein Plakat (`HeroStageFields`).
        var workID: Int?
        var workPosterURL: String?
        /// Das gezeigte Plakat kommt von TMDB, bevor die Felder der Folie ein Werk haben: Wessen Plakat es ist, steht nicht
        /// fest. Gesetzt beim Zeichnen (`showingOneWork`).
        var unassignedPosterURL: String?
        /// B-979: Woraus die Bühne diese Folie genommen hat. Der Plakat-Durchgang 2 behält nur Folien derselben
        /// Quelle (`keeping`) — nie eine gemischte Bühne.
        var stageSource: HeroStageSource = .category
        /// B-882/B-979: Hat der Aufbau der Plakat-Bühne, aus dem diese Folie stammt, die Mindestbreite gelockert (kein
        /// Plakat erreichte 400 px)? **Die Bildentscheidung reist mit den Folien**: Sie wird nur mit
        /// ihnen veröffentlicht — hinter demselben Lauf-Riegel —, ein überholter Aufbau kann sie nie überschreiben.
        var posterStageRelaxed = false

        /// Die Kanalzeile der Folie — bei Film und Xtream-Serie; `nil` bei einer M3U-Serie (sie hat keine).
        var channel: CachedChannel? { content.channel }

        /// **Übernimmt eine Auswertung** — die eine Abbildung für Aufbau und Nachtrag. Titel und Bild setzt der
        /// Aufrufer, weil sie am `item` hängen.
        mutating func adopt(_ fields: HeroStageFields) {
            ratingText = fields.ratingText
            genreText = fields.genreText
            overviewText = fields.overviewText
            yearText = fields.yearText
            runtimeMinutes = fields.runtimeMinutes
            ageRatingText = fields.ageRatingText
            ratingOrigin = fields.ratingOrigin
            externalRatings = fields.externalRatings
            externalRatingsGeneration = fields.externalRatingsGeneration
            tmdbMatchIsWeak = fields.isWeakMatch
            workID = fields.workID
            workPosterURL = fields.workPosterURL
        }
    }

    /// Roh-Nutzlast einer Entdecken-Sektion (B-528 Fall A): VOD bleibt kanalbasiert (rohe
    /// Filme-Kanäle SIND bereits die richtige Anzeige-Einheit — ein Film hat keine Episoden).
    /// Serien führen dagegen das zusammengeführte Verzeichnis (`cache.series`, dasselbe wie das
    /// Serien-Grid) statt roher `.series`-Episoden-Kanäle — sonst zeigt die Rail mehrere Karten
    /// derselben Serie (Root Cause des Bugs: die Rail baute bisher aus Episoden statt aus dem
    /// deduplizierten Verzeichnis).
    enum DiscoverPayload {
        case channels([CachedChannel])
        case series([CachedSeriesSnapshot])
    }

    /// Entdecken-Sektion hält nur die ROHE Nutzlast: die `HomeCard`s entstehen
    /// erst beim Rendern (`discoverRails`), damit nachgeladenes TMDB-Artwork reaktiv einfließt —
    /// ein beim Laden eingefrorenes `CatalogItem` bliebe für immer Gradient-only.
    /// `sourceID`/`groupTitle`/`kind` (B-442/B-443): Gruppen-Identität der Sektion (aus `top` in
    /// `loadDiscoverSection`) — trägt den Überschrift-Tap zu `DiscoverGroupTarget`, damit er exakt
    /// wie `CatalogGridScreen.groupDestination` zum selben Gruppen-Grid navigiert.
    struct DiscoverSection: Identifiable {
        let id: String
        let label: String
        let payload: DiscoverPayload
        let sourceID: UUID
        let groupTitle: String?
        let kind: ChannelKind
    }

    /// Lädt neu, wenn sich die sichtbaren Quellen ändern oder ein Import endet
    /// (Muster `LiveListScreen`); Favoriten/Fortschritt beeinflussen NUR die Slide-Mischung —
    /// die läuft über die synchron berechneten Joins beim Rendern.
    struct DiscoverTaskID: Equatable {
        let sourceIDs: [UUID]
        /// B-426: Quellen- oder Import-Änderungen sind nicht die einzigen Gründe, die im
        /// lokalen Entdecken-State gehaltenen Gruppen neu zu laden. IDs statt @Model-Instanzen
        /// halten den Task-Schlüssel Sendable/Equatable und stabil sortiert.
        let hiddenGroupIDs: [UUID]
        /// Die atomaren Source-Felder sind zugleich der Task-Fingerabdruck: Auch ein CloudKit-
        /// Import ohne lokale Bedienhandlung baut die Entdecken-Reihen neu.
        let vodSelectionData: Data?
        let seriesSelectionData: Data?
        let importPresented: Bool
        /// Steigt, wenn der Hintergrund-Serien-Heal fertig ist — Entdecken-Rail nachziehen.
        let seriesHealRevision: Int
        /// B-797: Steigt bei jedem Umlegen eines Startseiten-Schalters.
        ///
        /// **Ohne dieses Feld wäre der neue Schalter wirkungslos, bis zufällig etwas anderes
        /// passiert.** Die Entdecken-Reihen stammen aus `discoverSections`, und dieser Zustand
        /// wird nur von diesem Task geschrieben — ein Neuaufbau der Reihen allein liest ihn bloß
        /// erneut. Der Riegel in `loadDiscover` greift also erst, wenn dieser Lauf noch einmal
        /// startet.
        let sectionVisibilityRevision: Int
        /// B-877: Dasselbe für das Aus-/Einblenden eines Inhaltsbereichs (Filme, Serien).
        let contentSectionVisibilityRevision: Int
        /// B-876 PR 7b: Eine neue Lese-Epoche (Sperrstand, Katalog-Zähler) lädt Entdecken neu. Ohne
        /// greifende Sperre konstant — der Lauf startet dort nicht zusätzlich.
        let lockEpoch: ContentLockEpoch
    }

    static let discoverWindowSize = 20
    static let heroSlideLimit = 6

    /// B-528 Fall A: gebündelte Entdecken-Ziele für den Poster-Nachlauf (`loadArtwork` in
    /// `HomeScreen+RailData.swift`) — EIN Parameter statt zwei getrennter Arrays (SwiftLint
    /// `function_parameter_count`). Die Serien-Sektion trägt Verzeichnis-Snapshots statt Kanälen.
    struct DiscoverArtworkTargets {
        let channels: [CachedChannel]
        let series: [CachedSeriesSnapshot]
    }

    /// Trennt die (bereits sichtbar gefilterten) Entdecken-Sektionen nach Nutzlast-Art.
    func discoverArtworkTargets(from discover: [DiscoverSection]) -> DiscoverArtworkTargets {
        let channels = discover.flatMap { section -> [CachedChannel] in
            guard case .channels(let channels) = section.payload else { return [] }
            return channels
        }
        let series = discover.flatMap { section -> [CachedSeriesSnapshot] in
            guard case .series(let seriesList) = section.payload else { return [] }
            return seriesList
        }
        return DiscoverArtworkTargets(channels: channels, series: series)
    }

    // MARK: - Laden

    /// - Returns: `true` nach geschriebenen Sektionen; `false` nach Abbruch (Stand unverändert —
    ///   der Rail-Neuaufbau darf darauf nicht anspringen).
    func loadDiscover() async -> Bool {
        let sourceIDs = sources.map(\.id)
        // B-876 PR 7b: Die Lese-Epoche dieses Laufs. Die Sektionen tragen sie, und geschrieben wird nur,
        // solange sie unverändert gilt.
        let epoch = currentLockEpoch
        guard isRailBuildCurrent(epoch) else { return false }
        guard !sourceIDs.isEmpty else {
            discoverSections = []  // Leere Quelle (B-720): vollwertiges Ergebnis, kein Abbruch.
            discoverSectionsEpoch = epoch
            hasLiveContent = false
            return true
        }
        let reads = LockedCatalogReads(
            cache: ChannelCacheRepository.make(modelContainer: modelContext.container), epoch: epoch
        )
        // Serien-Heal vom Launch-Hot-Path trennen (tvOS-Watchdog): nur planen, nicht awaiten.
        SeriesDirectoryHealCoordinator.shared.schedule(
            container: modelContext.container, sourceIDs: sourceIDs
        )
        var sections: [DiscoverSection] = []
        // B-797: Ausgeblendet heißt **gar nicht erst laden**, nicht „beim Zeichnen auslassen" —
        // dieselbe Zusage wie bei Bühne und Trend-Reihen. Der Schalter spart damit das
        // Gruppen-Verzeichnis und alle Fenster-Reads dieser Art; und weil `discoverSections` auch
        // der Plakat-Nachlauf liest (`discoverArtworkTargets`), hält dieser eine Riegel beide
        // Verbraucher zusammen. Genau daran war es bei den Bestand-Reihen schon einmal
        // auseinandergelaufen.
        //
        // Die Auswahl selbst steht in `DiscoverLoadPlan`, weil sie hier nicht prüfbar wäre:
        // Diese Funktion hängt an einer View mit Umgebung und
        // Datenbank-Kontext, der Plan an nichts.
        for kind in DiscoverLoadPlan.kindsToLoad() {
            sections += await loadDiscoverSections(kind: kind, sourceIDs: sourceIDs, reads: reads)
        }
        // Live-Probe für den Leer-Hinweis: billige Verzeichnis-Abfrage —
        // unterscheidet „Katalog wirklich leer" von „reine Live-Playlist ohne Rails".
        let liveGroups = (try? await reads.cache.groups(sourceIDs: sourceIDs, kind: .live, locks: reads.scope)) ?? []
        // Cancellation-Guard NACH den awaits, VOR der Zuweisung (PR-#52-Klasse): ein von
        // SwiftUI gecancelter Alt-Lauf darf den frischen nicht überschreiben. B-876 PR 7b: Dasselbe für
        // eine Epoche, die sich währenddessen geändert hat.
        guard isRailBuildCurrent(epoch) else { return false }
        discoverSections = sections
        discoverSectionsEpoch = epoch
        hasLiveContent = !liveGroups.isEmpty
        return true
    }

    /// Alle gewählten Kategorien eines Kinds als je eigene Sektion, in Auswahlreihenfolge (B-786).
    ///
    /// **Das Gruppen-Verzeichnis wird genau einmal je Kind gelesen**, nicht einmal je Kategorie.
    /// `cache.groups` zieht einen Heilungspfad nach sich und läuft bei jedem Rebuild-Auslöser
    /// erneut — während der Wiedergabe alle zehn Sekunden. Ein Read je Kategorie wäre dort die
    /// teuerste denkbare Stelle.
    ///
    /// Leer, wenn das Kind keine Gruppen hat oder die Liste bewusst leer ist.
    private func loadDiscoverSections(
        kind: ChannelKind, sourceIDs: [UUID], reads: LockedCatalogReads
    ) async -> [DiscoverSection] {
        guard let sourceID = sourceIDs.first else { return [] }
        // B-876 PR 7b: Die Kategorien kommen mit dem Sperrstand. Eine gesperrte gewählte Kategorie fehlt
        // darin und fällt auf die Anzeige-Ersatzregel zurück; **geschrieben wird dabei nichts** — die
        // gespeicherte Wahl bleibt unberührt (diese Funktion schreibt nie).
        let summaries = (try? await reads.cache.groups(sourceIDs: sourceIDs, kind: kind, locks: reads.scope)) ?? []
        let legacy = DiscoverGroupSelectionStore.storedList(sourceID: sourceID, kind: kind)
        let selectionRepository = DiscoverGroupSelectionRepository.make(
            modelContainer: modelContext.container
        )
        let stored = (try? await selectionRepository.storedList(
            sourceID: sourceID, kind: kind, legacy: legacy
        )) ?? legacy
        let selectedGroups = DiscoverGroupSelectionResolver.resolveList(
            available: summaries,
            stored: stored
        )
        guard !selectedGroups.isEmpty else { return [] }
        // Automatisch ermittelte Ersatzwerte bleiben reine Anzeige-Fallbacks. Nur eine bewusste
        // Nutzeränderung darf das synchronisierte Feld anlegen; ein noch unterwegs befindlicher
        // Cloud-Wert kann so nie von lokalem Altbestand verdrängt werden.
        guard !Task.isCancelled else { return [] }

        // Nutzerwunsch 2026-12-15: Überschriften ohne führende Sprachmarke, außer zwei gewählte
        // Kategorien würden dadurch gleich heißen (dann bleibt die Marke).
        let shownNames = CategoryLanguageTagger.displayNames(
            strippingLeadingMarkersFrom: selectedGroups.map { $0.groupTitle ?? "" }
        )
        var sections: [DiscoverSection] = []
        for (selected, shownName) in zip(selectedGroups, shownNames) {
            // Nach einem Abbruch nicht weiterschleifen: Das Ergebnis verwirft `loadDiscover`
            // ohnehin, aber jede weitere Kategorie kostete noch einmal Fenster-Reads.
            guard !Task.isCancelled else { return [] }
            guard let section = await loadDiscoverSection(
                selected: selected, shownName: shownName, kind: kind, reads: reads
            ) else { continue }
            sections.append(section)
        }
        return sections
    }

    /// Eine Kategorie → erstes Fenster als Sektion. `nil`, wenn die Kategorie nichts Sichtbares
    /// beisteuert (nur Promo-Titel, veraltetes Serien-Verzeichnis) oder der Lauf abgebrochen wird.
    ///
    /// Ein Abbruch mittendrin ist damit **kein Teilergebnis**: Der Aufrufer sammelt zwar weiter,
    /// aber `loadDiscover` schreibt seinen Stand nur hinter dem `Task.isCancelled`-Riegel — ein
    /// Lauf, der bei Kategorie drei von sechs stirbt, veröffentlicht nichts.
    private func loadDiscoverSection(
        selected: ChannelGroupSummary, shownName: String, kind: ChannelKind, reads: LockedCatalogReads
    ) async -> DiscoverSection? {
        // B-513: führende Promo-Fenster überspringen, bis sichtbare
        // Karten da sind — sonst verschwindet die Rail trotz echter Titel weiter hinten.
        // B-528 Fall A: NUR M3U-Serien führen das zusammengeführte Verzeichnis (eine Karte je
        // SERIE), nicht die rohen `.series`-Episoden-Kanäle — sonst zeigt die Rail mehrere Karten
        // derselben Serie. Xtream-/Stalker-Serien sind bereits eine Zeile pro
        // Serie und legen KEINE Verzeichnis-Zeilen an (`xtreamSeriesWithoutSeriesKeyStayPerRow`) —
        // `cache.series` liefert dort leer. Sie bleiben deshalb wie alle Filme beim Kanal-Pfad,
        // sonst verschwände die „Serien entdecken"-Rail für Xtream. Spiegelt exakt die Verzweigung
        // des Serien-Tabs (`CatalogGridScreen.groupDestination`: `sourceKind == .m3uURL`).
        let payload: DiscoverPayload
        if kind == .series, sourceKind(for: selected.sourceID) == .m3uURL {
            let seriesList = await collectVisibleDiscoverSeries(selected: selected, reads: reads)
            guard !Task.isCancelled, !seriesList.isEmpty else { return nil }
            payload = .series(seriesList)
        } else {
            let channels = await collectVisibleDiscoverChannels(
                selected: selected, kind: kind, reads: reads
            )
            guard !Task.isCancelled, !channels.isEmpty else { return nil }
            payload = .channels(channels)
        }

        // `shownName` ist der Name ohne führende Sprachmarke („DE | Action“ → „Action“), nur für die
        // Anzeige; `selected.groupTitle` bleibt der Schlüssel der Übersicht.
        let groupName = selected.groupTitle == nil ? String(localized: "Ohne Gruppe") : shownName
        let label = kind == .series
            ? String(localized: "Serien entdecken · \(String(groupName))")
            : String(localized: "Filme entdecken · \(String(groupName))")
        return DiscoverSection(
            id: DiscoverSectionIdentity.sectionID(kind: kind, groupTitle: selected.groupTitle),
            label: label, payload: payload,
            sourceID: selected.sourceID, groupTitle: selected.groupTitle, kind: kind
        )
    }

    /// Render-seitige Sichtbarkeits-Filterung: nach einem
    /// Quellen-Löschen bleiben die alten Sektionen im State, bis `loadDiscover()` durch ist —
    /// Kanäle unsichtbarer Quellen dürfen solange weder rendern noch tappbar sein (Muster
    /// Favoriten/Weiterschauen: Sichtbarkeit beim Rendern prüfen, nicht nur beim Laden).
    /// Gelöschte Cache-Zeilen fallen mit (`sourceID` einer gelöschten @Model-Zeile liest `nil`).
    /// Nicht `private` (SE-0169): `rebuildRails` in `HomeScreen+RailData.swift` liest es.
    ///
    /// **B-797: Der Schalter gehört aus demselben Grund hierher.**
    /// Zwischen dem Umlegen und dem Zurückschreiben von `loadDiscover()` liegt mindestens eine
    /// Verzeichnis-Abfrage — bei einem großen Katalog spürbar. Ohne diesen Riegel bliebe die
    /// gerade abgeschaltete Reihe solange stehen, ihre Karten wären antippbar, und
    /// `publishTopShelfStage` (das `discoverRails` liest) veröffentlichte sie weiter. Der
    /// Lade-Riegel in `loadDiscover` bleibt trotzdem nötig: Er spart die Arbeit, dieser hier
    /// macht die Zusage sofort wahr.
    var visibleDiscoverSections: [DiscoverSection] {
        // B-876 PR 7b: Sektionen nur unter der Epoche, für die sie gelesen wurden — beim Wieder-Sperren
        // und nach einem Import unter greifender Sperre sofort leer, vor dem Neuladen.
        guard isDiscoverDataPermitted else { return [] }
        return discoverSections.compactMap { section in
            guard DiscoverLoadPlan.shows(kind: section.kind) else { return nil }
            switch section.payload {
            case .channels(let channels):
                let visible = channels.filter { channel in
                    channel.sourceID.map(visibleSourceIDs.contains) ?? false
                }
                guard !visible.isEmpty else { return nil }
                return DiscoverSection(
                    id: section.id, label: section.label, payload: .channels(visible),
                    sourceID: section.sourceID, groupTitle: section.groupTitle, kind: section.kind
                )
            case .series(let seriesList):
                let visible = seriesList.filter { series in
                    series.sourceID.map(visibleSourceIDs.contains) ?? false
                }
                guard !visible.isEmpty else { return nil }
                return DiscoverSection(
                    id: section.id, label: section.label, payload: .series(visible),
                    sourceID: section.sourceID, groupTitle: section.groupTitle, kind: section.kind
                )
            }
        }
    }

    /// Rails aus den (bereits sichtbar gefilterten) Sektionen — seit B-472 Phase 2 im
    /// Hintergrund-Task (`rebuildRails`) gebaut statt als computed Property im Body; `store`
    /// explizit, damit der Poster-Read nicht im View-Body landet.
    func makeDiscoverRails(discover: [DiscoverSection], store: RailArtworkStore?) -> [HomeRail] {
        discover.map { section in
            HomeRail(
                id: section.id, label: section.label,
                cards: discoverCards(for: section, store: store),
                header: .discoverGroup(DiscoverGroupTarget(
                    sourceID: section.sourceID, groupTitle: section.groupTitle, kind: section.kind
                ))
            )
        }
    }

    /// Karten je Sektions-Nutzlast (B-528 Fall A): VOD bleibt kanalbasiert; Serien nutzen exakt
    /// das `.series`-Karten-/Routing-Muster des Serien-Favoriten-Pfads (`HomeScreen+Favorites
    /// .swift`, B-463) — `HomeCardTarget.series` führt über `select(_:)` → `openSeriesDetail`
    /// zum Serien-Detail (Verzeichnis-Snapshot), genau wie ein Tap im Serien-Grid
    /// (`SeriesGroupGridScreen`).
    private func discoverCards(for section: DiscoverSection, store: RailArtworkStore?) -> [HomeCard] {
        switch section.payload {
        case .channels(let channels):
            return channels.map { channel in
                HomeCard(
                    id: cardIdentity(channel), target: .channel(channel),
                    item: catalogItem(for: channel, store: store),
                    ratingText: store?.ratingText(for: channel) ?? channel.providerRatingText
                )
            }
        case .series(let seriesList):
            return seriesList.map { series in
                HomeCard(
                    id: "discover-series|\(series.id)", target: .series(series),
                    item: seriesCatalogItem(
                        for: series, store: store, hidesEpisodeStill: hidesEpisodeStill(of: series, store: store)
                    ),
                    ratingText: store?.ratingText(seriesTitle: series.displayTitle)
                )
            }
        }
    }

    /// Füllt die Entdecken-Rail über ggf. mehrere Cache-Fenster, bis genug sichtbare Titel
    /// da sind oder der Bestand zu Ende ist.
    private func collectVisibleDiscoverChannels(
        selected: ChannelGroupSummary,
        kind: ChannelKind,
        reads: LockedCatalogReads
    ) async -> [CachedChannel] {
        var channels: [CachedChannel] = []
        var seenIdentities = Set<String>()
        var offset = 0
        // Bis genug sichtbare Titel oder Cache-EOF — kein künstliches Fenster-Limit.
        while channels.count < Self.discoverWindowSize {
            let snapshots = (try? await reads.cache.channels(
                sourceID: selected.sourceID, kind: kind, groupTitle: selected.groupTitle,
                limit: Self.discoverWindowSize, offset: offset, sort: .discoverRail, locks: reads.locks
            )) ?? []
            guard !Task.isCancelled else { return [] }
            if snapshots.isEmpty { break }
            offset += snapshots.count

            let page = materializeWindowChannels(
                snapshots: snapshots,
                sourceID: selected.sourceID,
                kind: kind,
                preferredGroupTitle: selected.groupTitle,
                locks: reads.locks
            )
            for channel in page {
                guard seenIdentities.insert(cardIdentity(channel)).inserted else { continue }
                channels.append(channel)
                if channels.count >= Self.discoverWindowSize { break }
            }
            if snapshots.count < Self.discoverWindowSize { break }
        }
        return channels
    }

    /// Füllt die Serien-Entdecken-Rail über ggf. mehrere Verzeichnis-Fenster (B-528 Fall A,
    /// Muster `collectVisibleDiscoverChannels`): liest das zusammengeführte Serien-Verzeichnis
    /// (`cache.series`, dasselbe wie `SeriesGroupGridScreen`) statt roher `.series`-Episoden —
    /// eine Karte je SERIE. Promo-Titel (B-513) fallen über den Serien-`displayTitle` genauso
    /// raus wie im Kanal-Pfad (`ChannelTitleFilter.isVisibleChannelTitle`).
    private func collectVisibleDiscoverSeries(
        selected: ChannelGroupSummary,
        reads: LockedCatalogReads
    ) async -> [CachedSeriesSnapshot] {
        let cache = reads.cache
        // Veraltetes Verzeichnis nicht roh zeigen (eine Karte je Episode) — Heal läuft im
        // Hintergrund (`SeriesDirectoryHealCoordinator`); nach Revision-Bump lädt Entdecken neu.
        if (try? await cache.needsSeriesDirectoryHeal(sourceID: selected.sourceID)) == true {
            return []
        }
        var seriesList: [CachedSeriesSnapshot] = []
        var seenIdentities = Set<String>()
        var offset = 0
        // Bis genug sichtbare Titel oder Verzeichnis-EOF — kein künstliches Fenster-Limit
        // (Muster `collectVisibleDiscoverChannels`).
        while seriesList.count < Self.discoverWindowSize {
            let page = (try? await cache.series(
                sourceID: selected.sourceID, groupTitle: selected.groupTitle,
                limit: Self.discoverWindowSize, offset: offset, sort: .discoverRail, locks: reads.locks
            )) ?? []
            guard !Task.isCancelled else { return [] }
            if page.isEmpty { break }
            offset += page.count

            for series in page {
                guard ChannelTitleFilter.isVisibleChannelTitle(series.displayTitle) else { continue }
                guard seenIdentities.insert(series.id).inserted else { continue }
                seriesList.append(series)
                if seriesList.count >= Self.discoverWindowSize { break }
            }
            if page.count < Self.discoverWindowSize { break }
        }
        return seriesList
    }

    /// Snapshot-Fenster → `@Model`-Kanäle (gleiches Muster wie `loadDiscoverSection`). Nicht
    /// `private` (SE-0169): `collectHeroBackdropCandidates` (`HomeScreen+HeroSlides.swift`)
    /// nutzt denselben Fenster-Materialisierungs-Helfer. Ein Treffer MUSS zur angefragten Gruppe
    /// gehören: Xtream kann denselben Stream in mehreren Kategorien führen. Ein Fallback auf die
    /// erste gleichnamige Stream-Zeile würde dann die gewählte Start-Bühne mit einer fremden
    /// Kategorie befüllen (B-548).
    func materializeWindowChannels(
        snapshots: [CachedChannelSnapshot],
        sourceID: UUID,
        kind: ChannelKind,
        preferredGroupTitle: String?,
        locks: ContentLockSnapshot
    ) -> [CachedChannel] {
        // B-876 PR 7b: Die Zeilen werden unter dem Sperrstand neu aufgelöst (Urteil in der Klammer);
        // eine gesperrte Zeile fehlt, ein Lesefehler lässt alle aus.
        let matchesByStreamID = Dictionary(
            grouping: (try? CachedChannelLookup.channels(
                in: modelContext, streamIDs: snapshots.map(\.streamID),
                sourceID: sourceID, kind: kind, locks: locks
            )) ?? [],
            by: \.streamID
        )
        var seenIdentities = Set<String>()
        var channels: [CachedChannel] = []
        for snapshot in snapshots {
            guard ChannelTitleFilter.isVisibleChannelTitle(snapshot.name) else { continue }
            guard let matches = matchesByStreamID[snapshot.streamID],
                  let channel = matches.first(where: {
                      groupTitlesMatch($0.groupTitle, preferredGroupTitle)
                  })
            else { continue }
            guard ChannelTitleFilter.isVisibleChannelTitle(channel.name) else { continue }
            guard seenIdentities.insert(cardIdentity(channel)).inserted else { continue }
            channels.append(channel)
        }
        return channels
    }

    /// Das Gruppen-Verzeichnis fasst leere Altwerte in „Ohne Gruppe" (`nil`) zusammen. Beim
    /// Rückauflösen muss derselbe Bucket gelten, ohne dafür jemals auf eine andere Kategorie
    /// auszuweichen.
    private func groupTitlesMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        let normalizedLeft = lhs?.isEmpty == true ? nil : lhs
        let normalizedRight = rhs?.isEmpty == true ? nil : rhs
        return normalizedLeft == normalizedRight
    }
}
