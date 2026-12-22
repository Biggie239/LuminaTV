import CoreGraphics
import Foundation
import IPTVDesignSystem
import IPTVSync

extension HomeContent {
    /// B-497: Seed als zweite Bedingung neben `homeDataChangeID`.
    /// B-462: Import-Ende als dritte. B-710: abgeschlossene Entdecken-Läufe als vierte —
    /// sonst bleibt eine Live-only-Quelle unsichtbar, weil sich die Sektionsliste nicht ändert
    /// (`homeDataChangeID.discover` trägt nur die Sektions-IDs, und die sind praktisch konstant).
    /// `discoverCompletedRuns`, nicht das Ladezeichen: `begin()` darf den Neuaufbau nicht abbrechen.
    struct RailRebuildTaskID: Equatable {
        let data: HomeDataChangeID
        let seed: UInt64
        let importActive: Bool
        let discoverCompletedRuns: UInt64
        /// B-780 PR 3: steigt, wenn `TrendingRailStore` einen Netzabruf erfolgreich abgeschlossen
        /// hat — der nächste Neuaufbau liest dann die frisch geschriebene Datei (Durchgang 1
        /// selbst löst nie einen Abruf-Wartelauf aus, siehe `makeTrendingRailsIfGated`).
        var trendingRevision: Int
        /// B-882: Rohwert der Darstellung und der Aufbauplan der Bühne (B-898 R3b). **Der Plan, nicht der
        /// gezeichnete Aufbau:** Unter „Automatisch“ ist er für jede Fensterform gleich — Drehen ändert diese
        /// Kennung nicht und baut die Reihen nicht neu auf. Umschalten der Wahl baut die Bühne neu auf.
        let artworkPresentationRaw: String
        let stageBuildPlan: HomeStageBuildPlan
    }

    var railRebuildTaskID: RailRebuildTaskID {
        RailRebuildTaskID(
            data: homeDataChangeID,
            seed: heroSessionSeedStore.seed,
            importActive: importController.isPresented,
            discoverCompletedRuns: discoverLoad.completedRuns,
            trendingRevision: trendingRailStore.revision,
            artworkPresentationRaw: artworkPresentationRaw,
            stageBuildPlan: stageBuildPlan
        )
    }

    /// Die Auslöser, von denen die **Bühne** abhängt: alles außer der Trend-Liste, die nur ihre eigenen Reihen füllt.
    var stageBuildKey: RailRebuildTaskID {
        var key = railRebuildTaskID
        key.trendingRevision = 0
        return key
    }

    /// Übergibt den aktuellen Home-Stand an B-710, damit das Quellen-Vollbild auf dieselben
    /// Karten und URLs wartet, die nachher sichtbar bleiben.
    ///
    /// GRENZE: Der Riegel belegt einen abgeschlossenen Entdecken-Lauf, NICHT einen fertigen
    /// Rail-Neuaufbau. Vom Ende des Rebuilds aus (dem Hauptaufrufer) stimmt beides überein; die
    /// beiden geometriegebundenen Aufrufer können `railData` aber mitten im Rebuild lesen und
    /// dann einen dünneren Stand melden, als gleich sichtbar wird. Das ist ein geerbtes Fenster
    /// aus B-710 und kein Hänger — der nächste Rebuild meldet den vollen Stand nach.
    /// B-874: Die Lage der Startseite für die Marke „App bereit" (`AppReadyMarker.reason(for:)`).
    var appReadinessInputs: AppReadinessInputs {
        var awaitingSeed = false
        #if DEBUG
        awaitingSeed = TestDataMode.isActive && sources.isEmpty
        #endif
        return AppReadinessInputs(
            isInteractive: isHomeInteractive,
            isCoveredByOverlay: importController.isPresented || sourceSwitchCoordinator.state.phase != .idle,
            hasSources: !sources.isEmpty,
            hasCompletedFirstBuild: homeBuildReadiness.isComplete,
            isAwaitingSeed: awaitingSeed
        )
    }

