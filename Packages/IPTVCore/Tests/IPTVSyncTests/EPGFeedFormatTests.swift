import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2: „Nur ein formal gültiger XMLTV-Feed darf den Marker
/// umschalten. Fehler an der Parsergrenze sind typisiert, Speicher bleibt beim Parsen gedeckelt."
@Suite struct EPGFeedFormatTests {
    private struct StoreFailure: Error {}

    /// `count` Sendungen im Minutenabstand — alle innerhalb der 7-Tage-Vorschau, damit das erste
    /// Zwischenspeichern (alle 2.000 Sendungen) sicher erreicht wird. Ohne schließendes `</tv>`, wenn
    /// `closed` falsch ist.
    private func denseFeed(count: Int, closed: Bool = true) -> String {
        var feed = "<tv>"
        for index in 0..<count {
            let start = EPGExternalFixtures.now.addingTimeInterval(60 + Double(index) * 60)
            feed += "<programme start=\"\(EPGExternalFixtures.xmltvDate(start))\" "
            feed += "stop=\"\(EPGExternalFixtures.xmltvDate(start.addingTimeInterval(60)))\" channel=\"ex.de\">"
            feed += "<title>Neu \(index)</title></programme>"
        }
        return feed + (closed ? "</tv>" : "<programme")
    }

    /// Ein Bestand mit zwei lesbaren Sendungen, über dem der nächste Abruf landet.
    private func existingStore() async throws -> (ExternalEPGFixture, UUID?) {
        let fx = try await ExternalEPGFixture()
        let first = try await fx.refresher(guard: fx.cache.orderCheck) { _, _ in
            try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Alt"))
        }.refreshEPGSource(entryID: fx.entryID)
        #expect(first == .updated(count: 2, truncated: false))
        return (fx, try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration)
    }

    private func refresh(_ fx: ExternalEPGFixture, payload: String) async throws -> EPGRefreshOutcome {
        try await fx.refresher(guard: fx.cache.orderCheck) { _, _ in try EPGExternalFixtures.downloaded(payload) }
            .refreshEPGSource(entryID: fx.entryID)
    }

    @Test func wellFormedForeignXMLWithHTTP200LeavesMarkerAndProgrammesUnchanged() async throws {
        let (fx, marker) = try await existingStore()
        let page = "<?xml version=\"1.0\"?><html><head><title>Fehler</title></head><body>Nicht gefunden</body></html>"

        #expect(try await refresh(fx, payload: page) == .failed(.notXMLTV))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .notXMLTV)
    }

    @Test func syntacticallyBrokenXMLIsNotXMLTV() async throws {
        let (fx, marker) = try await existingStore()
        let broken = "<tv><programme start=\"20260801100000 +0000\" channel=\"ex.de\"><title>Ohne Ende"

        #expect(try await refresh(fx, payload: broken) == .failed(.notXMLTV))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
    }

