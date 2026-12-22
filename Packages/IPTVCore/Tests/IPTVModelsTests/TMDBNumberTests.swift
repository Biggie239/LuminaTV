import Foundation
import Testing
@testable import IPTVModels

/// B-908, Regel 3.2.1: genau ein zusammenhängender Ziffernblock, sonst keine Nummer.
@Suite struct TMDBNumberTests {
    @Test(arguments: [
        ("835767-", 835_767), ("/793961", 793_961), ("123", 123), (" 42 ", 42), ("tmdb:77", 77),
        ("123.0", 123), ("007", 7),
    ])
    func ergibtDieNummer(raw: String, expected: Int) {
        #expect(TMDBNumber.normalized(raw) == expected)
    }

    @Test(arguments: ["0", "", "   ", "abc", "12/34", "12 34", "1.5", "-", "00", "99999999999999999999"])
    func ergibtKeineNummer(raw: String) {
        #expect(TMDBNumber.normalized(raw) == nil)
    }

    /// Ein Minus direkt vor dem Block ist ein Vorzeichen; „-5“ ist nicht die Nummer 5.
    @Test(arguments: ["-5", "−5", " -5 ", "/-793961", "-123.0", "- 5", "− 5", "-  793961", "-\t5"])
    func negativerTextIstKeineNummer(raw: String) {
        #expect(TMDBNumber.normalized(raw) == nil)
    }

    /// Zahl und Text folgen derselben Regel: ganzzahlig und positiv.
    @Test func gleitkommaZahlFolgtDerTextregel() {
        #expect(TMDBNumber.normalized(123.0) == 123)
        #expect(TMDBNumber.normalized(123.0) == TMDBNumber.normalized("123.0"))
        #expect(TMDBNumber.normalized(123.5) == nil)
        #expect(TMDBNumber.normalized(123.5) == TMDBNumber.normalized("123.5"))
        #expect(TMDBNumber.normalized(-5.0) == nil)
        #expect(TMDBNumber.normalized(0.0) == nil)
        #expect(TMDBNumber.normalized(Double.nan) == nil)
        #expect(TMDBNumber.normalized(Double.infinity) == nil)
    }

    /// Ein Strich **nach** dem Block bleibt Zierzeichen, auch mit Leerraum.
    @Test(arguments: [("835767-", 835_767), ("835767 -", 835_767), ("/ 793961", 793_961)])
    func strichDahinterBleibtZierzeichen(raw: String, expected: Int) {
        #expect(TMDBNumber.normalized(raw) == expected)
    }

    /// Die gemeinsame Dekodierregel (Import und Messung).
    @Test(arguments: [
        ("true", nil), ("false", nil), ("null", nil), ("9007199254740993", Optional(9_007_199_254_740_993)),
        ("123", 123), ("123.0", 123), ("123.5", nil), (#""123.5""#, nil), (#""- 5""#, nil), (#""835767-""#, 835_767),
    ])
    func feldDekodierungFolgtEinerRegel(json: String, expected: Int?) throws {
        let field = try JSONDecoder().decode([TMDBNumberField].self, from: Data("[\(json)]".utf8))
        #expect(field.first?.value == expected)
    }

    @Test func zahlenZaehlenNurPositiv() {
        #expect(TMDBNumber.normalized(5) == 5)
        #expect(TMDBNumber.normalized(0) == nil)
        #expect(TMDBNumber.normalized(-3) == nil)
    }
}
