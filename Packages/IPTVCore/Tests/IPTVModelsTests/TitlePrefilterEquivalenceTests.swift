import Testing
import Foundation
@testable import IPTVModels

/// B-908 P2: Die Vorfilter und der Jahresspannen-Pfad der Kennung dürfen das Ergebnis
/// der **früheren Regex-Muster** nie ändern (Regelfassung 1). Die Referenzen stehen hier als
/// Regex-Literale, wie sie vor dem Zeitprofil im Quelltext standen.
@Suite struct TitlePrefilterEquivalenceTests {
    // MARK: - Referenzen (die früheren Muster)

    // Die Muster werden je Testfunktion genau einmal übersetzt (lokales `let`) und an die Hilfen
    // gereicht; die Übersetzung je Schleifendurchlauf kostete rund 20 Sekunden Testzeit.
    private typealias SpanRegex = Regex<(Substring, Substring)>

    private func makeSpanRegex() -> SpanRegex { /[(\[]\s*(\d{4})\s*[-–—]\s*(?:\d{4})?\s*[)\]]/ }

    private func referenceSpans(_ text: String, _ regex: SpanRegex) -> [(range: Range<String.Index>, start: Int)] {
        text.matches(of: regex).compactMap { match in
            guard let start = Int(match.output.1), (1900...2099).contains(start) else { return nil }
            return (match.range, start)
        }
    }

    private func referenceHasEpisodeMarker<Output>(_ text: String, _ regex: Regex<Output>) -> Bool {
        text.firstMatch(of: regex) != nil
    }

    private func referenceHasMultiWord<Output>(_ text: String, _ regex: Regex<Output>) -> Bool {
        text.firstMatch(of: regex) != nil
    }

    private func sameSpans(_ text: String, _ regex: SpanRegex) -> Bool {
        let new = TitleSanitizer.yearSpanMatches(in: text)
        let old = referenceSpans(text, regex)
        return new.count == old.count && zip(new, old).allSatisfy { $0.range == $1.range && $0.start == $1.start }
    }

    // MARK: - Jahresspannen

    private static let spanTable: [String] = [
        "X (2007-2009)", "X (2007-٢٠٠٩)", "X (2007-２０２٠)", "X (2007-２０２０)", "X (٢٠٠٧-2009)",
        "X (２００７-２００９)", "X (2007\u{A0}-\u{A0}2009)", "X (\t2007\t–\t2009\t)", "X [2007—]",
        "X ( 2007 - )", "X (2007-2009) Y [1999-2001] Z (2010-)", "X (2007\u{301}-2009)",
        "X (2007-2009\u{301})", "X (\u{301}2007-2009)", "X (2007-2009", "X 2007-2009)", "X (1850-1900)",
        "X (2007)", "X (2007-20)", "X (20077-2009)", "X(2007-2009)(2010-2011)", "X (2007\u{2003}-2009)",
        "X (2007\u{2028}-2009)", "X (2007-\u{200B}2009)", "(१९९९-२०००)", "[１９９９-]"
    ]

    @Test func jahresspannenGleichDemFrueherenMuster() {
        let regex = makeSpanRegex()
        for text in Self.spanTable { #expect(sameSpans(text, regex), "Abweichung bei \(text.debugDescription)") }
    }

    /// Feste Zufallsfolge aus Bausteinen, die die Muster berühren (Klammern, Striche, Leerraum,
    /// ASCII- und Unicode-Ziffern, kombinierende Zeichen).
    @Test func jahresspannenGleichDemFrueherenMusterUeberZufallsfolgen() {
        let parts = [
            "(", "[", ")", "]", " ", "\t", "\u{A0}", "-", "–", "—", "2007", "2009", "٢٠٠٩", "２０２０",
            "१९९९", "2", "x", "\u{301}", "Ab", "٣", "１"
        ]
        let regex = makeSpanRegex()
        var generator = SplitMix(seed: 0xB908)
        for _ in 0..<20_000 {
            let text = (0..<Int(generator.next() % 12)).map { _ in parts[Int(generator.next() % UInt64(parts.count))] }
                .joined()
            #expect(sameSpans(text, regex), "Abweichung bei \(text.debugDescription)")
        }
    }

    /// Der Vorfilter ist notwendig: Jede Unicode-Ziffer, auf die das Muster anspricht, besteht ihn.
    @Test func jahresspannenVorfilterIstFuerJedenSkalarNotwendig() {
        let regex = makeSpanRegex()
        for value in UInt32(0)...0x2FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let digit = String(Character(scalar))
            for text in ["(\(digit)\(digit)\(digit)\(digit)-)", "[ \(digit)\(digit)\(digit)\(digit) – ]"]
            where text.firstMatch(of: regex) != nil {
                #expect(TitleSanitizer.mayContainYearSpan(text), "Vorfilter verwirft \(String(value, radix: 16))")
            }
        }
    }

