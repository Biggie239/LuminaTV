import Foundation
import SwiftData
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **Folgenbilder aus TMDB** (B-902 PR 5b, F14) an den Stellen, die sie zeigen: Folgenzeilen (Bild nur aus dem
/// verbindlichen Werk, nach Güte, tote Adressen fallen aus), „Weiterschauen" (nur lokal gelesen) und Downloads
/// (ein fertiger Download behält sein Bild). Die Staffel kommt aus `TMDBHostedFake` — ein Abruf je Staffel wie bisher.
@Suite struct EpisodeImageHostedTests {
    typealias Visits = SeriesEnrichmentFlowHostedTests.SeriesVisits

    private let providerImage = "https://provider.example/folge.jpg"
    private let still = "https://image.tmdb.org/t/p/w300/e1.jpg"

    private func source() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Test", credentialRef: UUID(), createdAt: Date())
    }

    // MARK: - Folgenzeilen

    /// Die Zeile wählt wie die Seite: `SeriesEpisodePlots.index(for:)` (nur das Werk, für das geladen wurde) liefert
    /// das Standbild, `EpisodeImageChoice` die Reihenfolge, die Verfügbarkeit den ersten brauchbaren Kandidaten.
    @MainActor
    private func rowImage(
        visits: Visits, bindingID: Int?, providerImage: String?, dead: Set<String> = []
    ) async throws -> String? {
        let outcome = try await visits.open()
        let plots = try await EpisodePlotFlow(
            store: visits.store, makeAccess: { [fake = visits.fake] in fake.access }, contentLanguage: .german
        ).plots(tmdbID: 1_396, season: 1)
        let index = SeriesEpisodePlots(tmdbID: 1_396, index: EpisodePlotIndex(try #require(plots), season: 1))
            .index(for: bindingID)
        return EpisodeImageChoice.firstAvailable(
            EpisodeImageChoice.candidates(
                tmdbStill: index.still(forEpisode: 1, inSeason: 1), providerImage: providerImage,
                quality: outcome.match?.quality
            ),
            isUnavailable: { dead.contains($0) }
        )
    }

    @MainActor private func trustedVisits() throws -> Visits {
        try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries()), source: source(),
            info: SeriesEnrichmentFlowHostedTests.panel(name: "Anbieter-Serie", tmdbID: 1_396, year: nil),
            catalogTitle: "Anbieter-Serie"
        )
    }

    @MainActor private func weakVisits() throws -> Visits {
        try Visits(
            fake: TMDBHostedFake(SeriesEnrichmentFlowHostedTests.tmdbSeries(id: 1_396, name: "WEAK SHOW")),
            source: source(), info: SeriesEnrichmentFlowHostedTests.panel(name: "Weak Show", tmdbID: nil, year: nil),
            catalogTitle: "Weak Show"
        )
    }

    @Test @MainActor func aTrustedMatchShowsTheStillBeforeTheProviderImage() async throws {
        let image = try await rowImage(visits: trustedVisits(), bindingID: 1_396, providerImage: providerImage)

        #expect(image == still)
    }

    @Test @MainActor func aWeakMatchKeepsTheProviderImageAndTMDBFillsTheGap() async throws {
        let withProvider = try await rowImage(visits: weakVisits(), bindingID: 1_396, providerImage: providerImage)
        let gap = try await rowImage(visits: weakVisits(), bindingID: 1_396, providerImage: nil)

        #expect(withProvider == providerImage)
        #expect(gap == still)
    }

    /// Ohne das verbindliche Werk (Stand eines anderen oder vorläufigen Treffers) gibt es kein Standbild: Es bleibt das
    /// Anbieterbild.
    @Test @MainActor func aStillOfAnotherOrProvisionalWorkIsNeverShown() async throws {
        let wrongWork = try await rowImage(visits: trustedVisits(), bindingID: 4_711, providerImage: providerImage)
        let notBinding = try await rowImage(
            visits: trustedVisits(), bindingID: SeriesEpisodePlotRequest.tmdbID(for: nil, isBinding: false),
            providerImage: providerImage
        )

        #expect(wrongWork == providerImage && notBinding == providerImage)
    }

    @Test @MainActor func aDeadAddressFallsBackToTheNextCandidate() async throws {
        let deadStill = try await rowImage(
            visits: trustedVisits(), bindingID: 1_396, providerImage: providerImage, dead: [still]
        )
        let deadProvider = try await rowImage(
            visits: weakVisits(), bindingID: 1_396, providerImage: providerImage, dead: [providerImage]
        )

        #expect(deadStill == providerImage)
        #expect(deadProvider == still)
    }

    /// Ein Staffelabruf je Staffel — das Bild kostet nichts zusätzlich.
    @Test @MainActor func theStillAddsNoRequestToTheSeasonFetch() async throws {
        let visits = try trustedVisits()
        _ = try await visits.open()
        let before = visits.fake.requestCount

        let loader = EpisodePlotFlow(
            store: visits.store, makeAccess: { [fake = visits.fake] in fake.access }, contentLanguage: .german
        )
        _ = try await loader.plots(tmdbID: 1_396, season: 1)
        _ = try await loader.plots(tmdbID: 1_396, season: 1)

        #expect(visits.fake.seasonPaths.count == 1, "Eine Staffelanfrage, danach aus dem Speicher.")
        #expect(visits.fake.requestCount - before == 1)
    }

    // MARK: - Weiterschauen

    private func card(id: String = "folge-1", backdrop: String? = nil, providerBackdrop: String? = nil) -> HomeCard {
        let progress = WatchProgress(streamID: id, sourceID: UUID(), kind: .series, episodeSeriesTitle: "Serie")
        let item = CatalogItem(
            title: "Serie", year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
            backdropURLString: backdrop, providerBackdropURLString: providerBackdrop
        )
        return HomeCard(id: id, target: .episode(progress), item: item)
    }

    private func artwork(
        stored: String?, still: String?, quality: TMDBMatchQuality?, basis: ContinueEpisodeArtwork.StillBasis? = nil
    ) -> ContinueEpisodeArtwork {
        ContinueEpisodeArtwork.resolved(
            candidates: [.init(seriesID: "7", coverURL: nil)],
            stored: StoredEpisodeImage(seriesID: "7", imageURL: stored),
            still: still.flatMap { url in quality.map { (url, $0) } }, basis: basis
        )
    }

    /// Die Szenen-Kandidaten (Füllen) der Querkarte in Reihenfolge. Das Plakat (`cover ?? erstes Folgenbild`,
    /// Einpassen) bleibt der bestehende letzte Rückfall und gehört nicht zur Folgenbild-Reihenfolge.
    private func landscape(_ card: HomeCard, dead: Set<String> = []) -> [String] {
        LandscapeCardImagePlan.candidates(for: card.item, isUnavailable: { dead.contains($0) })
            .filter(\.fillsTarget).map(\.urlString)
    }

    /// **Beide Kandidaten bleiben bis zur Karte**: vertrauenswürdig Standbild, dann Anbieterbild; schwach umgekehrt.
    @Test @MainActor func bothEpisodeCandidatesReachTheCardInQualityOrder() {
        let trusted = ContinueEpisodeArtworkPlan.attaching(
            artwork(stored: providerImage, still: still, quality: .trusted), to: card()
        )
        let weak = ContinueEpisodeArtworkPlan.attaching(
            artwork(stored: providerImage, still: still, quality: .weak), to: card()
        )
        let gap = ContinueEpisodeArtworkPlan.attaching(
            artwork(stored: nil, still: still, quality: .weak), to: card()
        )

        #expect(landscape(trusted) == [still, providerImage])
        #expect(landscape(weak) == [providerImage, still])
        #expect(landscape(gap) == [still], "Schwach: TMDB füllt die Lücke.")
    }

    /// Ein endgültiger Ladefehler des ersten Kandidaten rückt auf den **zweiten Folgenbild-Kandidaten** vor — nicht
    /// gleich auf das Serien-Cover. Eine zur Aufbauzeit tote Adresse fällt ebenfalls aus.
    @Test @MainActor func aTerminalFailureFallsBackToTheOtherEpisodeCandidate() {
        let built = ContinueEpisodeArtworkPlan.attaching(
            artwork(stored: providerImage, still: still, quality: .trusted), to: card()
        )
        let builtWithDeadStill = ContinueEpisodeArtworkPlan.attaching(
            artwork(stored: providerImage, still: still, quality: .trusted), to: card(), isUnavailable: { $0 == self.still }
        )

        #expect(landscape(built, dead: [still]).first == providerImage)
        #expect(landscape(builtWithDeadStill).first == providerImage)
    }

    /// Spätes Eintreffen bei schon eingetragenem Serien-Szenenbild: Die Folgenbilder haben Vorrang, das Szenenbild rückt
    /// dahinter (soweit Platz ist); Anfangsaufbau und erneute Zustellung ergeben dasselbe.
    @Test @MainActor func aLateEpisodeImageOutranksAnAlreadyFilledSeriesBackdrop() {
        let withSeriesBackdrop = card(backdrop: "https://series.example/b.jpg")
        let single = artwork(stored: nil, still: still, quality: .trusted)
        let both = artwork(stored: providerImage, still: still, quality: .trusted)

        let once = ContinueEpisodeArtworkPlan.attaching(single, to: withSeriesBackdrop)
        let twice = ContinueEpisodeArtworkPlan.attaching(single, to: once)
        let two = ContinueEpisodeArtworkPlan.attaching(both, to: withSeriesBackdrop)

        #expect(landscape(once) == [still, "https://series.example/b.jpg"])
        #expect(twice.item.backdropURLString == once.item.backdropURLString)
        #expect(twice.item.providerBackdropURLString == once.item.providerBackdropURLString,
                "Wiederholbar: gleiche Priorität beim erneuten Zustellen.")
        #expect(landscape(two) == [still, providerImage])
    }

    // MARK: Prüfstand: kein erneutes Lesen

    @MainActor
    private func rail(_ cards: [HomeCard]) -> [HomeRail] {
        [HomeRail(id: HomeRail.continueRailID, label: "Reihe", cards: cards, header: nil)]
    }

    @MainActor
    private func jobs(
        _ known: [String: ContinueEpisodeArtwork], language: String, epoch: Int, listEpoch: Int = 7
    ) -> [String] {
        ContinueEpisodeArtworkPlan.jobs(
            for: rail([card(id: "a")]), known: known, isXtream: { _ in true }, language: language, epoch: epoch,
            listEpoch: listEpoch
        ).map(\.cardID)
    }

    /// Ein gültiges „kein Standbild" (und ein gefundenes) wird bei gleicher Sprache und gleichem Schreibzähler **nicht**
    /// erneut gelesen; ändert sich die Sprache oder schreibt die Detailseite eine Staffel (Zähler), prüft die nächste
    /// Runde neu.
    @Test @MainActor func aCheckedStillIsNotReadAgainUntilLanguageOrSeasonStateChanges() {
        let basis = ContinueEpisodeArtwork.StillBasis(language: "de-DE", epoch: 3, listEpoch: 7)
        let noStill = artwork(stored: providerImage, still: nil, quality: nil, basis: basis)
        let found = artwork(stored: providerImage, still: still, quality: .trusted, basis: basis)

        #expect(jobs(["a": noStill], language: "de-DE", epoch: 3).isEmpty, "Zweiter Aufbau: keine weitere Lesung.")
        #expect(jobs(["a": found], language: "de-DE", epoch: 3).isEmpty)
        #expect(jobs(["a": noStill], language: "en-US", epoch: 3) == ["a"], "Sprachwechsel prüft neu.")
        #expect(jobs(["a": found], language: "de-DE", epoch: 4) == ["a"], "Neue Staffel/Bindung prüft ein gefundenes Bild neu.")
        #expect(jobs(["a": noStill], language: "de-DE", epoch: 4) == ["a"])
        #expect(jobs(["a": found], language: "de-DE", epoch: 3, listEpoch: 8) == ["a"],
                "Neu gespeicherte Anbieter-Folgenliste (Kennung geändert/entfernt) prüft neu.")
        #expect(jobs(["a": noStill], language: "de-DE", epoch: 3, listEpoch: 8) == ["a"])
    }

    /// Ohne Standbild-Suche (kein Stand) bleibt das bisherige Verhalten; ohne Liste der Anbieters bleibt die Karte offen.
    @Test @MainActor func withoutAStillLookupTheOldFinalRuleHolds() {
        #expect(jobs(["a": artwork(stored: providerImage, still: nil, quality: nil)], language: "de-DE", epoch: 1).isEmpty)
        #expect(
            jobs(["a": ContinueEpisodeArtwork.resolved(candidates: [], stored: nil)], language: "de-DE", epoch: 1) == ["a"]
        )
    }

    /// Hat die gespeicherte Serienzeile keine Anbieter-Kennung (M3U, Xtream ohne Kennung), gibt es kein Standbild — der
    /// Klebstoff, der die Entscheidung umsetzt; die Wege mit Kennung prüft `ContinueEpisodeStillTests` im Paket.
    @Test @MainActor func aHitWithoutAProviderIDGivesNoStill() async throws {
        let store = TMDBTitleStore.make(modelContainer: try ModelContainerFactory.makeInMemoryContainer())
        let hit = StoredEpisodeHit(
            seriesID: "7", imageURL: providerImage, seasonNumber: 1, episodeNumber: 1, providerTMDBID: nil
        )

        #expect(await ContinueEpisodeArtworkPlan.storedStill(for: hit, store: store) == nil)
        #expect(await ContinueEpisodeArtworkPlan.storedStill(for: nil, store: store) == nil)
    }

    // MARK: - Downloads

    /// Ein fertiger Download behält sein gespeichertes Bild: Der Wiederhol-Weg liest es aus der Zeile; die
    /// Bildregel ändert sich nicht (Standbilder sind kein Download-Kandidat).
    @Test @MainActor func aFinishedDownloadKeepsItsStoredImage() throws {
        let rowID = UUID()
        let download = OfflineDownload(
            streamID: "55", sourceID: UUID(), kind: .series, displayTitle: "Serie — Folge",
            providerArtworkURL: "https://x/gespeichert.jpg"
        )
        download.id = rowID
        let attempt = DownloadAttempt(downloadID: rowID, status: .failed, failureReason: .timedOut)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        let snapshot = DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])

        let seed = try #require(DownloadRequestSeed(snapshot: snapshot))

        #expect(seed.providerArtworkURL == "https://x/gespeichert.jpg")
        #expect(
            DownloadArtworkPlan.posterURL(
                hasSeriesTitle: true, seriesPosterURL: nil, channelPosterURL: nil, channelLogoURL: seed.providerArtworkURL
            ) == "https://x/gespeichert.jpg"
        )
    }
}