    /// Ende eines vollständigen `rebuildRails`: B-874 merkt sich, mit welchem Entdecken-Stand
    /// dieser Aufbau begonnen hat, dann meldet der Quellenwechsel den Stand
    /// wie bisher.
    func finishRailBuild(discoverRunsAtStart: UInt64) {
        homeBuildReadiness.buildFinished(discoverRunsAtStart: discoverRunsAtStart)
        publishPreparedHomeIfComplete()
    }

    func publishPreparedHomeIfComplete() {
        // Ein abgebrochener Lauf hat keine Sektionen geschrieben und ist deshalb kein Beleg.
        guard discoverLoad.hasCompletedRun, let sourceID = sources.first?.id else { return }
        let windowProfile = sourceSwitchCoordinator.largestWindowProfile(
            fallbackWidth: viewportSize.width,
            fallbackHeight: viewportSize.height,
            fallbackScale: displayScale
        )

        // Kartenmaße kommen aus derselben Quelle wie das Rendering, nicht aus eigenen Kopien.
        let metrics = layoutMetrics
        let posterSize = CGSize(width: metrics.railCardWidth, height: metrics.railCardHeight)
        let visibleRailCount = SourceSwitchVisibleArtwork.railCount(
            viewportHeight: windowProfile.height,
            heroHeight: metrics.heroHeight,
            railStride: sourceSwitchRailStride
        )

        // B-876 PR 7b: Vorgewärmt wird nur aus zulässigen Reihen (`shownRailData`).
        let shown = shownRailData
        var requests = Set<SourceSwitchArtworkRequest>()
        requests.formUnion(heroPreheatRequests(shown.heroSlides, windowProfile: windowProfile, scale: displayScale))
        for rail in shown.allRails.prefix(visibleRailCount) {
            let geometry = preheatGeometry(
                for: rail, posterSize: posterSize, containerWidth: windowProfile.width
            )
            for card in rail.cards.prefix(geometry.count) {
                let image = preheatImage(for: card, in: rail, posterSize: posterSize)
                guard let value = image.urlString, let url = URL(string: value) else { continue }
                requests.insert(SourceSwitchArtworkRequest(
                    url: url,
                    targetSize: image.size,
                    displayScale: windowProfile.displayScale,
                    fillsTarget: image.fillsTarget
                ))
            }
        }
        sourceSwitchCoordinator.homeDidPrepare(
            sceneID: sceneID,
            generation: sourceSwitchCoordinator.preparationGeneration,
            sourceID: sourceID,
            artwork: requests
        )
    }

    /// Bestellungen für die Bühnenbilder. iPhone und iPad bestellen **wie beim Zeichnen** (B-898 R3):
    /// dieselben Maße und derselbe Ladeauftrag aus Adresse, Größe und Modus (`HomeStageMetrics`), aus
    /// der Geometrie und der Skalierung **dieses** Fensters — nie gemischt mit denen eines anderen;
    /// ein weiteres Fenster wärmt selbst vor, wenn es erscheint. Der Apple TV
    /// bestellt weiter die feste Bühne.
    private func heroPreheatRequests(
        _ slides: [HeroSlide], windowProfile: SourceSwitchWindowProfile, scale: CGFloat
    ) -> Set<SourceSwitchArtworkRequest> {
        var requests = Set<SourceSwitchArtworkRequest>()
        #if os(tvOS)
        // Der Apple-TV-Bühne bestellt wie beim Zeichnen: derselbe Ladeauftrag aus Adresse, Größe und
        // Modus (`TVHomeStageMetrics.imageRequest`), nicht eine eigene Schätzung (Lehre aus #738).
        let heroMetrics = tvStageMetrics(
            stageHeight: TVHomeStageMetrics.stageHeight(
                viewportHeight: viewportSize.height,
                safeTop: topSafeInsetMeasured, safeBottom: bottomSafeInsetMeasured
            ),
            safeTop: topSafeInsetMeasured, safeBottom: bottomSafeInsetMeasured,
            contentLeading: horizontalSafeInsetsMeasured.leading
        )
        for slide in slides {
            guard let request = heroMetrics.imageRequest(
                for: slide.item,
                isUnavailable: { artworkLoaderProvider.sharedArtworkStore.isPosterUnavailable($0) }
            ), let url = URL(string: request.urlString) else { continue }
            requests.insert(SourceSwitchArtworkRequest(
                url: url, targetSize: request.size, displayScale: windowProfile.displayScale,
                fillsTarget: request.fillsTarget
            ))
        }
        #else
        let heroMetrics = heroStageMetrics(topSafeInset: topSafeInsetMeasured)
        for slide in slides {
            guard let request = heroMetrics.imageRequest(for: slide.item),
                  let url = URL(string: request.urlString) else { continue }
            requests.insert(SourceSwitchArtworkRequest(
                url: url, targetSize: request.size, displayScale: scale, fillsTarget: request.fillsTarget
            ))
        }
        #endif
        return requests
    }

