import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 2: Kodierung und interne DTD am Eingang externer Feeds.
@Suite struct EPGFeedEncodingScanTests {
    private func file(_ data: Data) throws -> URL { try EPGExternalFixtures.downloaded(data: data) }

    private func latin1(_ text: String) -> Data { text.data(using: .isoLatin1)! }

    /// Ein Bestand mit zwei Sendungen und der Abruf darüber mit `payload`.
    private func refresh(
        over payload: Data, cdataLimit: Int = EPGExternalLimits.standard.cdataSectionBytes
    ) async throws -> RefreshResult {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.refresher(guard: fx.cache.orderCheck) { _, _ in
            try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Alt"))
        }.refreshEPGSource(entryID: fx.entryID)
        let marker = try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration
        var limits = EPGExternalLimits.standard
        limits.cdataSectionBytes = cdataLimit
        let outcome = try await fx.refresher(guard: fx.cache.orderCheck, limits: limits) { _, _ in
            try EPGExternalFixtures.downloaded(data: payload)
        }.refreshEPGSource(entryID: fx.entryID)
        return RefreshResult(fx: fx, marker: marker, outcome: outcome)
    }

    private struct RefreshResult {
        let fx: ExternalEPGFixture
        let marker: UUID?
        let outcome: EPGRefreshOutcome
    }

    private var start: String { EPGExternalFixtures.xmltvDate(EPGExternalFixtures.now.addingTimeInterval(60)) }

    // MARK: - Kodierung

    @Test func aUTF16FeedWithBOMIsRejectedAndTheOldStateStays() async throws {
        let text = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><tv><programme start=\"\(start)\" channel=\"ex.de\">"
            + "<title><![CDATA[Neu]]></title></programme></tv>"
        let payload = try #require(text.data(using: .utf16)) // mit BOM

        let result = try await refresh(over: payload)
        let (fx, marker, outcome) = (result.fx, result.marker, result.outcome)

        #expect(outcome == .failed(.notXMLTV))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
    }

    /// 600 × „ä" sind 600 Rohbytes, nach UTF-8 aber 1.200 — über dem Deckel von 1.000.
    @Test func aLatin1CDATABlockThatWouldGrowOverTheCapInUTF8IsTooLarge() async throws {
        let text = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><tv><programme start=\"\(start)\" channel=\"ex.de\">"
            + "<title>t</title><desc><![CDATA[" + String(repeating: "ä", count: 600) + "]]></desc></programme></tv>"

        let result = try await refresh(over: latin1(text), cdataLimit: 1_000)
        let (fx, marker, outcome) = (result.fx, result.marker, result.outcome)

        #expect(outcome == .failed(.tooLarge))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
    }

    @Test func aNormalLatin1FeedIsTakenOver() async throws {
        let text = "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><tv><programme start=\"\(start)\" channel=\"ex.de\">"
            + "<title>Käse</title><desc><![CDATA[Grüße]]></desc></programme></tv>"

        let result = try await refresh(over: latin1(text))
        let (fx, outcome) = (result.fx, result.outcome)

        #expect(outcome == .updated(count: 1, truncated: false))
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Käse"])
    }

    @Test(arguments: [
        ("<?xml version=\"1.0\" encoding=\"UTF-8\"?><tv/>", 1),
        ("<?xml version='1.0' encoding='us-ascii'?><tv/>", 1),
        ("<?xml version=\"1.0\"?><tv/>", 1),
        ("<tv/>", 1),
        ("<?xml version=\"1.0\" encoding=\"iso-8859-15\"?><tv/>", 3),
        ("<?xml version=\"1.0\" encoding=\"Windows-1252\"?><tv/>", 3)
    ])
    func asciiCompatibleEncodingsGetTheirFactor(_ head: String, _ factor: Int) {
        #expect(EPGFeedCDATAScan.encoding(ofHead: Data(head.utf8)) == .asciiCompatible(factor: factor))
    }

    @Test func otherEncodingsAndNullBytePatternsAreUnsupported() {
        let unsupported: [Data] = [
            Data([0xFE, 0xFF, 0x00, 0x3C]), Data([0xFF, 0xFE, 0x3C, 0x00]),
            Data([0x00, 0x00, 0xFE, 0xFF]), Data([0x00, 0x3C, 0x00, 0x3F]), Data([0x3C, 0x00, 0x3F, 0x00]),
            Data("<?xml version=\"1.0\" encoding=\"Shift_JIS\"?><tv/>".utf8),
            Data("<?xml version=\"1.0\" encoding=\"UTF-16\"?><tv/>".utf8)
        ]
        for head in unsupported { #expect(EPGFeedCDATAScan.encoding(ofHead: head) == .unsupported) }
        #expect(EPGFeedCDATAScan.encoding(ofHead: Data([0xEF, 0xBB, 0xBF] + Array("<tv/>".utf8)))
                == .asciiCompatible(factor: 1), "UTF-8 mit BOM")
    }

    // MARK: - Interne DTD

    @Test func aLongEntityValueWithACDATAMarkerDoesNotRejectTheFeed() throws {
        let value = "<![CDATA[" + String(repeating: "e", count: 5_000)
        let text = "<?xml version=\"1.0\"?><!DOCTYPE tv [ <!ENTITY note \"\(value)\"> <!-- ' --> ]>"
            + "<tv><title><![CDATA[kurz]]></title></tv>"
        let url = try file(Data(text.utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try EPGFeedCDATAScan.check(url, limit: 100) == .passes)
    }

    @Test func realSectionsAfterAnInternalDTDAreStillMeasured() throws {
        let text = "<?xml version=\"1.0\"?><!DOCTYPE tv [ <!ENTITY note '<![CDATA[x'> ]>"
            + "<tv><title><![CDATA[" + String(repeating: "z", count: 101) + "]]></title></tv>"
        let url = try file(Data(text.utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try EPGFeedCDATAScan.check(url, limit: 100) == .sectionTooLarge)
        #expect(try EPGFeedCDATAScan.check(url, limit: 100, chunkSize: 3) == .sectionTooLarge)
    }

    @Test func aDoctypeWithoutInternalSubsetEndsAtItsBracket() throws {
        let text = "<!DOCTYPE tv SYSTEM \"xmltv.dtd\"><tv><title><![CDATA[" + String(repeating: "z", count: 101)
            + "]]></title></tv>"
        let url = try file(Data(text.utf8))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try EPGFeedCDATAScan.check(url, limit: 100) == .sectionTooLarge)
    }
}