// MARK: - Kombinatorik: Bildplätze sind eine reine Funktion von (Basis, aktuellem Ergebnis)

extension EpisodeImageHostedTests {
    private enum BaseSlots: CaseIterable { case noBackdrop, seriesBackdrop, providerBackdrop }
    private enum Outcome: CaseIterable { case none, trustedStill, providerOnly, differentStill, weakStill }

    private var otherStill: String { "https://image.tmdb.org/t/p/w300/anders.jpg" }
    private var seriesPoster: String { "https://series.example/p.jpg" }

    private func baseCard(_ slots: BaseSlots, poster: Bool) -> HomeCard {
        let item = CatalogItem(
            title: "Serie", year: "", genre: "", kind: .film, gradientTop: .black, gradientBottom: .black,
            posterURLString: poster ? seriesPoster : nil, posterIsArtwork: poster,
            backdropURLString: slots == .seriesBackdrop ? "https://series.example/b.jpg" : nil,
            providerBackdropURLString: slots == .providerBackdrop ? "https://provider.example/b.jpg" : nil
        )
        let progress = WatchProgress(streamID: "f", sourceID: UUID(), kind: .series, episodeSeriesTitle: "Serie")
        return HomeCard(id: "f", target: .episode(progress), item: item)
    }

    private func artwork(for outcome: Outcome) -> ContinueEpisodeArtwork? {
        switch outcome {
        case .none: nil
        case .trustedStill: artwork(stored: providerImage, still: still, quality: .trusted)
        case .providerOnly: artwork(stored: providerImage, still: nil, quality: nil)
        case .differentStill: artwork(stored: providerImage, still: otherStill, quality: .trusted)
        case .weakStill: artwork(stored: providerImage, still: still, quality: .weak)
        }
    }