    /// Vertikaler Rasterabstand einer Home-Rail, gelesen aus dem tatsächlichen Layout.
    /// Poster unterhalb der ersten Bildschirmhöhe laden nach dem Fall des Vollbilds nach.
    private var sourceSwitchRailStride: CGFloat {
        #if os(tvOS)
        // `tvPosterRail` (B-898 R4, Raster): Reihe zu nächstem Reihentitel, Überschrift (Mindesthöhe),
        // Reihentitel zu Karten, Karte samt Fokusring-Rand oben und unten.
        layoutMetrics.grid.rowToNextRowTitle + Self.railHeaderMinHeight + layoutMetrics.grid.rowTitleToCards
            + 2 * Spacing.focusRing + layoutMetrics.railCardHeight
        #else
        // `ContentRailStrip` auf Home (B-898 R2, Plan 4.4): Reihe zu nächstem Reihentitel, Titelzeile,
        // Reihentitel zu Karten, Karte. Die Titelzeile ist die Rolle „Reihentitel“ (rund 24 pt).
        layoutMetrics.grid.rowToNextRowTitle + Spacing.s24 + layoutMetrics.grid.rowTitleToCards
            + layoutMetrics.railCardHeight
        #endif
    }

    /// Auf tvOS rendert die Weiterschauen-Rail Querformat-Karten, alle übrigen Poster. Der
    /// Bildspeicher prüft die längste Kante — eine für alle Rails angenommene Postergröße gilt
    /// dort als zu klein, und genau diese Karten laden nach dem Vollbild nach.
    private func preheatGeometry(
        for rail: HomeRail,
        posterSize: CGSize,
        containerWidth: CGFloat
    ) -> (size: CGSize, count: Int) {
        let metrics = preheatCardMetrics(for: rail, posterSize: posterSize)
        return (metrics.size, SourceSwitchVisibleArtwork.count(
            containerWidth: containerWidth,
            cardWidth: metrics.size.width,
            spacing: metrics.spacing
        ))
    }

    /// Kartenmaß und Kartenabstand einer Rail — **eine Regel, zwei Leser** (B-775, Runde 2).
    ///
    /// Der sichtbare Ausschnitt (`preheatGeometry`) braucht beides, das Vorladen der ganzen Reihe
    /// (`preheatRailPosters`) nur das Maß. Eine zweite Kopie der tvOS-Sonderregel liefe
    /// auseinander, sobald sich eine der beiden Kartengrößen ändert.
    private func preheatCardMetrics(
        for rail: HomeRail, posterSize: CGSize
    ) -> (size: CGSize, spacing: CGFloat) {
        #if os(tvOS)
        if rail.id == HomeRail.continueRailID {
            return (TVContinueWatchingCard.cardSize, TVContinueWatchingCard.cardSpacing)
        }
        #else
        // B-898 R3: Auf iPhone und iPad ist „Weiterschauen" eine Querkarten-Reihe (n + ½ aus dem Raster).
        if rail.id == HomeRail.continueRailID {
            return (layoutMetrics.grid.landscapeRailCardSize, layoutMetrics.grid.columnGap)
        }
        #endif
        // Der Kartenabstand von `ContentRailStrip` (`railCardStack`) ist der Spaltenabstand des Rasters.
        return (posterSize, layoutMetrics.grid.columnGap)
    }

