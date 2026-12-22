import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-979 PR 3: „Abspielen“ auf Serien-Folien der Start-Bühne — die Auflösung (Folge, Startart, Rückfall) ohne Oberfläche und
/// die Übernahme an der echten Startseite (Prüfung an der Schreibstelle).

/// Zähler und Schleuse für die Lesewege eines Tests.
final class StageSeriesPlayProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var loads = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var isOpen = true

    var loadCount: Int { lock.withLock { loads } }
    func countLoad() { lock.withLock { loads += 1 } }

    func close() { lock.withLock { isOpen = false } }
    func open() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isOpen = true
            defer { gate = nil }
            return gate
        }
        waiting?.resume()
    }
    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if isOpen { return true }
                gate = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

enum StageSeriesPlayFixtures {
    static let sourceID = UUID()

    static func info() -> XtreamSeriesInfo {
        XtreamSeriesInfo(info: nil, seasons: nil, episodesBySeasonNumber: [
            0: [XtreamEpisode(id: 900, episodeNum: 1, title: "Special", containerExtension: "mkv", season: 0)],
            2: [XtreamEpisode(id: 201, episodeNum: 1, title: "Z1", containerExtension: "mkv", season: 2)],
            1: [
                XtreamEpisode(id: 102, episodeNum: 2, title: "B", containerExtension: "mkv", season: 1),
                XtreamEpisode(id: 101, episodeNum: 1, title: "A", containerExtension: "mkv", season: 1)
            ]
        ])
    }

    static func snapshot(
        _ streamID: String, position: Double, duration: Double = 1_200, finished: Bool = false, age: TimeInterval = 0
    ) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: streamID, sourceID: sourceID, kind: .series, positionSeconds: position, durationSeconds: duration,
            updatedAt: Date(timeIntervalSince1970: 10_000 + age), finished: finished,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
    }

    static func row(_ streamID: String, season: Int, episode: Int) -> CachedChannelSnapshot {
        CachedChannelSnapshot(copying: CachedChannel(
            streamID: streamID, name: "Folge \(episode)", groupTitle: "Serien", kind: .series, sourceID: sourceID,
            seasonNumber: season, episodeNumber: episode
        ))
    }

    static func dependencies(
        list: XtreamSeriesInfo? = info(), loadList: (@Sendable () async throws -> XtreamSeriesInfo)? = nil,
        rows: [CachedChannelSnapshot] = [], progress: [String: WatchProgressSnapshot] = [:], readFails: Bool = false,
        timeout: Duration = .seconds(5), box: StageSeriesPlayProbeBox = StageSeriesPlayProbeBox(),
        cacheBox: StageSeriesPlayProbeBox? = nil
    ) -> StageSeriesPlayCoordinator.Dependencies {
        struct Failure: Error {}
        return StageSeriesPlayCoordinator.Dependencies(
            cachedList: { _, _ in
                await cacheBox?.pass()
                return list
            },
            loadList: { _, _ in
                box.countLoad()
                guard let loadList else { throw Failure() }
                return try await loadList()
            },
            directoryEpisodes: { _, _, _ in
                await box.pass()
                return rows
            },
            snapshots: { ids, _ in
                await box.pass()
                if readFails { throw Failure() }
                return progress.filter { ids.contains($0.key) }
            },
            netTimeout: timeout
        )
    }

    static var xtreamRequest: StageSeriesPlayCoordinator.Request {
        let channel = CachedChannelSnapshot(copying: CachedChannel(
            streamID: "xs-1", name: "Serie xs-1", kind: .series, sourceID: sourceID
        ))
        return .init(series: .xtream(channel), sourceID: sourceID, source: nil)
    }

    static var directoryRequest: StageSeriesPlayCoordinator.Request {
        let series = CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: "Serien", seriesKey: "ds-1", displayTitle: "Verzeichnis ds-1", logoURL: nil, episodeCount: 3
        )
        return .init(series: .directory(series), sourceID: sourceID, source: nil)
    }
}

@MainActor
@Suite(.serialized) struct StageSeriesPlayHostedTests {
    typealias Fixtures = StageSeriesPlayFixtures

    func play(_ outcome: StageSeriesPlayCoordinator.Outcome) -> StageSeriesPlayCoordinator.Target? {
        if case .play(let target) = outcome { target } else { nil }
    }

    // MARK: - Auflösung

    @Test func anXtreamSeriesWithoutProgressStartsSeasonOneEpisodeOneFromTheStoredList() async {
        let outcome = await StageSeriesPlayCoordinator.outcome(for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies())
        let target = play(outcome)
        #expect(target?.item.streamID == "101", "Staffel 1 Folge 1 (Special und Reihenfolge ignoriert): \(outcome)")
        #expect(target?.item.sourceID == Fixtures.sourceID && target?.item.parentSeriesStreamID == "xs-1")
        #expect(target?.resumePolicy == .fromStart && target?.progress == nil)
    }