    /// Erwartete Folgenbild-Kandidaten in Gütereihenfolge — unabhängig vom Produktionscode ausgeschrieben.
    private func expectedCandidates(_ outcome: Outcome) -> [String] {
        switch outcome {
        case .none: []
        case .trustedStill: [still, providerImage]
        case .providerOnly: [providerImage]
        case .differentStill: [otherStill, providerImage]
        case .weakStill: [providerImage, still]
        }
    }

    private func slots(_ card: HomeCard) -> [String?] {
        [card.item.backdropURLString, card.item.providerBackdropURLString, card.item.posterURLString]
    }

    /// 6 Basiskarten × 3 Vorergebnisse × 5 aktuelle Ergebnisse × 2 Tot-Mengen = 180 Fälle.
    /// - I1: Die dekorierte Karte hängt nicht vom Verlauf ab und ist wiederholbar.
    /// - I2: Ohne Standbild im aktuellen Ergebnis steht **keine** TMDB-Adresse auf der Karte (Szenenbild oder Plakat).
    /// - I3: Die Reihenfolge folgt der Güte; tote Adressen fallen aus; ein Plakat der Basis bleibt.
    @Test @MainActor func theCardImagesAreAPureFunctionOfBaseAndCurrentResult() {
        var cases = 0
        for baseKind in BaseSlots.allCases {
            for hasPoster in [false, true] {
                let base = baseCard(baseKind, poster: hasPoster)
                for previous in [Outcome.none, .trustedStill, .providerOnly] {
                    for current in Outcome.allCases {
                        for firstDead in [false, true] {
                            cases += 1
                            let expected = expectedCandidates(current)
                            let dead: Set<String> = firstDead ? [expected.first ?? still] : []
                            let label = "\(baseKind) poster=\(hasPoster) prev=\(previous) cur=\(current) dead=\(firstDead)"
                            let isUnavailable: (String) -> Bool = { dead.contains($0) }

                            let history = ContinueEpisodeArtworkPlan.attaching(
                                artwork(for: previous), to: base, isUnavailable: isUnavailable
                            )
                            let viaHistory = ContinueEpisodeArtworkPlan.attaching(
                                artwork(for: current), to: history, isUnavailable: isUnavailable
                            )
                            let direct = ContinueEpisodeArtworkPlan.attaching(
                                artwork(for: current), to: base, isUnavailable: isUnavailable
                            )
                            let again = ContinueEpisodeArtworkPlan.attaching(
                                artwork(for: current), to: viaHistory, isUnavailable: isUnavailable
                            )

                            // I1
                            #expect(slots(viaHistory) == slots(direct), "I1 Verlauf \(label)")
                            #expect(slots(again) == slots(direct), "I1 wiederholbar \(label)")
                            #expect(viaHistory.item.posterIsArtwork == direct.item.posterIsArtwork, "I1 \(label)")

                            // I2
                            if current == .none || current == .providerOnly {
                                let tmdb = slots(viaHistory).compactMap { $0 }.filter { $0 == still || $0 == otherStill }
                                #expect(tmdb.isEmpty, "I2 \(label)")
                            }

                            // I3
                            let available = expected.filter { !dead.contains($0) }
                            if let first = available.first {
                                #expect(viaHistory.item.backdropURLString == first, "I3 erster \(label)")
                                if available.count > 1 {
                                    #expect(viaHistory.item.providerBackdropURLString == available[1], "I3 zweiter \(label)")
                                }
                                #expect(viaHistory.item.posterURLString == (hasPoster ? seriesPoster : first), "I3 Plakat \(label)")
                            } else {
                                #expect(slots(viaHistory) == slots(base), "I3 ohne Kandidaten = Basis \(label)")
                            }
                        }
                    }
                }
            }
        }
        #expect(cases == 180)
    }