    /// Welches Bild die Karte dieser Reihe tatsächlich zeigt — **als vollständiger Ladeauftrag**
    /// (Adresse, Zielgröße, Modus), dieselbe Bestellung wie beim Zeichnen. Auf tvOS zeigt die breite
    /// Weiterschauen-Karte das Szenenbild gefüllt, sonst das Plakat eingepasst
    /// (`LandscapeCardImagePlan`); vorgeladen wird, was nachher sichtbar ist — und
    /// zwar in der Auflösung, die der Renderer braucht, sonst dekodiert die Karte erneut.
    private func preheatImage(
        for card: HomeCard, in rail: HomeRail, posterSize: CGSize
    ) -> HomeRailPreheatPlan.RailImage {
        #if os(tvOS)
        if rail.id == HomeRail.continueRailID {
            let size = TVContinueWatchingCard.cardSize
            guard let candidate = LandscapeCardImagePlan.first(for: card.item) else {
                return HomeRailPreheatPlan.RailImage(urlString: nil, size: size)
            }
            return HomeRailPreheatPlan.RailImage(
                urlString: candidate.urlString,
                size: candidate.targetSize(cardWidth: size.width, cardHeight: size.height),
                fillsTarget: candidate.fillsTarget
            )
        }
        #else
        if rail.id == HomeRail.continueRailID {
            // Dieselbe Bildregel wie die Querkarte beim Zeichnen (`LandscapeCardImagePlan`).
            let size = layoutMetrics.grid.landscapeRailCardSize
            guard let candidate = LandscapeCardImagePlan.first(for: card.item) else {
                return HomeRailPreheatPlan.RailImage(urlString: nil, size: size)
            }
            return HomeRailPreheatPlan.RailImage(
                urlString: candidate.urlString,
                size: candidate.targetSize(cardWidth: size.width, cardHeight: size.height),
                fillsTarget: candidate.fillsTarget
            )
        }
        #endif
        return HomeRailPreheatPlan.RailImage(urlString: card.item.posterURLString, size: posterSize)
    }

    /// **Die Bytes aller Rail-Plakate holen, nicht nur die der sichtbaren Karten** (B-775, Runde 2).
    ///
    /// **Warum das nötig ist, obwohl die Adressen längst da sind.** Der Fix der ersten Runde sorgte
    /// dafür, dass `rebuildRails` die TMDB-Adresse *jeder* Rail-Karte früh kennt. Sichtbar wird ein
    /// Plakat davon aber nicht: Das Bild selbst lädt erst die Karte, und auf iOS entsteht eine
    /// Karte erst, wenn der `LazyHStack` sie beim Schieben materialisiert. Vorgeladen wurde bisher
    /// nur der sichtbare Anfang jeder Reihe (`publishPreparedHomeIfComplete`, rund drei von zwanzig
    /// Karten) — der Rest hing zwangsläufig am Schieben. Genau das war der Gerätebefund.
    ///
    /// **Warum die ganze Reihe und nicht ein Stück voraus** (Nutzerentscheid 2026-09-03): Die
    /// Reihen sind gedeckelt (`discoverWindowSize`, `favoritesRailLimit`), also rund 45 Plakate je
    /// Startseite. Das ist einmalig wenige Megabyte und liegt danach auf der Platte; eine
    /// Vorausschau-Grenze wäre eine zweite Zahl, die niemand nachhält.
    ///
    /// **Was sich mit B-786 daran ändert — und was nicht.** Innerhalb einer Reihe gilt der Satz
    /// oben unverändert: ganz oder gar nicht. Seit mehrere Kategorien wählbar sind, kann die
    /// Startseite aber statt sechs bis zu **zehn** Reihen tragen, und damit trägt die Prämisse
    /// „rund 45 Plakate" nicht mehr — es können rund 200 werden. Ab einer gewissen Menge ist
    /// Vorladen nicht mehr nur teuer, sondern schädlich: Was nicht in den Bildspeicher passt,
    /// verdrängt dort das zuerst Geholte, also die oberen Reihen und die Bühne. `requests`
    /// deckelt deshalb **an der Reihengrenze** gegen ein Byte-Budget
    /// (`PosterCacheBudget.railPreheatBytes`); Begründung und Rechnung stehen dort. Bei der
    /// Werkseinstellung — je eine Film- und Serienkategorie — ändert sich dadurch nichts.
    ///
    /// Der Lauf hängt am Aufrufer: Er läuft als strukturierte Kinder einer Aufgabengruppe
    /// (`SourceSwitchPreparation.images`, Fenster von sechs) und erbt dessen Abbruch. Ein
    /// wiederholter Aufbau ist billig — eine bereits geladene Adresse beantwortet der Bildspeicher
    /// aus dem Arbeitsspeicher, ohne Netz.
    func preheatRailPosters() async {
        let posterSize = CGSize(
            width: layoutMetrics.railCardWidth, height: layoutMetrics.railCardHeight
        )
        let rails = shownRailData.allRails.map { rail in
            HomeRailPreheatPlan.Rail(
                images: rail.cards.map { preheatImage(for: $0, in: rail, posterSize: posterSize) }
            )
        }
        let requests = HomeRailPreheatPlan.requests(rails: rails, displayScale: displayScale)
        guard !requests.isEmpty else { return }
        await SourceSwitchPreparation.images(requests)
    }
}

