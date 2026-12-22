import Testing
import Foundation
import IPTVModels
@testable import IPTVParsing

/// B-893 Teil 3: Das Attribut `radio` kennzeichnet Radiosender — nur das Wort „true" zählt.
@Suite struct M3UParserRadioTests {
    private func isRadio(attribute: String) throws -> Bool {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="a" \(attribute),Sender
        http://h/a.ts
        """
        return try #require(M3UParser().parse(m3u).first).isRadio
    }

    @Test(arguments: ["radio=\"true\"", "radio=\"TRUE\"", "radio=\"True\"", "radio=\" true \""])
    func trueZaehlt(attribute: String) throws {
        #expect(try isRadio(attribute: attribute))
    }

    @Test(arguments: ["radio=\"1\"", "radio=\"yes\"", "radio=\"false\"", "radio=\"\"", "radio=\"truee\"", ""])
    func allesAndereZaehltNicht(attribute: String) throws {
        #expect(try !isRadio(attribute: attribute))
    }

    @Test func schluesselOhneGrossschreibungUndNachbarnBleibenUnberuehrt() throws {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 RADIO="true" tvg-chno="7" tvg-shift="1",Funk
        http://h/a.ts
        #EXTINF:-1,Fernsehen
        http://h/b.ts
        """
        let items = try M3UParser().parse(m3u)
        #expect(items[0].isRadio)
        #expect(items[0].channelNumber == 7)
        #expect(items[0].epgShiftSeconds == 3600)
        #expect(!items[1].isRadio)
    }
}
