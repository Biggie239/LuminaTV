import Testing
import Foundation
import IPTVModels
@testable import IPTVParsing

/// B-905 PR 2: Zusatzregeln für externe Feeds — Wurzelelement `<tv>` und ein
/// Textdeckel, der schon beim Sammeln greift. Ohne Optionen bleibt alles wie bisher.
@Suite struct XMLTVParserOptionsTests {
    private let foreign = """
    <?xml version="1.0" encoding="UTF-8"?>
    <html><body><programme channel="x" start="20260801100000 +0000"><title>Falle</title></programme></body></html>
    """

    @Test func aForeignRootIsRejectedBeforeAnyProgrammeWhenRequired() {
        var titles: [String] = []
        #expect(throws: XMLTVParseError.unexpectedRoot) {
            try XMLTVParser(options: XMLTVParseOptions(requiresTVRoot: true))
                .parse(Data(foreign.utf8), onProgramme: { titles.append($0.title) })
        }
        #expect(titles.isEmpty)
    }

    @Test func withoutOptionsAForeignRootParsesAsBefore() throws {
        let programmes = try XMLTVParser().parse(Data(foreign.utf8))
        #expect(programmes.map(\.title) == ["Falle"], "Anbieter-Feeds unverändert")
    }

    @Test func anEmptyTVRootIsAcceptedWhenRequired() throws {
        let programmes = try XMLTVParser(options: XMLTVParseOptions(requiresTVRoot: true))
            .parse(Data("<tv></tv>".utf8))
        #expect(programmes.isEmpty)
    }

    /// Entitäten zerlegen Text in viele `foundCharacters`-Stücke; der Puffer wächst trotzdem nicht
    /// über den Deckel. Der gemeldete Text IST der Puffer.
    @Test func chunkedTextIsCappedWhileCollecting() throws {
        let pieces = String(repeating: "ab&amp;", count: 50_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000">
          <title>   \(pieces)</title><desc>\(pieces)</desc>
        </programme></tv>
        """
        let programmes = try XMLTVParser(options: XMLTVParseOptions(maxTextCharacters: 7))
            .parse(Data(xml.utf8))
        #expect(programmes.first?.title == "ab&ab&a", "führender Leerraum zählt nicht")
        #expect(programmes.first?.description == "ab&ab&a")
    }

    @Test func cdataIsCappedWhileCollecting() throws {
        let long = String(repeating: "x", count: 200_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000">
          <title><![CDATA[\(long)]]></title><desc><![CDATA[kurz]]><![CDATA[\(long)]]></desc>
        </programme></tv>
        """
        let programmes = try XMLTVParser(options: XMLTVParseOptions(maxTextCharacters: 10))
            .parse(Data(xml.utf8))
        #expect(programmes.first?.title.count == 10)
        #expect(programmes.first?.description == "kurzxxxxxx")
    }

    @Test func withoutACapTextIsCollectedInFull() throws {
        let long = String(repeating: "y", count: 20_000)
        let xml = "<tv><programme channel=\"x\" start=\"20260801100000 +0000\"><desc>\(long)</desc></programme></tv>"
        let programmes = try XMLTVParser().parse(Data(xml.utf8))
        #expect(programmes.first?.description?.count == 20_000)
    }

    // MARK: - Speicherdeckel beim Sammeln

    private let capped = XMLTVParseOptions(maxTextCharacters: 5, maxTextBytes: 20)

    @Test func aLongCDATABlockInAnIgnoredFieldIsNeverBuffered() throws {
        let long = String(repeating: "q", count: 1_000_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000">
          <sub-title><![CDATA[\(long)]]></sub-title><title>x</title>
        </programme></tv>
        """
        let result = try XMLTVParser(options: capped).parseMeasuringTextBuffer(Data(xml.utf8))
        #expect(result.programmes.first?.title == "x")
        #expect(result.peakTextBytes <= 1, "der ignorierte Block landet nie im Puffer")
    }

    @Test func aLongCDATABlockInARelevantFieldStaysWithinTheByteBudget() throws {
        let long = String(repeating: "ü", count: 500_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000">
          <title>t</title><desc><![CDATA[\(long)]]></desc>
        </programme></tv>
        """
        let result = try XMLTVParser(options: capped).parseMeasuringTextBuffer(Data(xml.utf8))
        #expect(result.programmes.first?.description == "üüüüü")
        #expect(result.peakTextBytes <= 20)
    }

    /// Ein einziges Zeichen aus sehr vielen kombinierten Skalaren: Der Zeichendeckel allein ließe es
    /// ganz durch, das Bytebudget nicht.
    @Test func aCharacterWithManyCombiningScalarsDoesNotBlowTheBuffer() throws {
        let marks = String(repeating: "\u{0301}", count: 10_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000">
          <title>e\(marks)</title><desc><![CDATA[e]]><![CDATA[\(marks)]]></desc>
        </programme></tv>
        """
        let result = try XMLTVParser(options: capped).parseMeasuringTextBuffer(Data(xml.utf8))
        #expect(result.peakTextBytes <= 20)
        #expect((result.programmes.first?.title.utf8.count ?? 0) <= 20)
        #expect((result.programmes.first?.description?.utf8.count ?? 0) <= 20)
    }

    @Test func decodingAPrefixNeverSplitsACharacter() {
        let data = Data("aü".utf8) // a = 1 Byte, ü = 2 Byte
        #expect(XMLTVParserDelegateTestHook.decode(data, maxBytes: 2) == "a")
        #expect(XMLTVParserDelegateTestHook.decode(data, maxBytes: 3) == "aü")
        #expect(XMLTVParserDelegateTestHook.decode(data, maxBytes: 0) == "")
    }

    // MARK: - Führender Leerraum

    private let roomy = XMLTVParseOptions(maxTextCharacters: 500, maxTextBytes: 2_000)

    @Test func leadingWhitespaceInCDATADoesNotUseUpTheBudget() throws {
        let blank = String(repeating: " ", count: 32_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000"><title><![CDATA[\(blank)Nachrichten]]></title></programme></tv>
        """
        let result = try XMLTVParser(options: roomy).parseMeasuringTextBuffer(Data(xml.utf8))
        #expect(result.programmes.first?.title == "Nachrichten")
        #expect(result.peakTextBytes <= 2_000)
    }

    @Test func leadingWhitespaceInPlainTextDoesNotUseUpTheBudget() throws {
        let blank = String(repeating: " ", count: 32_000)
        let xml = """
        <tv><programme channel="x" start="20260801100000 +0000"><title>\(blank)Nachrichten</title></programme></tv>
        """
        let result = try XMLTVParser(options: roomy).parseMeasuringTextBuffer(Data(xml.utf8))
        #expect(result.programmes.first?.title == "Nachrichten")
    }

    @Test func skippingLeadingWhitespaceReadsInBoundedPieces() {
        let data = Data((String(repeating: "\n\t ", count: 1_000) + "Text").utf8)
        let offset = XMLTVParserDelegateTestHook.offsetAfterLeadingWhitespace(data, window: 7)
        #expect(String(data: data[offset...], encoding: .utf8) == "Text")
        #expect(XMLTVParserDelegateTestHook.offsetAfterLeadingWhitespace(Data("   ".utf8), window: 2) == 3)
    }
}
