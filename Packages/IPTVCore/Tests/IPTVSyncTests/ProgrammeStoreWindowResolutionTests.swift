import Testing
import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Gemeinsame Auflösung von Liste und Raster, Beschreibung nachladen (B-878 B2).
@Suite struct ProgrammeStoreWindowResolutionTests {
    // MARK: - Gemeinsame Auflösung

    private struct FeedChannel {
        let id: String
        let name: String
        let title: String
        let from: String
        let to: String
    }

    private func feed(_ channels: [FeedChannel]) -> Data {
        let sender = channels.map {
            "<channel id=\"\($0.id)\"><display-name>\($0.name)</display-name></channel>"
        }.joined()
        let programme = channels.map {
            """
            <programme channel="\($0.id)" start="\($0.from) +0000" stop="\($0.to) +0000">
            <title>\($0.title)</title></programme>
            """
        }.joined()
        return Data("<tv>\(sender)\(programme)</tv>".utf8)
    }

    private func importFeed(_ data: Data, sourceID: UUID, container: ModelContainer) async throws {
        let url = URL.temporaryDirectory.appending(path: "epg-\(UUID().uuidString).xml")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let cache = ChannelCacheRepository.make(modelContainer: container)
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [url])
    }

    /// Liste und Raster müssen für JEDE Lookup-Form dasselbe Programm liefern.
    @Test func nowNextAndTheWindowResolveEveryLookupFormIdentically() async throws {
        let fx = try WindowFixture()
        let (container, sourceID, store) = (fx.container, fx.sourceID, fx.store)
        // Feed-Zeit 22:00-23:00 UTC; `now` = 22:15.
        try await importFeed(
            feed([
                FeedChannel(id: "das.erste.de", name: "Das Erste", title: "Per Kennung", from: "20231114220000", to: "20231114230000"),
                FeedChannel(id: "feed-name", name: "Sport One", title: "Per Name", from: "20231114220000", to: "20231114230000"),
                FeedChannel(id: "feed-tvg", name: "Doku Plus", title: "Per tvg-name", from: "20231114220000", to: "20231114230000")
            ]),
            sourceID: sourceID, container: container
        )

        let forms: [(LiveProgrammeLayout.ChannelLookup, expected: String)] = [
            (LiveProgrammeLayout.channelLookup(tvgID: "DAS.ERSTE.DE", name: "x", shiftSeconds: nil)!, "Per Kennung"),
            (LiveProgrammeLayout.channelLookup(tvgID: "kaputt", name: "Sport One", shiftSeconds: nil)!, "Per Name"),
            (LiveProgrammeLayout.channelLookup(tvgID: nil, name: "Sport One", shiftSeconds: nil)!, "Per Name"),
            (LiveProgrammeLayout.channelLookup(tvgID: "kaputt", name: "UK: Doku", epgName: "Doku Plus", shiftSeconds: nil)!,
             "Per tvg-name"),
            (LiveProgrammeLayout.channelLookup(tvgID: "gibt-es-nicht", name: "Nirgends", shiftSeconds: nil)!, "")
        ]
        let now = Date(timeIntervalSince1970: 1_699_999_200 + 15 * 60)
        let window = now.addingTimeInterval(-3600)..<now.addingTimeInterval(7200)
        let result = try await store.programmes(
            lookups: forms.map(\.0), sourceID: sourceID, window: window, resolvingAt: now
        )
        for (form, expected) in forms {
            let listTitle = try await store.nowNext(
                tvgID: form.queryTVGID ?? "", channelNames: form.channelNames, sourceID: sourceID, at: now
            ).now?.title
            let gridTitle = result.lanes[form]?.first { $0.start <= now && now < $0.stop }?.title
            #expect(listTitle == (expected.isEmpty ? nil : expected), "Liste für \(form)")
            #expect(gridTitle == listTitle, "Raster für \(form) weicht von der Liste ab")
        }
    }

    /// Rohkennungs-Rückfall: Alt-Caches behalten die nicht normalisierte Kennung bis zum nächsten
    /// gelungenen Import. (Eigener Test ohne Import — dieser würde die generationslose Zeile
    /// als Abfall räumen.)
    @Test func aLegacyRawIdentifierIsResolvedIdenticallyByBothPaths() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        try await fx.insert(.init(id: "  RAW.ID  ", title: "Per Rohkennung", from: -10, to: 40, sourceID: sourceID))
        let key = LiveProgrammeLayout.channelLookup(tvgID: "  RAW.ID  ", name: "y", shiftSeconds: nil)!
        let now = fx.at(5)
        let grid = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(-60)..<fx.at(120), resolvingAt: now
        )
        let list = try await store.nowNext(
            tvgID: "  RAW.ID  ", channelNames: key.channelNames, sourceID: sourceID, at: now
        )
        #expect(list.now?.title == "Per Rohkennung")
        #expect(fx.titles(grid.lanes[key]) == ["Per Rohkennung"])
    }

    /// Die Kennung hat nur Vergangenes im Fenster, der Name ein laufendes Programm: Beide Wege
    /// müssen den Namen wählen (vorher hätte das Raster bei „leerem Fenster" nicht weiterprobiert,
    /// aber auch umgekehrt nicht die Vergangenheit der Kennung bevorzugen dürfen).
    @Test func aChannelWhoseIdentifierHasOnlyThePastFallsThroughToTheNameInBothPaths() async throws {
        let fx = try WindowFixture()
        let (container, sourceID, store) = (fx.container, fx.sourceID, fx.store)
        try await importFeed(
            feed([
                FeedChannel(id: "alt", name: "Alt", title: "Gestern", from: "20231114190000", to: "20231114200000"),
                FeedChannel(id: "aktuell", name: "Sport One", title: "Läuft", from: "20231114220000", to: "20231114230000")
            ]),
            sourceID: sourceID, container: container
        )
        let key = LiveProgrammeLayout.channelLookup(tvgID: "alt", name: "Sport One", shiftSeconds: nil)!
        let now = Date(timeIntervalSince1970: 1_699_999_200 + 15 * 60)
        let window = now.addingTimeInterval(-4 * 3600)..<now.addingTimeInterval(7200)
        let grid = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: window, resolvingAt: now
        )
        let list = try await store.nowNext(
            tvgID: "alt", channelNames: ["Sport One"], sourceID: sourceID, at: now
        )
        #expect(list.now?.title == "Läuft")
        #expect(fx.titles(grid.lanes[key]) == ["Läuft"])
    }

    /// Hat KEIN Kandidat Laufendes oder Kommendes, zeigt das Raster die Vergangenheit der Kennung.
    @Test func withoutAnyCurrentProgrammeTheGridStillShowsThePast() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        try await fx.insert(.init(id: "a", title: "Vorbei", from: -50, to: -20, sourceID: sourceID))
        let key = fx.lookup("a")
        let grid = try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(-120)..<fx.at(60), resolvingAt: fx.at(0)
        )
        let list = try await store.nowNext(tvgID: "a", sourceID: sourceID, at: fx.at(0))
        #expect(list.now == nil && list.next == nil)
        #expect(fx.titles(grid.lanes[key]) == ["Vorbei"])
    }

    // MARK: - Beschreibung

    @Test func theDescriptionIsReadForOneProgramme() async throws {
        let fx = try WindowFixture()
        let (sourceID, store) = (fx.sourceID, fx.store)
        try await fx.insert(.init(id: "a", title: "Film", from: 0, to: 60, desc: "  Ein langer Text.  ", sourceID: sourceID))
        try await fx.insert(.init(id: "a", title: "Ohne", from: 60, to: 120, sourceID: sourceID))
        let key = fx.lookup("a")
        let channel = try #require(try await store.programmes(
            lookups: [key], sourceID: sourceID, window: fx.at(-60)..<fx.at(200), resolvingAt: fx.at(5)
        ).channels[key])
        let film = GridProgramme(title: "Film", start: fx.at(0), stop: fx.at(60))
        let ohne = GridProgramme(title: "Ohne", start: fx.at(60), stop: fx.at(120))
        let unbekannt = GridProgramme(title: "Film", start: fx.at(5), stop: fx.at(60))
        #expect(try await store.programmeDescription(channel: channel, programme: film, sourceID: sourceID)
                == "Ein langer Text.")
        #expect(try await store.programmeDescription(channel: channel, programme: ohne, sourceID: sourceID) == nil)
        #expect(try await store.programmeDescription(channel: channel, programme: unbekannt, sourceID: sourceID) == nil)
    }

    @Test func theDescriptionResolvesThroughTheSameFallbacks() async throws {
        let fx = try WindowFixture()
        let (container, sourceID, store) = (fx.container, fx.sourceID, fx.store)
        try await importFeed(
            Data("""
            <tv><channel id="feed-1"><display-name>Sport One</display-name></channel>
            <programme channel="feed-1" start="20231114220000 +0000" stop="20231114230000 +0000">
            <title>Länderspiel</title><desc>Live aus dem Stadion</desc></programme></tv>
            """.utf8),
            sourceID: sourceID, container: container
        )
        let key = LiveProgrammeLayout.channelLookup(tvgID: "kaputt", name: "Sport One", shiftSeconds: nil)!
        let programme = GridProgramme(
            title: "Länderspiel",
            start: Date(timeIntervalSince1970: 1_699_999_200),
            stop: Date(timeIntervalSince1970: 1_699_999_200 + 3600)
        )
        let window = programme.start.addingTimeInterval(-3600)..<programme.stop.addingTimeInterval(3600)
        let channel = try #require(try await store.programmes(
            lookups: [key], sourceID: sourceID, window: window,
            resolvingAt: programme.start.addingTimeInterval(60)
        ).channels[key])
        #expect(try await store.programmeDescription(channel: channel, programme: programme, sourceID: sourceID)
                == "Live aus dem Stadion")
    }

    // MARK: - Beschreibung folgt der aufgelösten Identität

    /// A hat nur die vergangene „Nachrichten", der Name führt zu B mit derselben vergangenen
    /// Sendung UND einer laufenden. Um 12:00 wählt das Raster B — die Beschreibung muss B gehören.
    private func conflictFeed(descriptionOfA: String?) -> Data {
        let aDesc = descriptionOfA.map { "<desc>\($0)</desc>" } ?? ""
        return Data("""
        <tv>
        <channel id="a"><display-name>Alpha</display-name></channel>
        <channel id="b"><display-name>Sport One</display-name></channel>
        <programme channel="a" start="20231114100000 +0000" stop="20231114103000 +0000">
        <title>Nachrichten</title>\(aDesc)</programme>
        <programme channel="b" start="20231114100000 +0000" stop="20231114103000 +0000">
        <title>Nachrichten</title><desc>Text von B</desc></programme>
        <programme channel="b" start="20231114113000 +0000" stop="20231114130000 +0000">
        <title>Läuft</title></programme>
        </tv>
        """.utf8)
    }

    private struct ConflictRead {
        let fx: WindowFixture
        let channel: ResolvedChannel
        let past: GridProgramme
    }

    private func conflictRead(
        descriptionOfA: String?
    ) async throws -> ConflictRead {
        let fx = try WindowFixture()
        try await importFeed(conflictFeed(descriptionOfA: descriptionOfA), sourceID: fx.sourceID, container: fx.container)
        let key = LiveProgrammeLayout.channelLookup(tvgID: "a", name: "Sport One", shiftSeconds: nil)!
        let midnight = Date(timeIntervalSince1970: 1_699_920_000)
        let read = try await fx.store.programmes(
            lookups: [key], sourceID: fx.sourceID,
            window: midnight..<midnight.addingTimeInterval(86_400),
            resolvingAt: midnight.addingTimeInterval(12 * 3600)
        )
        // Das Raster hat B gewählt: die laufende Sendung steht in der Spur.
        #expect(read.lanes[key]?.map(\.title).contains("Läuft") == true)
        let past = try #require(read.lanes[key]?.first { $0.title == "Nachrichten" })
        return ConflictRead(fx: fx, channel: try #require(read.channels[key]), past: past)
    }

    @Test func theDescriptionBelongsToTheChannelTheGridResolvedTo() async throws {
        let read = try await conflictRead(descriptionOfA: "Text von A")
        let text = try await read.fx.store.programmeDescription(
            channel: read.channel, programme: read.past, sourceID: read.fx.sourceID
        )
        #expect(text == "Text von B")
    }

    @Test func theDescriptionStaysBEvenWhenAHasNoText() async throws {
        let read = try await conflictRead(descriptionOfA: nil)
        let text = try await read.fx.store.programmeDescription(
            channel: read.channel, programme: read.past, sourceID: read.fx.sourceID
        )
        #expect(text == "Text von B")
    }

    @Test func aVanishedProgrammeYieldsNilAndNeverFallsBackToAnotherChannel() async throws {
        let read = try await conflictRead(descriptionOfA: "Text von A")
        let (fx, channel) = (read.fx, read.channel)
        let gone = GridProgramme(
            title: "Verschwunden",
            start: Date(timeIntervalSince1970: 1_699_920_000 + 36_000),
            stop: Date(timeIntervalSince1970: 1_699_920_000 + 37_800)
        )
        #expect(try await fx.store.programmeDescription(channel: channel, programme: gone, sourceID: fx.sourceID) == nil)
        // Gleiche Zeiten wie A/B-Nachrichten, anderer Titel: ebenfalls nichts.
        let wrongTitle = GridProgramme(title: "Anders", start: gone.start, stop: gone.stop)
        #expect(try await fx.store.programmeDescription(channel: channel, programme: wrongTitle, sourceID: fx.sourceID) == nil)
    }
}