    @Test func kennungsjahrUndVergleichstitelFolgenDenUnicodeSpannen() {
        #expect(TitleSanitizer.identityYear("X (2007-٢٠٠٩)") == 2007)
        #expect(TitleSanitizer.matchTitle("X (2007-２０２０)") == "x")
    }

    // MARK: - Folgenmarker

    @Test func folgenmarkerVorfilterIstNotwendig() {
        let regex = /[Ss](\d{1,2})[\s._-]{0,3}[Ee](\d{1,3})/
        var generator = SplitMix(seed: 0xE915)
        let parts = ["S", "s", "E", "e", "1", "01", "٢", "２", " ", ".", "_", "-", "x", "\u{301}", "ß", "Staffel"]
        for _ in 0..<20_000 {
            let text = (0..<Int(generator.next() % 10)).map { _ in parts[Int(generator.next() % UInt64(parts.count))] }
                .joined()
            #expect(
                !referenceHasEpisodeMarker(text, regex) || TitleSanitizer.mayContainEpisodeMarker(text),
                "Vorfilter verwirft \(text.debugDescription)"
            )
        }
        for text in ["Serie S01E02", "Serie s1 e2", "Serie S٠١E٠٢", "Serie S１Ｅ１", "Serie S01 E01"] {
            #expect(referenceHasEpisodeMarker(text, regex) == false || TitleSanitizer.mayContainEpisodeMarker(text))
        }
    }

    @Test func folgenmarkerVorfilterIstFuerJedenSkalarNotwendig() {
        let regex = /[Ss](\d{1,2})[\s._-]{0,3}[Ee](\d{1,3})/
        for value in UInt32(0)...0x2FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let text = "S\(Character(scalar))E1"
            #expect(
                !referenceHasEpisodeMarker(text, regex) || TitleSanitizer.mayContainEpisodeMarker(text),
                "Vorfilter verwirft \(String(value, radix: 16))"
            )
        }
    }

    // MARK: - Mehrwort-Qualitätstags

    @Test func mehrwortVorfilterIstNotwendig() {
        let regex = /\b(full|ultra)[^\p{L}\p{N}]+hd\b/.ignoresCase()
        func passes(_ text: String) -> Bool {
            TitleSanitizer.mayContainMultiWordQualityTag(text, "full")
                || TitleSanitizer.mayContainMultiWordQualityTag(text, "ultra")
        }
        let templates = [
            "%ull hd", "f%ll hd", "fu%l hd", "ful% hd", "%ltra hd", "u%tra hd", "ul%ra hd", "ult%a hd", "ultr% hd"
        ]
        let ranges: [ClosedRange<UInt32>] = [0x80...0x24FF, 0xFB00...0xFB4F, 0xFF00...0xFFEF, 0x1D400...0x1D7FF]
        for range in ranges {
            for value in range {
                guard let scalar = Unicode.Scalar(value) else { continue }
                for template in templates {
                    let text = template.replacingOccurrences(of: "%", with: String(Character(scalar)))
                    #expect(
                        !referenceHasMultiWord(text, regex) || passes(text),
                        "Vorfilter verwirft \(text.debugDescription)"
                    )
                }
            }
        }
        for text in ["Film FULL HD", "Film Ultra-HD", "Film full  hd", "Film FuLl / Hd", "Film Full", "Film ultrahd"] {
            #expect(!referenceHasMultiWord(text, regex) || passes(text))
        }
    }
}

/// Feste, wiederholbare Zufallsfolge.
private struct SplitMix {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
