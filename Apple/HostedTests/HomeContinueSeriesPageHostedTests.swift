import SwiftData
import Testing
import UIKit
import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-4b (Plan §30.d CH2, WX2, WX3, WR1 bis WR3, F-16): die echte Startseite (`HomeContent`) im Host mit der Prüfnaht
/// `HomeTitleListProbe` und einem Serienkatalog der Bühne (`HomeBed`, Xtream): „Moonlit“ in drei Fassungen (a und b heißen
/// „Moonlit Series“, d „Moonlit Reihe“; alle Kennung `t:s1`), dazu „Quiet Series“ (c). Jede Folge ist gestempelt (Elternserie
/// = Fassung). Aussagen hängen an Quittungen, nie an Wartezeiten; das Entfernen prüft die **Menge** der markierten Zeilen.
/// Alle Fixtures sind erfunden.
@MainActor
@Suite(.serialized) struct HomeContinueSeriesPageHostedTests {
    private func seed(_ bed: HomeBed) throws {
        let context = bed.container.mainContext
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
        let generation = try #require(meta.activeChannelGeneration(for: .series))
        let channels = [("a", "Moonlit Series", "Serien Frei", "t:s1"), ("b", "Moonlit Series", "Serien DE", "t:s1"),
                        ("d", "Moonlit Reihe", "Serien FR", "t:s1"), ("c", "Quiet Series", "Serien Frei", "t:s2")]
        for group in Set(channels.map { $0.2 }) {
            context.insert(CachedChannelGroup(sourceID: bed.sourceID, kind: .series, groupTitle: group, channelCount: 1, generation: generation))
        }
        for (index, (id, name, group, key)) in channels.enumerated() {
            context.insert(CachedChannel(
                streamID: id, name: name, groupTitle: group, kind: .series, sourceID: bed.sourceID, importOrder: index,
                generation: generation, titleKey: key
            ))
        }
        for (id, parent, title, key, seconds) in [("e-a1", "a", "Moonlit Series", "t:s1", 300.0), ("e-b1", "b", "Moonlit Series", "t:s1", 250.0),
                                                  ("e-d1", "d", "Moonlit Reihe", "t:s1", 200.0), ("e-c1", "c", "Quiet Series", "t:s2", 100.0)] {
            let row = WatchProgress(
                streamID: id, sourceID: bed.sourceID, kind: .series, positionSeconds: 20, durationSeconds: 100,
                displayTitle: "\(title) — Folge", episodeSeriesTitle: title
            )
            TitleGroupingReleaseGate.$testOverride.withValue(true) {
                _ = SyncedTitleFields.fill(row, titleKey: key, seasonNumber: 1, episodeNumber: 1, parentSeriesStreamID: parent)
            }
            row.updatedAt = Date(timeIntervalSince1970: seconds)
            context.insert(row)
        }
        try context.save()
    }

    private func streams(_ cards: [String]) -> [String] { cards.map { String($0.split(separator: "|").last ?? "") } }

    private func waitCards(_ bed: HomeBed, after index: Int, _ matches: ([String]) -> Bool) async -> HomeTitleListProbe.Rebuild? {
        var seen = index
        while let found = await bed.waitPublished(after: seen) {
            if matches(streams(found.continueCards)) { return found }
            guard let position = bed.rebuilds.indices.dropFirst(seen).first(where: { bed.rebuilds[$0].published }) else { return nil }
            seen = position + 1
        }
        return nil
    }

    private func hiddenRows(_ bed: HomeBed) throws -> [String] {
        try bed.container.mainContext.fetch(FetchDescriptor<WatchProgress>())
            .filter(\.hiddenFromContinueWatching).map(\.streamID).sorted()
    }

    /// Wartet auf Reihenbau-Quittungen, bis genau diese Zeilen markiert sind (Speicher-Quittung; jede Markierung baut neu).
    private func waitHidden(_ bed: HomeBed, _ expected: [String]) async throws {
        var seen = bed.rebuilds.count
        while try hiddenRows(bed) != expected {
            guard await bed.waitPublished(after: seen) != nil else { Issue.record("Notbremse: Markierung nie gespeichert"); return }
            seen = bed.rebuilds.count
        }
    }

    private func prepare(gateOpen: Bool, stack: Bool = false, pin: Bool = false) async throws -> (HomeBed, HomeTitleListProbe.Rebuild) {
        let bed = try await HomeBed(gateOpen: gateOpen, stack: stack, pin: pin)
        _ = try #require(await bed.waitPublished())
        let before = bed.rebuilds.count
        try seed(bed)
        let shown = try #require(await waitCards(bed, after: before) { !$0.isEmpty })
        return (bed, shown)
    }