#if DEBUG
/// **Nur DEBUG, nur Tests** (B-898 R3b): zählt die Starts des Aufbaus der Startseite und kann ihn
/// kontrolliert warten lassen. `began` läuft am Anfang jedes `.restartingTask(id: railRebuildTaskID)` — im selben Task,
/// den ein Kennungswechsel abbricht und neu startet. **Je Szene (`sceneID`)**, damit parallel gehostete Startseiten
/// anderer Tests nicht mitzählen; ohne eingetragene Szene ist es ein leerer Aufruf.
@MainActor
enum HomeRebuildProbe {
    static var onStart: [UUID: @MainActor () async -> Void] = [:]
    /// Die Aufbau-Kennungen aller Starts je Szene, als Text — damit ein Test sagen kann, was sich geändert hat.
    static var startedIdentities: [UUID: [String]] = [:]

    /// Haken nach dem ersten Durchgang eines Aufbaus (Reihen und Bühne stehen, Bilderkette und zweiter Durchgang
    /// folgen), je Szene.
    static var onMidRebuild: [UUID: @MainActor () async -> Void] = [:]
    /// Meldet jede Slideshow-Änderung: Folien-Kennungen, aktiver Platz und der Sprung auf einen Platz. Ein Test
    /// filtert nach den Kennungen seiner eigenen Folien (andere Slideshows können parallel laufen).
    static var slideshowSink: (@MainActor ([String], Int, @escaping (Int) -> Void) -> Void)?

    static func midRebuild(sceneID: UUID) async {
        await onMidRebuild[sceneID]?()
    }

    /// Meldet, dass der zweite Durchgang eines Aufbaus seine Folien veröffentlicht hat (B-951), je Szene. Synchron:
    /// hält den Aufbau nicht auf.
    static var onSecondPassPublished: [UUID: @MainActor () -> Void] = [:]

    static func secondPassPublished(sceneID: UUID) {
        onSecondPassPublished[sceneID]?()
    }

    static func began(sceneID: UUID, identity: String) async {
        guard let hook = onStart[sceneID] else { return }
        startedIdentities[sceneID, default: []].append(identity)
        await hook()
    }
}

/// Folienfolge und aktiver Platz einer Slideshow als ein Wert (`HomeRebuildProbe.slideshowSink`).
struct HomeSlideshowReport: Equatable {
    let ids: [String]
    let index: Int
}
#endif
