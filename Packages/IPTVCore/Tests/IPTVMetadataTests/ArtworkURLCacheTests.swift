import Foundation
import Testing
@testable import IPTVMetadata

/// Der gedeckelte Bildadressen-Speicher (B-660).
///
/// Die Zusage ist schmal und soll es bleiben: Er behält, was hineingelegt wurde, und er wächst
/// nicht über seinen Deckel. Alles Weitere — wann geladen wird, wer den Speicher besitzt — liegt
/// bewusst nicht hier.
@Suite struct ArtworkURLCacheTests {

    @Test func itKeepsWhatWasPutIn() {
        var cache = ArtworkURLCache<String>(capacity: 4)
        cache.insert("/a.jpg", forKey: "film|a")
        cache.insert("/b.jpg", forKey: "film|b")

        #expect(cache["film|a"] == "/a.jpg")
        #expect(cache["film|b"] == "/b.jpg")
        #expect(cache["film|c"] == nil)
        #expect(cache.count == 2)
    }

    @Test func aRepeatedKeyReplacesItsValueWithoutGrowing() {
        var cache = ArtworkURLCache<String>(capacity: 4)
        cache.insert("/alt.jpg", forKey: "film|a")
        cache.insert("/neu.jpg", forKey: "film|a")

        #expect(cache["film|a"] == "/neu.jpg")
        #expect(cache.count == 1)
    }

    /// **Der Deckel greift, und er greift von vorn.** Der älteste Eintrag geht, nicht ein
    /// beliebiger — sonst wäre nicht vorhersagbar, was eine lange Sitzung verliert.
    @Test func theOldestEntryLeavesWhenTheCapIsReached() {
        var cache = ArtworkURLCache<String>(capacity: 3)
        for name in ["a", "b", "c"] { cache.insert("/\(name).jpg", forKey: "film|\(name)") }
        cache.insert("/d.jpg", forKey: "film|d")

        #expect(cache.count == 3)
        #expect(cache["film|a"] == nil, "Der älteste Eintrag hätte weichen müssen.")
        #expect(cache["film|b"] == "/b.jpg")
        #expect(cache["film|d"] == "/d.jpg")
    }

    /// **Ein erneutes Ablegen rückt den Eintrag NICHT nach hinten.** Die Reihenfolge wäre sonst
    /// eine halbe Zugriffsreihenfolge: Eine Karte, die oft neu rendert, könnte sich dauerhaft
    /// festsetzen und dafür Einträge verdrängen, die genauso gebraucht werden.
    @Test func rewritingAValueDoesNotRenewItsPlaceInLine() {
        var cache = ArtworkURLCache<String>(capacity: 2)
        cache.insert("/a.jpg", forKey: "film|a")
        cache.insert("/b.jpg", forKey: "film|b")
        cache.insert("/a2.jpg", forKey: "film|a")
        cache.insert("/c.jpg", forKey: "film|c")

        #expect(cache["film|a"] == nil, "Das erneute Ablegen hat den Eintrag nach hinten gerückt.")
        #expect(cache["film|b"] == "/b.jpg")
        #expect(cache["film|c"] == "/c.jpg")
    }

    /// **Weit über den Deckel hinaus bleibt die Regel dieselbe** — Anlass war der Umbau auf einen
    /// Lesezeiger statt `removeFirst()`. Der Zeiger räumt gebündelt auf,
    /// und genau dieses Aufräumen darf die Reihenfolge nicht durcheinanderbringen.
    ///
    /// Was der Test NICHT belegt: dass das Verdrängen billig ist. Laufzeit lässt sich hier nicht
    /// ehrlich messen; geprüft wird das Verhalten, die Kostenaussage trägt die Begründung am Code.
    @Test func theRuleHoldsFarBeyondTheCap() {
        let deckel = 8
        var cache = ArtworkURLCache<String>(capacity: deckel)
        let gesamt = deckel * 5
        for index in 0..<gesamt { cache.insert("/\(index).jpg", forKey: "film|\(index)") }

        #expect(cache.count == deckel)
        // Genau die letzten `deckel` Einträge sind übrig — keiner mehr, keiner weniger.
        for index in 0..<(gesamt - deckel) {
            #expect(cache["film|\(index)"] == nil, "Eintrag \(index) hätte verdrängt sein müssen.")
        }
        for index in (gesamt - deckel)..<gesamt {
            #expect(cache["film|\(index)"] == "/\(index).jpg", "Eintrag \(index) fehlt.")
        }
    }

    /// Ein Deckel unter eins ergäbe einen Speicher, der nichts behält, aber so tut.
    @Test func aCapBelowOneIsRaisedToOne() {
        var cache = ArtworkURLCache<String>(capacity: 0)
        cache.insert("/a.jpg", forKey: "film|a")

        #expect(cache["film|a"] == "/a.jpg")
        #expect(cache.count == 1)
    }
}
