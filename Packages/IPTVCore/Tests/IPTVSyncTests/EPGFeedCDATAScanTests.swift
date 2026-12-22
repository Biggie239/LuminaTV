import Foundation
import Testing
@testable import IPTVParsing
@testable import IPTVSync

/// B-905 PR 2: `XMLParser` übergibt einen CDATA-Abschnitt am Stück.
/// Die Vorprüfung lehnt externe Feeds mit einem Abschnitt über dem Deckel ab, bevor der Parser läuft.
@Suite struct EPGFeedCDATAScanTests {
    private func file(_ text: String) throws -> URL {
        try EPGExternalFixtures.downloaded(text)
    }

    private func feed(cdata: Int) -> String {
        "<?xml version=\"1.0\"?><tv><programme start=\"20990101000000 +0000\" channel=\"x\">"
            + "<title><![CDATA[" + String(repeating: "a", count: cdata) + "]]></title></programme></tv>"
    }

    @Test func aSectionOverTheLimitIsDetected() throws {
        let url = try file(feed(cdata: 4_097))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try EPGFeedCDATAScan.hasSectionLongerThan(4_096, in: url))
    }

    @Test func aSectionExactlyAtTheLimitPasses() throws {
        let url = try file(feed(cdata: 4_096))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try !EPGFeedCDATAScan.hasSectionLongerThan(4_096, in: url))
    }

    /// Die Muster überstehen jede Stückgrenze.
    @Test(arguments: [1, 2, 3, 7, 9, 64])
    func detectionDoesNotDependOnChunkBoundaries(_ chunkSize: Int) throws {
        let over = try file(feed(cdata: 300))
        let under = try file(feed(cdata: 200) + "<!-- x -->")
        defer {
            try? FileManager.default.removeItem(at: over)
            try? FileManager.default.removeItem(at: under)
        }
        #expect(try EPGFeedCDATAScan.hasSectionLongerThan(256, in: over, chunkSize: chunkSize))
        #expect(try !EPGFeedCDATAScan.hasSectionLongerThan(256, in: under, chunkSize: chunkSize))
    }

    @Test func cdataMarkersInCommentsAndInstructionsAreNotSections() throws {
        let text = "<?xml version=\"1.0\"?><?pi <![CDATA[ ?><tv><!-- <![CDATA[ "
            + String(repeating: "k", count: 10_000) + " --><title>t</title></tv>"
        let url = try file(text)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try !EPGFeedCDATAScan.hasSectionLongerThan(100, in: url))
    }

    @Test func manySmallSectionsPass() throws {
        let sections = String(repeating: "<desc><![CDATA[" + String(repeating: "z", count: 90) + "]]></desc>", count: 200)
        let url = try file("<tv>" + sections + "</tv>")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try !EPGFeedCDATAScan.hasSectionLongerThan(100, in: url))
    }

    /// **Die belegte Grenze:** Hat ein Feed die Vorprüfung mit `limit` bestanden, übergibt `XMLParser`
    /// beim Streamen der Datei keinen CDATA-Block über `limit`. Ohne Vorprüfung käme der ganze
    /// Abschnitt am Stück an (Gegenprobe).
    @Test func aPassedScanBoundsTheBlockTheParserHandsOver() throws {
        let limit = 64 * 1024
        let passing = try file(feed(cdata: limit))
        let failing = try file(feed(cdata: 1_000_000))
        defer {
            try? FileManager.default.removeItem(at: passing)
            try? FileManager.default.removeItem(at: failing)
        }
        let options = XMLTVParseOptions(requiresTVRoot: true, maxTextCharacters: 8_000, maxTextBytes: 32_000)

        #expect(try !EPGFeedCDATAScan.hasSectionLongerThan(limit, in: passing))
        let measured = try XMLTVParser(options: options).parseMeasuringTextBuffer(contentsOf: passing)
        #expect(measured.peakCDATABytes <= limit)
        #expect(measured.peakTextBytes <= 32_000)

        #expect(try EPGFeedCDATAScan.hasSectionLongerThan(limit, in: failing))
        let unchecked = try XMLTVParser(options: options).parseMeasuringTextBuffer(contentsOf: failing)
        #expect(unchecked.peakCDATABytes > limit, "Gegenprobe: ohne Vorprüfung kommt der Block am Stück")
    }

    @Test func theRefreshRejectsAnOversizedSectionAsTooLargeAndKeepsTheOldState() async throws {
        let fx = try await ExternalEPGFixture()
        _ = try await fx.refresher(guard: fx.cache.orderCheck) { _, _ in
            try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Alt"))
        }.refreshEPGSource(entryID: fx.entryID)
        let marker = try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration
        var limits = EPGExternalLimits.standard
        limits.cdataSectionBytes = 1_000
        let start = EPGExternalFixtures.xmltvDate(EPGExternalFixtures.now.addingTimeInterval(60))
        let payload = "<tv><programme start=\"\(start)\" channel=\"ex.de\"><title>x</title><desc><![CDATA["
            + String(repeating: "d", count: 1_001) + "]]></desc></programme></tv>"

        let outcome = try await fx.refresher(guard: fx.cache.orderCheck, limits: limits) { _, _ in
            try EPGExternalFixtures.downloaded(payload)
        }.refreshEPGSource(entryID: fx.entryID)

        #expect(outcome == .failed(.tooLarge))
        #expect(try fx.meta(sourceID: fx.entryID)?.activeProgrammeGeneration == marker)
        #expect(try await fx.titles(sourceID: fx.entryID) == ["Alt 0", "Alt 1"])
    }
}
