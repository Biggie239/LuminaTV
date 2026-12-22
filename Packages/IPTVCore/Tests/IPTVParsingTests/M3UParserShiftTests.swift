import Testing
import Foundation
import IPTVModels
@testable import IPTVParsing

/// B-893 PR 2: `tvg-shift` je Eintrag und als Vorgabe im `#EXTM3U`-Kopf.
@Suite struct M3UParserShiftTests {
    private func shifts(_ text: String) throws -> [String: Int?] {
        let items = try M3UParser().parse(text)
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.epgShiftSeconds) })
    }

    @Test(arguments: [("+1", 3600), ("-2", -7200), ("1.5", 5400), ("1,5", 5400)])
    func liestAttributJeEintrag(wert: String, sekunden: Int) throws {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="a" tvg-shift="\(wert)",Mit
        http://h/a.ts
        #EXTINF:-1 tvg-id="b",Ohne
        http://h/b.ts
        """
        let ergebnis = try shifts(m3u)
        #expect(ergebnis["Mit"] == .some(sekunden))
        #expect(ergebnis["Ohne"] == .some(nil))
    }

    @Test func kopfVorgabeGiltFuerEintraegeOhneEigenesAttribut() throws {
        let m3u = """
        #EXTM3U url-tvg="http://h/epg.xml" tvg-shift="2"
        #EXTINF:-1 tvg-id="a",Erbt
        http://h/a.ts
        #EXTINF:-1 tvg-id="b" tvg-shift="-1",Eigener
        http://h/b.ts
        #EXTINF:-1 tvg-id="c" tvg-shift="0",Null
        http://h/c.ts
        #EXTINF:-1 tvg-id="d" tvg-shift="quatsch",Unsinn
        http://h/d.ts
        """
        let ergebnis = try shifts(m3u)
        #expect(ergebnis["Erbt"] == .some(7200))
        #expect(ergebnis["Eigener"] == .some(-3600))
        // Ein ausdrückliches 0 hebt die Kopf-Vorgabe auf und heißt „kein Versatz".
        #expect(ergebnis["Null"] == .some(nil))
        // Unsinn zählt als nicht gesetzt — die Kopf-Vorgabe greift.
        #expect(ergebnis["Unsinn"] == .some(7200))
    }

    @Test func kopfVorgabeAlsXVarianteUndUnsinnImKopf() throws {
        let mitX = try shifts("""
        #EXTM3U x-tvg-shift="-1.5"
        #EXTINF:-1,Eins
        http://h/a.ts
        """)
        #expect(mitX["Eins"] == .some(-5400))

        let zuGross = try shifts("""
        #EXTM3U tvg-shift="20"
        #EXTINF:-1,Eins
        http://h/a.ts
        """)
        #expect(zuGross["Eins"] == .some(nil))
    }

    @Test func playlistOhneVersatzBleibtOhne() throws {
        let ergebnis = try shifts("""
        #EXTM3U
        #EXTINF:-1 tvg-id="a",Eins
        http://h/a.ts
        """)
        #expect(ergebnis["Eins"] == .some(nil))
    }
}
