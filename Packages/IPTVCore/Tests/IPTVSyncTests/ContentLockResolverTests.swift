import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 6: Die Zielprüfung der harten Grenze. Das Alphabet: gesperrte Kategorie, erkannte
/// Erwachsenen-Kategorie, freigegebene erkannte Kategorie, einzeln gesperrter Sender, „alles
/// gesperrt" — gegen die Sitzungszustände (aus, offen, gesperrt, nicht lesbar).
@MainActor
struct ContentLockResolverTests {
    private let source = UUID()

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func channel(
        _ container: ModelContainer, id: String, name: String? = nil, kind: ChannelKind, group: String?
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name ?? id, groupTitle: group, kind: kind, sourceID: source
        ))
    }

    private func group(
        _ container: ModelContainer, kind: ChannelKind, title: String?, count: Int = 10, adult: Int = 0
    ) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: kind, groupTitle: title, channelCount: count, adultChannelCount: adult
        ))
    }

    private func key(_ kind: ChannelKind, _ title: String?) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func verdict(
        _ container: ModelContainer, _ target: ContentLockTarget, _ snapshot: ContentLockSnapshot
    ) async throws -> ContentLockVerdict {
        try container.mainContext.save()
        return await ContentLockResolver.make(modelContainer: container).verdict(for: target, snapshot: snapshot)
    }

    private func enforced(
        recognized: Bool = true, locked: Set<HiddenGroupKey> = [], exempt: Set<HiddenGroupKey> = [],
        channels: Set<LockedChannelKey> = []
    ) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: locked, exemptGroups: exempt, lockedChannels: channels
        )!)
    }

    private func movie(_ id: String) -> ContentLockTarget {
        .channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: id))
    }

    // MARK: - Alphabet über Detailseiten-Ziele

    @Test func lockedCategoryLocksItsItems() async throws {
        let container = try makeContainer()
        channel(container, id: "1", kind: .vod, group: "Privat")
        channel(container, id: "2", kind: .vod, group: "Kino")
        group(container, kind: .vod, title: "Privat")
        group(container, kind: .vod, title: "Kino")
        let snapshot = enforced(locked: [key(.vod, "Privat")])
        #expect(try await verdict(container, movie("1"), snapshot) == .locked)
        #expect(try await verdict(container, movie("2"), snapshot) == .allowed)
    }

    @Test func recognizedAdultCategoryIsLockedUnlessReleasedOrSwitchedOff() async throws {
        let container = try makeContainer()
        channel(container, id: "1", kind: .vod, group: "XXX Movies")
        group(container, kind: .vod, title: "XXX Movies")
        let adult = key(.vod, "XXX Movies")
        #expect(try await verdict(container, movie("1"), enforced()) == .locked)
        #expect(try await verdict(container, movie("1"), enforced(exempt: [adult])) == .allowed)
        #expect(try await verdict(container, movie("1"), enforced(recognized: false)) == .allowed)
        // Eine Freigabe hebt nur die Erkennung auf, nie eine ausdrückliche Sperre.
        #expect(try await verdict(container, movie("1"), enforced(locked: [adult], exempt: [adult])) == .locked)
    }

    @Test func singleLockedChannelIsLockedInAnOpenCategory() async throws {
        let container = try makeContainer()
        channel(container, id: "7", kind: .live, group: "Sport")
        channel(container, id: "8", kind: .live, group: "Sport")
        group(container, kind: .live, title: "Sport")
        let locked = LockedChannelKey(sourceID: source, kind: .live, streamID: "7")
        let snapshot = enforced(channels: [locked])
        let live: (String) -> ContentLockTarget = {
            .playable(sourceID: source, kind: .live, streamID: $0, groupTitle: "Sport", seriesTitle: nil)
        }
        #expect(try await verdict(container, live("7"), snapshot) == .locked)
        #expect(try await verdict(container, live("8"), snapshot) == .allowed)
    }

    @Test func sessionStateAlphabet() async throws {
        let container = try makeContainer()
        channel(container, id: "1", kind: .vod, group: "XXX")
        group(container, kind: .vod, title: "XXX")
        #expect(try await verdict(container, movie("1"), .off) == .allowed)
        #expect(try await verdict(container, movie("1"), .unlocked) == .allowed)
        #expect(try await verdict(container, movie("1"), .lockEverything) == .locked)
        #expect(try await verdict(container, movie("1"), enforced()) == .locked)
    }

    // MARK: - Fail-closed

    @Test func missingRowIsLockedWhenTheLockApplies() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "Kino")
        #expect(try await verdict(container, movie("404"), enforced()) == .locked)
        // Ohne greifende Sperre kein Katalogzugriff und keine Sperre.
        #expect(try await verdict(container, movie("404"), .unlocked) == .allowed)
        #expect(try await verdict(container, movie("404"), enforced(recognized: false)) == .allowed)
    }

    @Test func duplicateRowsAreLockedIfAnyCategoryIsLocked() async throws {
        let container = try makeContainer()
        channel(container, id: "5", kind: .vod, group: "Kino")
        channel(container, id: "5", kind: .vod, group: "Privat")
        group(container, kind: .vod, title: "Kino")
        group(container, kind: .vod, title: "Privat")
        #expect(try await verdict(container, movie("5"), enforced(locked: [key(.vod, "Privat")])) == .locked)
    }

    @Test func emptyGroupTitleIsTheSameBucketAsNil() async throws {
        let container = try makeContainer()
        channel(container, id: "9", kind: .vod, group: "")
        group(container, kind: .vod, title: nil)
        #expect(try await verdict(container, movie("9"), enforced(locked: [key(.vod, nil)])) == .locked)
    }

    // MARK: - Gruppenansichten

    @Test func groupTargetNeedsNoRowAndUsesTheGroupRows() async throws {
        let container = try makeContainer()
        group(container, kind: .series, title: "Erotik Serien")
        group(container, kind: .series, title: "Krimi")
        #expect(try await verdict(container, .group(key(.series, "Erotik Serien")), enforced()) == .locked)
        #expect(try await verdict(container, .group(key(.series, "Krimi")), enforced()) == .allowed)
        #expect(try await verdict(container, .group(key(.series, "Krimi")), .lockEverything) == .locked)
    }

    @Test func providerMajorityMarksTheGroupAsAdult() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "Spezial", count: 10, adult: 8)
        #expect(try await verdict(container, .group(key(.vod, "Spezial")), enforced()) == .locked)
    }

    // MARK: - Player

    @Test func playableUsesTheKnownGroupWithoutARow() async throws {
        let container = try makeContainer()
        group(container, kind: .live, title: "Adult Only")
        let target = ContentLockTarget.playable(
            sourceID: source, kind: .live, streamID: "x", groupTitle: "Adult Only", seriesTitle: nil
        )
        #expect(try await verdict(container, target, enforced()) == .locked)
    }

    @Test func xtreamEpisodeResolvesItsSeriesByTitle() async throws {
        let container = try makeContainer()
        channel(container, id: "100", name: "Heimliche Serie", kind: .series, group: "Erotik Serien")
        channel(container, id: "101", name: "Krimiserie", kind: .series, group: "Krimi")
        group(container, kind: .series, title: "Erotik Serien")
        group(container, kind: .series, title: "Krimi")
        let episode: (String) -> ContentLockTarget = {
            .playable(sourceID: source, kind: .series, streamID: "9999", groupTitle: nil, seriesTitle: $0)
        }
        #expect(try await verdict(container, episode("Heimliche Serie"), enforced()) == .locked)
        #expect(try await verdict(container, episode("Krimiserie"), enforced()) == .allowed)
        // Fehlt die Serie, bleibt die Folge verborgen, solange die Sperre greift.
        #expect(try await verdict(container, episode("Unbekannt"), enforced()) == .locked)
    }

    @Test func oldDownloadWithoutRowOrGroupStaysPlayable() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "Kino")
        let download = ContentLockTarget.playable(
            sourceID: source, kind: .vod, streamID: "alt", groupTitle: nil, seriesTitle: nil,
            allowsMissingRow: true
        )
        #expect(try await verdict(container, download, enforced()) == .allowed)
        // Alles andere bleibt fail-closed.
        #expect(try await verdict(container, download, .lockEverything) == .locked)
        // Mit Katalogzeile in gesperrter Kategorie sperrt auch ein Download.
        channel(container, id: "neu", kind: .vod, group: "XXX")
        group(container, kind: .vod, title: "XXX")
        let withRow = ContentLockTarget.playable(
            sourceID: source, kind: .vod, streamID: "neu", groupTitle: nil, seriesTitle: nil,
            allowsMissingRow: true
        )
        #expect(try await verdict(container, withRow, enforced()) == .locked)
        // Ein Online-Ziel ohne Zeile bleibt gesperrt.
        let online = ContentLockTarget.playable(
            sourceID: source, kind: .vod, streamID: "alt", groupTitle: nil, seriesTitle: nil
        )
        #expect(try await verdict(container, online, enforced()) == .locked)
    }

    // MARK: - Serienfallback: eindeutig oder gesperrt

    private func episode(_ title: String) -> ContentLockTarget {
        .playable(sourceID: source, kind: .series, streamID: "9999", groupTitle: nil, seriesTitle: title)
    }

    @Test func twoDifferentSeriesWithTheSameNameAreNeverAllowed() async throws {
        let container = try makeContainer()
        channel(container, id: "1", name: "Doppelt", kind: .series, group: "Krimi")
        channel(container, id: "2", name: "Doppelt", kind: .series, group: "Erotik Serien")
        group(container, kind: .series, title: "Krimi")
        group(container, kind: .series, title: "Erotik Serien")
        #expect(try await verdict(container, episode("Doppelt"), enforced()) == .locked)
        // Auch zwei harmlose Treffer sind nicht eindeutig: Ohne eigene Zeile der Folge ist nichts belegt.
        let other = try makeContainer()
        channel(other, id: "1", name: "Zwilling", kind: .series, group: "Krimi")
        channel(other, id: "2", name: "Zwilling", kind: .series, group: "Drama")
        group(other, kind: .series, title: "Krimi")
        group(other, kind: .series, title: "Drama")
        #expect(try await verdict(other, episode("Zwilling"), enforced()) == .locked)
    }

    @Test func moreThanTheCapHitsWithOneLockedCategoryAreNeverAllowed() async throws {
        let container = try makeContainer()
        group(container, kind: .series, title: "Krimi")
        group(container, kind: .series, title: "Erotik Serien")
        for index in 0..<12 {
            channel(container, id: "k\(index)", name: "Viele", kind: .series, group: "Krimi")
        }
        channel(container, id: "x", name: "Viele", kind: .series, group: "Erotik Serien")
        #expect(try await verdict(container, episode("Viele"), enforced()) == .locked)
    }

    @Test func aSingleCandidateDecidesByItsCategory() async throws {
        let container = try makeContainer()
        channel(container, id: "1", name: "Einzig", kind: .series, group: "Krimi")
        group(container, kind: .series, title: "Krimi")
        #expect(try await verdict(container, episode("Einzig"), enforced()) == .allowed)
        #expect(try await verdict(container, episode("Einzig"), enforced(locked: [key(.series, "Krimi")])) == .locked)
    }

    @Test func anAmbiguousEpisodeOfAnOldDownloadIsStillLocked() async throws {
        let container = try makeContainer()
        channel(container, id: "1", name: "Doppelt", kind: .series, group: "Krimi")
        channel(container, id: "2", name: "Doppelt", kind: .series, group: "Drama")
        let download = ContentLockTarget.playable(
            sourceID: source, kind: .series, streamID: "9999", groupTitle: nil, seriesTitle: "Doppelt",
            allowsMissingRow: true
        )
        #expect(try await verdict(container, download, enforced()) == .locked)
    }

    // MARK: - Ausführung abseits des Hauptakteurs

    @Test func theBackgroundFactoryRunsOffTheMainThread() async throws {
        let container = try makeContainer()
        let resolver = await ContentLockResolver.makeBackground(modelContainer: container)
        #expect(await resolver.executesOnMainThread() == false)
    }

    @Test func playableWithoutASourceHasNoCategory() async throws {
        let container = try makeContainer()
        let target = ContentLockTarget.playable(
            sourceID: nil, kind: .vod, streamID: "lokal", groupTitle: nil, seriesTitle: nil
        )
        #expect(try await verdict(container, target, enforced()) == .allowed)
    }

    @Test func wholeSeriesSetsOfOtherSourcesDoNotLeakIn() async throws {
        let container = try makeContainer()
        let other = UUID()
        container.mainContext.insert(CachedChannel(
            streamID: "1", name: "1", groupTitle: "XXX", kind: .vod, sourceID: other
        ))
        container.mainContext.insert(CachedChannelGroup(
            sourceID: other, kind: .vod, groupTitle: "XXX", channelCount: 10, adultChannelCount: 0
        ))
        group(container, kind: .vod, title: "Kino")
        channel(container, id: "1", kind: .vod, group: "Kino")
        #expect(try await verdict(container, movie("1"), enforced()) == .allowed)
    }
}