    /// **Festgelegt:** Ein gültiger, leerer XMLTV-Feed (`<tv></tv>`) ist ein Erfolg und schaltet um
    /// (Plan §4.5: „der Umschwenk ersetzt erst bei Erfolg"). Er ist eine formal korrekte Aussage der
    /// Quelle — „keine Sendungen" —, kein Formatfehler; anders als eine Fehlerseite, die die
    /// Wurzelprüfung abfängt.
    @Test func aValidEmptyXMLTVFeedIsASuccessAndSwaps() async throws {
        let (fx, marker) = try await existingStore()

        #expect(try await refresh(fx, payload: "<?xml version=\"1.0\"?><tv generator-info-name=\"x\"></tv>")
                == .updated(count: 0, truncated: false))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration != marker)
        #expect(try await fx.titles(sourceID: fx.entryID).isEmpty)
    }

    @Test func aRealStoreFailureIsWrite() async throws {
        let (fx, marker) = try await existingStore()
        // 2.000 Sendungen erreichen das erste Zwischenspeichern; dort wirft die Naht.
        let feed = denseFeed(count: 2_000)

        let outcome = try await ChannelCacheRepository.$programmeBatchSaveHookForTest.withValue(
            { throw StoreFailure() }, operation: { try await refresh(fx, payload: feed) }
        )

        #expect(outcome == .failed(.write))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
    }

    /// Kaputtes XML **nach** einem gescheiterten Zwischenspeichern: Die eigentliche Ursache ist der
    /// Speicherfehler, nicht das Format.
    @Test func aStoreFailureWinsOverALaterSyntaxError() async throws {
        let (fx, _) = try await existingStore()
        let feed = denseFeed(count: 2_001, closed: false)

        let outcome = try await ChannelCacheRepository.$programmeBatchSaveHookForTest.withValue(
            { throw StoreFailure() }, operation: { try await refresh(fx, payload: feed) }
        )

        #expect(outcome == .failed(.write))
    }

    /// Textstücke und CDATA über einem kleinen injizierten Deckel: gespeichert wird der gekürzte
    /// Text; der Parser sammelt nie mehr als den größeren der beiden Deckel.
    @Test func chunkedTextAndCDATAAreClippedUnderASmallLimit() async throws {
        let fx = try await ExternalEPGFixture()
        var limits = EPGExternalLimits.standard
        limits.titleLength = 4
        limits.descriptionLength = 9
        let pieces = String(repeating: "a&amp;", count: 10_000)
        let long = String(repeating: "z", count: 100_000)
        let start = EPGExternalFixtures.xmltvDate(EPGExternalFixtures.now.addingTimeInterval(60))
        let stop = EPGExternalFixtures.xmltvDate(EPGExternalFixtures.now.addingTimeInterval(660))
        let feed = """
        <tv><programme start="\(start)" stop="\(stop)" channel="ex.de">
          <title>\(pieces)</title><desc><![CDATA[\(long)]]></desc>
        </programme></tv>
        """

        let outcome = try await fx.refresher(guard: fx.cache.orderCheck, limits: limits) { _, _ in
            try EPGExternalFixtures.downloaded(feed)
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .updated(count: 1, truncated: false))
        let stored = try #require(try await fx.cache.programmes(sourceID: fx.entryID).first)
        #expect(stored.title == "a&a&")
        #expect(stored.desc == String(repeating: "z", count: 9))
        let run = ChannelCacheRepository.FeedStreamRun(
            sourceID: fx.entryID, generation: UUID(), batchSize: 1, onBatch: nil, retainingFrom: nil,
            external: EPGExternalStreamRules(limits: limits, now: EPGExternalFixtures.now)
        )
        #expect(run.parseOptions.maxTextCharacters == 9)
        #expect(run.parseOptions.requiresTVRoot)
    }

    @Test func providerFeedsKeepTheDefaultParserOptions() {
        let run = ChannelCacheRepository.FeedStreamRun(
            sourceID: UUID(), generation: UUID(), batchSize: 1, onBatch: nil, retainingFrom: nil
        )
        #expect(run.parseOptions == .init())
    }

    // MARK: - Sendungsdeckel: bis zum Ende prüfen (Nutzerentscheid)

    private func cappedRefresh(_ fx: ExternalEPGFixture, payload: String) async throws -> EPGRefreshOutcome {
        var limits = EPGExternalLimits.standard
        limits.programmeCount = 2
        return try await fx.refresher(guard: fx.cache.orderCheck, limits: limits) { _, _ in
            try EPGExternalFixtures.downloaded(payload)
        }.refreshEPGSource(entryID: fx.entryID)
    }

    @Test func aSyntaxErrorAfterTheFirstExcessProgrammeKeepsTheOldStateAndIsNotXMLTV() async throws {
        let (fx, marker) = try await existingStore()
        var feed = EPGExternalFixtures.xmltv(count: 3, titlePrefix: "Neu")
        feed.removeLast("</tv>".count)
        feed += "<programme start=\"kaputt"

        #expect(try await cappedRefresh(fx, payload: feed) == .failed(.notXMLTV))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
    }

    @Test func aWellFormedFeedOverTheCapIsStillTakenOverTruncated() async throws {
        let (fx, marker) = try await existingStore()
        let feed = EPGExternalFixtures.xmltv(count: 5, titlePrefix: "Neu")

        #expect(try await cappedRefresh(fx, payload: feed) == .updated(count: 2, truncated: true))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration != marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Neu 0", "Neu 1"])
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .truncated)
    }

    /// Ab dem Deckel ist auch `onChannel` stumm. Eine Senderdefinition nach der ersten
    /// überzähligen Sendung bringt weder Namen noch Logo in den Bestand; die frühe Definition bleibt.
    @Test func aChannelDefinitionAfterTheCapIsNotTakenOver() async throws {
        let fx = try await ExternalEPGFixture()
        let programmes = EPGExternalFixtures.xmltv(count: 3, titlePrefix: "Neu")
            .replacingOccurrences(of: "<tv>\n", with: "")
            .replacingOccurrences(of: "</tv>", with: "")
        let feed = """
        <tv>
        <channel id="ex.de"><display-name>Ex</display-name></channel>
        \(programmes)
        <channel id="ex.de"><display-name>Spaet</display-name><icon src="https://logo.example.test/ex.png"/></channel>
        </tv>
        """

        #expect(try await cappedRefresh(fx, payload: feed) == .updated(count: 2, truncated: true))
        let id: UUID? = fx.entryID
        let names = try ModelContext(fx.container).fetch(
            FetchDescriptor<CachedEPGChannelName>(predicate: #Predicate { $0.sourceID == id })
        ).map(\.displayName)
        let icons = try ModelContext(fx.container).fetchCount(
            FetchDescriptor<CachedEPGChannelIcon>(predicate: #Predicate { $0.sourceID == id })
        )
        #expect(names.count == 1, "nur der Name der frühen Definition")
        #expect(!names.contains { $0.lowercased().contains("spaet") })
        #expect(icons == 0, "das Logo der späten Definition wird nicht übernommen")
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Neu 0", "Neu 1"])
    }

    /// Gegenprobe: Dieselbe späte Definition VOR dem Deckel wird übernommen.
    @Test func theSameChannelDefinitionBeforeTheCapIsTakenOver() async throws {
        let fx = try await ExternalEPGFixture()
        let programmes = EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Neu")
            .replacingOccurrences(of: "<tv>\n", with: "")
            .replacingOccurrences(of: "</tv>", with: "")
        let feed = """
        <tv>
        <channel id="ex.de"><display-name>Ex</display-name></channel>
        \(programmes)
        <channel id="ex.de"><display-name>Spaet</display-name><icon src="https://logo.example.test/ex.png"/></channel>
        </tv>
        """

        #expect(try await cappedRefresh(fx, payload: feed) == .updated(count: 2, truncated: false))
        let id: UUID? = fx.entryID
        #expect(try ModelContext(fx.container).fetchCount(
            FetchDescriptor<CachedEPGChannelName>(predicate: #Predicate { $0.sourceID == id })
        ) == 2)
        #expect(try ModelContext(fx.container).fetchCount(
            FetchDescriptor<CachedEPGChannelIcon>(predicate: #Predicate { $0.sourceID == id })
        ) == 1)
    }
}