    /// Ein Schreibzugriff von außen (Poster-Refresh) auf eine dekorierte Karte geht in die Basis ein und überlebt die
    /// nächste Neu-Auswertung — auch nach einem zurückgezogenen Standbild.
    @Test @MainActor func anExternalPosterWriteSurvivesTheNextEvaluation() {
        var card = ContinueEpisodeArtworkPlan.attaching(
            artwork(stored: providerImage, still: still, quality: .trusted), to: baseCard(.noBackdrop, poster: false)
        )
        card.item = card.item.withPoster("https://series.example/neu.jpg")

        let withdrawn = ContinueEpisodeArtworkPlan.attaching(nil, to: card)

        #expect(withdrawn.item.posterURLString == "https://series.example/neu.jpg")
        #expect(withdrawn.item.backdropURLString == nil, "Das zurückgezogene Standbild ist weg.")
    }

    /// Übergang von **zwei ladbaren Kandidaten** (vorher) zu **beiden tot** (jetzt): Alle drei Bildfelder und das
    /// Plakat-Artwork-Kennzeichen entsprechen der Basiskarte (6 Basiskarten × 3 Ergebnisse mit zwei Kandidaten = 18 Fälle).
    @Test @MainActor func bothCandidatesDeadAfterTwoLoadableOnesRestoresTheBaseCard() {
        var cases = 0
        for baseKind in BaseSlots.allCases {
            for hasPoster in [false, true] {
                let base = baseCard(baseKind, poster: hasPoster)
                for outcome in [Outcome.trustedStill, .differentStill, .weakStill] {
                    cases += 1
                    let candidates = Set(expectedCandidates(outcome))
                    let loadable = ContinueEpisodeArtworkPlan.attaching(artwork(for: outcome), to: base)
                    let allDead = ContinueEpisodeArtworkPlan.attaching(
                        artwork(for: outcome), to: loadable, isUnavailable: { candidates.contains($0) }
                    )
                    let label = "\(baseKind) poster=\(hasPoster) \(outcome)"

                    #expect(loadable.item.backdropURLString != base.item.backdropURLString, "Vorbedingung \(label)")
                    #expect(slots(allDead) == slots(base), "alle Felder = Basis \(label)")
                    #expect(allDead.item.posterIsArtwork == base.item.posterIsArtwork, "Artwork-Kennzeichen \(label)")
                }
            }
        }
        #expect(cases == 18)
    }
}
