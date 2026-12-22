import Foundation
import Testing
@testable import IPTVParsing

/// B-599-Diagnose: Ein Feed mit unlesbarem Datumsformat und ein Feed ohne Sendungen ergaben beide
/// still eine Null. Der Zähler trennt die beiden Fälle — genau die Unterscheidung, an der die
/// Ursachensuche sonst hängen bleibt.
@Suite struct XMLTVParserSkipCountTests {
    /// Der Überspringen-Rückruf ist `@Sendable`, weil der Parser ihn formal entkommen lässt — er
    /// feuert aber ausschließlich synchron im Parse-Lauf. Ein Zählobjekt statt einer erfassten
    /// Variablen genügt daher und hält den Test frei von künstlicher Synchronisation.
    private final class Counter: @unchecked Sendable {
        var kept = 0
        var skipped = 0
    }

    private func parse(_ xml: String) -> (kept: Int, skipped: Int) {
        let counter = Counter()
        try? XMLTVParser().parse(Data(xml.utf8)) { _ in
            counter.kept += 1
        } onSkippedProgramme: {
            counter.skipped += 1
        }
        return (counter.kept, counter.skipped)
    }

    @Test func unparsableStartIsCountedAsSkipped() {
        let result = parse("""
        <tv><programme start="morgen frueh" stop="20260729120000 +0000" channel="a">
        <title>X</title></programme></tv>
        """)
        #expect(result.kept == 0)
        #expect(result.skipped == 1)
    }

    /// Eine fehlende Endzeit ist ausdrücklich KEIN Grund zu überspringen — XMLTV erlaubt sie.
    @Test func missingStopStillKeepsTheProgramme() {
        let result = parse("""
        <tv><programme start="20260729100000 +0000" channel="a"><title>X</title></programme></tv>
        """)
        #expect(result.kept == 1)
        #expect(result.skipped == 0)
    }

    @Test func mixedFeedCountsBothSides() {
        let result = parse("""
        <tv>
        <programme start="20260729100000 +0000" channel="a"><title>A</title></programme>
        <programme start="kaputt" channel="b"><title>B</title></programme>
        <programme start="20260729110000 +0000" channel="c"><title>C</title></programme>
        </tv>
        """)
        #expect(result.kept == 2)
        #expect(result.skipped == 1)
    }
}
