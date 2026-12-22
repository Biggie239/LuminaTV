import Testing
import Foundation
import IPTVModels
@testable import IPTVParsing

/// B-893 PR 3: `tvg-chno` — nur ASCII-Ziffern, 1 bis 999.999.
@Suite struct TVGChannelNumberTests {
    @Test(arguments: [
        ("12", 12), (" 12 ", 12), ("012", 12), ("1", 1), ("999999", 999_999), ("000001", 1), ("0000012", 12)
    ])
    func liestZiffern(text: String, erwartet: Int) {
        #expect(TVGChannelNumber.number(fromAttribute: text) == erwartet)
    }

    @Test(arguments: [
        nil, "", "   ", "0", "000", "-1", "+5", "5.1", "5,1", "abc", "12a", "1234567", "1000000",
        "٣", "１２", "1 2"
    ] as [String?])
    func ignoriertAllesAndere(text: String?) {
        #expect(TVGChannelNumber.number(fromAttribute: text) == nil)
    }

    @Test func parserLiestDasAttributNurAmEintrag() throws {
        let m3u = """
        #EXTM3U tvg-chno="9"
        #EXTINF:-1 tvg-id="a" tvg-chno="12",Mit
        http://h/a.ts
        #EXTINF:-1 tvg-id="b" tvg-chno="5.1",Dezimal
        http://h/b.ts
        #EXTINF:-1 tvg-id="c",Ohne
        http://h/c.ts
        #EXTINF:-1 tvg-id="d" tvg-chno="0",Null
        http://h/d.ts
        """
        let items = try M3UParser().parse(m3u)
        let nummern = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.channelNumber) })
        #expect(nummern["Mit"] == .some(12))
        #expect(nummern["Dezimal"] == .some(nil))
        #expect(nummern["Ohne"] == .some(nil))
        #expect(nummern["Null"] == .some(nil))
    }

    @Test func itemRundetDieNummerVerlustfreiHinUndZurueck() {
        var item = ParsedM3UItem(name: "A", url: "http://h/a", channelNumber: 999_999)
        #expect(item.channelNumber == 999_999)
        item.channelNumber = nil
        #expect(item.channelNumber == nil)
        #expect(ParsedM3UItem(name: "A", url: "http://h/a") == item)
    }
}
