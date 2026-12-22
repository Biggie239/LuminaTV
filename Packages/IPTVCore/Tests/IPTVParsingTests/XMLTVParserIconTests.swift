import Testing
import Foundation
import IPTVModels
@testable import IPTVParsing

/// **Senderlogos aus dem Feed** (B-904): `<channel><icon src>` — und nur dort.
@Suite struct XMLTVParserIconTests {
    private func channels(in xml: String) throws -> [ParsedXMLTVChannel] {
        var gesehen: [ParsedXMLTVChannel] = []
        try XMLTVParser().parse(Data(xml.utf8), onProgramme: { _ in }, onChannel: { gesehen.append($0) })
        return gesehen
    }

    @Test func iconIsReadFromTheChannel() throws {
        let xml = """
        <tv><channel id="k"><display-name>Sport One</display-name>\
        <icon src="https://logo.example/k.png"/></channel></tv>
        """
        let sender = try #require(try channels(in: xml).first)
        #expect(sender.iconURL == "https://logo.example/k.png")
        #expect(sender.displayNames == ["Sport One"])
    }

    /// Pflichtrand 2 der Grenzliste: `<icon>` in `<programme>` ist ein Sendungsbild und nie ein
    /// Senderlogo — auch nicht, wenn es VOR dem nächsten `<channel>` oder danach steht.
    @Test func iconInsideAProgrammeIsNeverTheChannelIcon() throws {
        let xml = """
        <tv>
          <channel id="k"><display-name>Sport One</display-name></channel>
          <programme channel="k" start="20260701120000 +0200"><title>X</title>\
        <icon src="https://bild.example/sendung.png"/></programme>
          <channel id="m"><display-name>Doku</display-name></channel>
        </tv>
        """
        let sender = try channels(in: xml)
        #expect(sender.map(\.iconURL) == [nil, nil])
    }

    @Test func theFirstNonEmptyIconWins() throws {
        let xml = """
        <tv><channel id="k"><display-name>A</display-name>\
        <icon src="   "/><icon src="https://logo.example/erst.png"/>\
        <icon src="https://logo.example/zweit.png"/></channel></tv>
        """
        #expect(try channels(in: xml).first?.iconURL == "https://logo.example/erst.png")
    }

    @Test func theAddressIsTrimmed() throws {
        let xml = "<tv><channel id=\"k\"><display-name>A</display-name><icon src=\"  https://logo.example/a.png \n\"/></channel></tv>"
        #expect(try channels(in: xml).first?.iconURL == "https://logo.example/a.png")
    }

    /// Grenzliste 1: über dem Deckel verworfen, nicht gekürzt — genau an der Grenze bleibt sie.
    @Test func anOverlongAddressIsDroppedNotShortened() throws {
        let grenze = XMLTVParser.maxIconURLBytes
        let passend = "https://l.example/" + String(repeating: "a", count: grenze - "https://l.example/".utf8.count)
        #expect(passend.utf8.count == grenze)
        let zuLang = passend + "b"

        let erlaubt = try channels(in: "<tv><channel id=\"k\"><display-name>A</display-name><icon src=\"\(passend)\"/></channel></tv>")
        #expect(erlaubt.first?.iconURL == passend)

        let verworfen = try channels(in: "<tv><channel id=\"k\"><display-name>A</display-name><icon src=\"\(zuLang)\"/></channel></tv>")
        #expect(verworfen.first?.iconURL == nil)
        // Der Sender selbst bleibt — nur das Icon fällt weg.
        #expect(verworfen.first?.displayNames == ["A"])
    }

    /// Die Parser-Grenze zählt UTF-8-Bytes, nicht `String.count`. Je Baustein
    /// genau an der Grenze angenommen, ein Byte darüber und ein ganzer Baustein darüber verworfen.
    @Test(arguments: ByteBoundaryFixtures.units)
    func theParserLimitCountsUTF8BytesNotCharacters(_ unit: ByteBoundaryFixtures.Unit) throws {
        let prefix = "https://l.example/"
        let free = XMLTVParser.maxIconURLBytes - prefix.utf8.count
        let units = free / unit.bytes
        let filler = String(repeating: "a", count: free - units * unit.bytes)
        let exact = prefix + String(repeating: unit.text, count: units) + filler
        #expect(exact.utf8.count == XMLTVParser.maxIconURLBytes)

        func icon(_ address: String) throws -> String? {
            try channels(in: "<tv><channel id=\"k\"><display-name>A</display-name><icon src=\"\(address)\"/></channel></tv>")
                .first?.iconURL
        }
        #expect(try icon(exact) == exact)
        #expect(try icon(exact + "a") == nil)
        let overByBytes = prefix + String(repeating: unit.text, count: units + 1) + filler
        #expect(overByBytes.utf8.count > XMLTVParser.maxIconURLBytes)
        #expect(try icon(overByBytes) == nil)
        if unit.bytes > 1 { #expect(overByBytes.count < XMLTVParser.maxIconURLBytes) }
    }

    /// Ein zu langes erstes Icon blockiert kein brauchbares zweites nicht — „erstes brauchbares".
    @Test func anOverlongFirstIconDoesNotBlockALaterUsableOne() throws {
        let zuLang = "https://l.example/" + String(repeating: "a", count: XMLTVParser.maxIconURLBytes)
        let xml = "<tv><channel id=\"k\"><display-name>A</display-name><icon src=\"\(zuLang)\"/><icon src=\"https://l.example/ok.png\"/></channel></tv>"
        #expect(try channels(in: xml).first?.iconURL == "https://l.example/ok.png")
    }

    /// Plan §2.1, Pflichtänderung: Ein Sender nur mit Kennung und Icon wird gemeldet — mit leerer
    /// Namensliste.
    @Test func aChannelWithoutNamesButWithAnIconIsReported() throws {
        let xml = "<tv><channel id=\"k\"><icon src=\"https://logo.example/k.png\"/></channel></tv>"
        let sender = try #require(try channels(in: xml).first)
        #expect(sender.channelID == "k")
        #expect(sender.displayNames.isEmpty)
        #expect(sender.iconURL == "https://logo.example/k.png")
    }

    @Test func aChannelWithNeitherNameNorIconIsNotReported() throws {
        #expect(try channels(in: "<tv><channel id=\"k\"></channel></tv>").isEmpty)
        // Ein Icon, das der Deckel verworfen hat, ist kein Icon.
        let zuLang = "https://l.example/" + String(repeating: "a", count: XMLTVParser.maxIconURLBytes)
        #expect(try channels(in: "<tv><channel id=\"k\"><icon src=\"\(zuLang)\"/></channel></tv>").isEmpty)
        // Ein Icon mit leerem `src` auch nicht.
        #expect(try channels(in: "<tv><channel id=\"k\"><icon src=\"\"/></channel></tv>").isEmpty)
    }

    @Test func aChannelWithoutAnIdentifierIsNeverReported() throws {
        let xml = "<tv><channel><display-name>A</display-name><icon src=\"https://logo.example/a.png\"/></channel></tv>"
        #expect(try channels(in: xml).isEmpty)
    }

    /// Das Icon des einen Senders darf nicht am nächsten hängen bleiben.
    @Test func theIconDoesNotLeakIntoTheNextChannel() throws {
        let xml = """
        <tv>
          <channel id="a"><display-name>A</display-name><icon src="https://l.example/a.png"/></channel>
          <channel id="b"><display-name>B</display-name></channel>
        </tv>
        """
        #expect(try channels(in: xml).map(\.iconURL) == ["https://l.example/a.png", nil])
    }
}