    /// CH2 (Serien): Tor auf: eine Karte je Titel, die jüngste Fassung (e-a1) vertritt „Moonlit“ (e-b1 gleichen Titels und e-d1
    /// anderen Namens fallen weg); Tor zu: die heutigen Karten (eine je Serientitel).
    @Test func ch2OneCardPerSeriesTitleAndTheBaseWithTheGateClosed() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        #expect(streams(shown.continueCards) == ["e-a1", "e-c1"])
        let (closed, closedShown) = try await prepare(gateOpen: false)
        defer { closed.tearDown() }
        #expect(streams(closedShown.continueCards) == ["e-a1", "e-d1", "e-c1"])
    }

    /// CH2 (M3U-Serie): Zwei M3U-Fassungen einer Serie (Verzeichnis gleicher Kennung, je eine ungestempelte Folge) erscheinen in der
    /// Reihe einmal (die jüngste), mit Tor zu zweimal. Echte Startseite, echter Katalog (Quelle als M3U).
    @Test func ch2TwoM3UVersionsOfASeriesAreOneCard() async throws {
        for gateOpen in [true, false] {
            let bed = try await HomeBed(gateOpen: gateOpen)
            defer { bed.tearDown() }
            _ = try #require(await bed.waitPublished())
            let before = bed.rebuilds.count
            let context = bed.container.mainContext
            let source = try #require(try context.fetch(FetchDescriptor<Source>()).first)
            source.kind = .m3uURL
            let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
            meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .series)
            meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion
            let generation = try #require(meta.activeChannelGeneration(for: .series))
            for (index, (key, group, seconds)) in [("fa", "DE | Serien", 100.0), ("fb", "EN | Serien", 200.0)].enumerated() {
                context.insert(CachedChannelGroup(sourceID: bed.sourceID, kind: .series, groupTitle: group, channelCount: 1, generation: generation))
                context.insert(CachedSeries(
                    sourceID: bed.sourceID, groupTitle: group, seriesKey: key, displayTitle: "Alpha", importOrder: index,
                    generation: generation, titleKey: "n:alpha|2020"
                ))
                context.insert(CachedChannel(
                    streamID: "\(key)-1", name: "Alpha S01E01", groupTitle: group, kind: .series, sourceID: bed.sourceID, seriesKey: key,
                    seasonNumber: 1, episodeNumber: 1, importOrder: index, generation: generation, titleKey: ""
                ))
                let row = WatchProgress(
                    streamID: "\(key)-1", sourceID: bed.sourceID, kind: .series, positionSeconds: 20, durationSeconds: 100,
                    displayTitle: "Alpha — Folge", episodeSeriesTitle: "Alpha"
                )
                row.updatedAt = Date(timeIntervalSince1970: seconds)
                context.insert(row)
            }
            try context.save()
            let shown = try #require(await waitCards(bed, after: before) { !$0.isEmpty })
            #expect(streams(shown.continueCards) == (gateOpen ? ["fb-1"] : ["fb-1", "fa-1"]))
        }
    }

    /// F-16 und CH2 (Übersicht): Die Übersicht baut ihre Karten im `body`: genau **ein** Blocklauf je Auswertung, ohne Betriebsart
    /// keiner; die Karten der Übersicht sind eine je Titel. Das Fenster ist die eigene Auswertung: Neue Aufbauten sind angehalten
    /// (`holdStarts`), und gezählt wird zwischen zwei Quittungen der Übersicht. Rot: ein zweiter Aufruf von
    /// `continueWatchingEntries` in `continueOverviewCards` (zwei Läufe je Auswertung).
    @Test func f16TheOverviewRunsExactlyOneBlockRunPerEvaluationAndNoneWithTheGateClosed() async throws {
        for gateOpen in [true, false] {
            let (bed, shown) = try await prepare(gateOpen: gateOpen, stack: true)
            defer { bed.tearDown() }
            bed.holdStarts = true
            var runs = 0
            var runsPerEvaluation: [Int] = []
            var lastCards: [String] = []
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            HomeTitleListProbe.hooks[bed.sceneID]?.continueBlockRun = { runs += 1 }
            HomeTitleListProbe.hooks[bed.sceneID]?.continueOverview = {
                runsPerEvaluation.append(runs)
                runs = 0
                lastCards = $0
                continuation.yield()
            }
            // Notbremse: ereignisbasiert, mit oberer Grenze (Muster der anderen Tests).
            let brake = Task {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled else { return }
                Issue.record("Notbremse: die Übersicht wurde nie ausgewertet")
                continuation.finish()
            }
            defer { brake.cancel() }
            shown.openContinueOverview()
            for await _ in stream { break }
            await bed.settle()
            #expect(!runsPerEvaluation.isEmpty)
            #expect(runsPerEvaluation.allSatisfy { $0 == (gateOpen ? 1 : 0) }, "Läufe je Auswertung: \(runsPerEvaluation)")
            #expect(streams(lastCards) == (gateOpen ? ["e-a1", "e-c1"] : ["e-a1", "e-d1", "e-c1"]), "Karten der Übersicht")
        }
    }

    /// WX2: Serie entfernen: markiert werden genau die Zeilen der Basisregel (gleicher Serientitel: e-a1 und e-b1, nicht e-d1);
    /// der Titel fehlt danach (die jüngste Zeile „entfernt“ unterdrückt die dritte Fassung). Rot: `titleBundleIdentity` (die
    /// Kennung des Titels) in der Geschwisterwahl von `bundledSiblingTargets`: Dann ist auch e-d1 markiert.
    @Test func wx2RemovingASeriesMarksTheBaseSiblingsAndTheTitleIsGone() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        let before = bed.rebuilds.count
        shown.hideEpisode("e-a1")
        try await waitHidden(bed, ["e-a1", "e-b1"])
        _ = try #require(await waitCards(bed, after: before) { $0 == ["e-c1"] })
        #expect(try hiddenRows(bed) == ["e-a1", "e-b1"])
    }

    /// WX3 (bekannte Grenze der Basis): Unter Sperre entfernen, danach entsperren: Die gleichnamige Fassung in gesperrter
    /// Kategorie (e-b1) ist wie in der Basis mitmarkiert, die anders benannte (e-d1) nicht; bei Tor zu und Tor auf dieselbe Menge.
    /// Rot: wie WX2.
    @Test func wx3UnderALockTheSameNamedLockedVersionIsMarkedLikeInTheBase() async throws {
        var results: [[String]] = []
        for gateOpen in [true, false] {
            let (bed, shown) = try await prepare(gateOpen: gateOpen, pin: true)
            defer { bed.tearDown() }
            let pin = try #require(ParentalPIN("1234"))
            #expect(await bed.parental.verify(pin) == .verified)
            #expect(await bed.parental.closeLock(
                group: HiddenGroupKey(sourceID: bed.sourceID, kind: .series, groupTitle: "Serien DE"), isRecognized: false
            ))
            bed.parental.relock()
            shown.hideEpisode("e-a1")
            try await waitHidden(bed, ["e-a1", "e-b1"])
            results.append(try hiddenRows(bed))
        }
        #expect(results == [["e-a1", "e-b1"], ["e-a1", "e-b1"]])
    }

    /// WR1: Der Tipp auf die Folge der Fassung b (zwei gleichnamige Fassungen, der Titelweg wäre mehrdeutig): Das Seriendetail
    /// dieser Elternfassung öffnet. Rot: Der Zweig „Elternserie“ fehlt (dann folgt der Titelweg: kein Seriendetail).
    @Test func wr1TheTipOpensTheParentVersionOfTheEpisode() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        shown.tipEpisode("e-b1")
        #expect(shown.targets().series == "b")
    }

    /// WR2: Die Elternserie ist inzwischen gesperrt: Der Tipp liest den Sperrstand von jetzt und geht den heutigen Weg (kein
    /// Seriendetail der gesperrten Fassung). Rot: der Sperrstand vom Reihenbau statt von jetzt.
    @Test func wr2ALockedParentSeriesTakesTodaysPath() async throws {
        let (bed, shown) = try await prepare(gateOpen: true, pin: true)
        defer { bed.tearDown() }
        let pin = try #require(ParentalPIN("1234"))
        #expect(await bed.parental.verify(pin) == .verified)
        #expect(await bed.parental.closeLock(
            group: HiddenGroupKey(sourceID: bed.sourceID, kind: .series, groupTitle: "Serien DE"), isRecognized: false
        ))
        bed.parental.relock()
        shown.tipEpisode("e-b1")
        #expect(shown.targets().series == nil && shown.targets().episode == "e-b1")
    }

    /// WR4: Der Anbieter vergibt die Serien-Kennung der Elternfassung neu (die Katalogzeile `b` trägt eine andere
    /// Titel-Kennung als die gespeicherte der Folge): K1 greift wie im Blocklauf, der Tipp geht den heutigen Weg (kein Seriendetail
    /// der fremden Serie). Rot: Der Tipp liest die Elternserie nur über `channelLookupResult`, ohne K1.
    @Test func wr4AReusedParentKeyTakesTodaysPath() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        let seriesB = FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.streamID == "b" && $0.kindRawValue == "series" })
        let parent = try #require(try bed.container.mainContext.fetch(seriesB).first)
        parent.titleKey = "t:fremd"
        try bed.container.mainContext.save()
        shown.tipEpisode("e-b1")
        #expect(shown.targets().series == nil && shown.targets().episode == "e-b1")
    }

    /// WR5: Die Elternserie liegt in einer ausgeblendeten Kategorie: Sie vertritt nicht, der Tipp geht den heutigen Weg. Rot: wie WR4.
    @Test func wr5AParentInAHiddenCategoryTakesTodaysPath() async throws {
        let (bed, shown) = try await prepare(gateOpen: true)
        defer { bed.tearDown() }
        bed.container.mainContext.insert(HiddenGroup(sourceID: bed.sourceID, kind: .series, groupTitle: "Serien DE"))
        try bed.container.mainContext.save()
        shown.tipEpisode("e-b1")
        #expect(shown.targets().series == nil && shown.targets().episode == "e-b1")
    }

    /// WR3: Tor zu: der heutige Weg (der Titel ist mehrdeutig, also startet die Folge); kein Seriendetail der Elternfassung.
    @Test func wr3WithTheGateClosedTodaysPathApplies() async throws {
        let (bed, shown) = try await prepare(gateOpen: false)
        defer { bed.tearDown() }
        shown.tipEpisode("e-b1")
        #expect(shown.targets().series == nil && shown.targets().episode == "e-b1")
    }
}
#endif