    @Test func anOpenEpisodeIsResumedWithTheStartChoiceInputs() async {
        let progress = ["102": Fixtures.snapshot("102", position: 400)]
        let target = play(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(progress: progress)
        ))
        #expect(target?.item.streamID == "102")
        #expect(target?.resumePolicy == .automatic)
        #expect(PlaybackStartDecision.requiresChoice(for: target?.progress), "Die Startwahl braucht den Stand")
    }

    @Test func aFinishedEpisodeLeadsToTheNextAndALastFinishedOneOpensTheDetail() async {
        let first = ["101": Fixtures.snapshot("101", position: 1_200, finished: true)]
        let next = play(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(progress: first)
        ))
        #expect(next?.item.streamID == "102" && next?.resumePolicy == .fromStart)
        // E13: Der jüngste Abschluss liegt bei der letzten Folge: nichts zu spielen, das Seriendetail öffnet.
        let all = Dictionary(uniqueKeysWithValues: ["101", "102", "201"].enumerated().map {
            ($1, Fixtures.snapshot($1, position: 1_200, finished: true, age: Double($0)))
        })
        #expect(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(progress: all)
        ) == .openDetail)
    }

    @Test func theNewestActivityDecidesEvenWithAnOlderOpenEpisode() async {
        let progress = [
            "102": Fixtures.snapshot("102", position: 300, age: 1),
            "101": Fixtures.snapshot("101", position: 1_200, finished: true, age: 2)
        ]
        let target = play(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(progress: progress)
        ))
        #expect(target?.item.streamID == "102" && target?.resumePolicy == .fromStart && target?.progress == nil,
                "nach dem jüngsten Abschluss die Folge danach (von vorn), nicht Fortsetzen der älteren: \(String(describing: target))")
    }

    @Test func aDirectorySeriesTakesItsEpisodesFromTheCatalog() async {
        let rows = [Fixtures.row("m2", season: 1, episode: 2), Fixtures.row("m1", season: 1, episode: 1)]
        let fresh = play(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.directoryRequest, dependencies: Fixtures.dependencies(rows: rows)
        ))
        #expect(fresh?.item.streamID == "m1" && fresh?.item.seriesTitle == "Verzeichnis ds-1")
        let resumed = play(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.directoryRequest,
            dependencies: Fixtures.dependencies(rows: rows, progress: ["m2": Fixtures.snapshot("m2", position: 300)])
        ))
        #expect(resumed?.item.streamID == "m2" && resumed?.resumePolicy == .automatic)
    }

    @Test func everyFailureFallsBackToTheDetailNeverToSilence() async {
        // Keine gespeicherte Liste und das Laden scheitert (offline).
        #expect(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(list: nil)
        ) == .openDetail)
        // Lesefehler beim Fortschritt: nie als „kein Fortschritt“ gedeutet.
        #expect(await StageSeriesPlayCoordinator.outcome(
            for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(readFails: true)
        ) == .openDetail)
        // Leere Liste, nur Specials, leerer Katalog.
        let empty = XtreamSeriesInfo(info: nil, seasons: nil, episodesBySeasonNumber: [:])
        #expect(await StageSeriesPlayCoordinator.outcome(for: Fixtures.xtreamRequest, dependencies: Fixtures.dependencies(list: empty)) == .openDetail)
        #expect(await StageSeriesPlayCoordinator.outcome(for: Fixtures.directoryRequest, dependencies: Fixtures.dependencies()) == .openDetail)
    }

    @Test func aSlowNetworkListEndsAtTheTimeLimitAndOpensTheDetail() async {
        let dependencies = Fixtures.dependencies(
            list: nil, loadList: { try await Task.sleep(for: .seconds(30)); return Fixtures.info() }, timeout: .milliseconds(80)
        )
        let started = ContinuousClock.now
        var request = Fixtures.xtreamRequest
        request = .init(series: request.series, sourceID: request.sourceID, source: SourceSnapshot(
            copying: Source(kind: .xtream, displayName: "X", credentialRef: UUID())
        ))
        #expect(await StageSeriesPlayCoordinator.outcome(for: request, dependencies: dependencies) == .openDetail)
        #expect(ContinuousClock.now - started < .seconds(5), "Der Zeitdeckel greift")
    }

    @Test func aNetworkListIsUsedWhenNothingIsStored() async {
        let source = SourceSnapshot(copying: Source(kind: .xtream, displayName: "X", credentialRef: UUID()))
        let request = StageSeriesPlayCoordinator.Request(series: Fixtures.xtreamRequest.series, sourceID: Fixtures.sourceID, source: source)
        let target = play(await StageSeriesPlayCoordinator.outcome(
            for: request, dependencies: Fixtures.dependencies(list: nil, loadList: { Fixtures.info() })
        ))
        #expect(target?.item.streamID == "101")
    }

    @Test func theLabelReadNeverTouchesTheNetwork() async {
        let box = StageSeriesPlayProbeBox()
        let source = SourceSnapshot(copying: Source(kind: .xtream, displayName: "X", credentialRef: UUID()))
        let request = StageSeriesPlayCoordinator.Request(series: Fixtures.xtreamRequest.series, sourceID: Fixtures.sourceID, source: source)
        let none = await StageSeriesPlayCoordinator.labelSnapshot(for: request, dependencies: Fixtures.dependencies(list: nil, box: box))
        #expect(none == nil && box.loadCount == 0, "ohne gespeicherte Liste kein Abruf, Beschriftung „Abspielen“")
        let open = await StageSeriesPlayCoordinator.labelSnapshot(
            for: request, dependencies: Fixtures.dependencies(progress: ["102": Fixtures.snapshot("102", position: 400)])
        )
        #expect(PlaybackStartDecision.requiresChoice(for: open), "offene Folge: „Fortsetzen“")
        #expect(await StageSeriesPlayCoordinator.labelSnapshot(for: request, dependencies: Fixtures.dependencies()) == nil)
    }
}
#endif
