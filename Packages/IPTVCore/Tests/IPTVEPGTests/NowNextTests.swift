import Testing
import Foundation
@testable import IPTVEPG

@Suite struct NowNextTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func programme(_ title: String, startOffset: TimeInterval, stopOffset: TimeInterval) -> ProgrammeInfo {
        ProgrammeInfo(
            title: title,
            start: start.addingTimeInterval(startOffset),
            stop: start.addingTimeInterval(stopOffset)
        )
    }

    @Test func mittenInSendungLiefertNowUndNext() {
        let programmes = [
            programme("Tagesschau", startOffset: 0, stopOffset: 900),
            programme("Wetter", startOffset: 900, stopOffset: 1200),
        ]
        let result = NowNext.select(from: programmes, at: start.addingTimeInterval(300))

        #expect(result.now?.title == "Tagesschau")
        #expect(result.next?.title == "Wetter")
    }

    @Test func exaktAnStartgrenzeLaeuftBereits() {
        let programmes = [programme("Tagesschau", startOffset: 0, stopOffset: 900)]
        let result = NowNext.select(from: programmes, at: start)

        #expect(result.now?.title == "Tagesschau")
    }

    @Test func exaktAnStopgrenzeLaeuftNichtMehr() {
        // Tagesschau endet exakt bei `at` — sie läuft nicht mehr, ist aber Basis für „next".
        // Da direkt danach nichts beginnt (Lücke bis 1200), ist `next` die nächste kommende Sendung.
        let programmes = [
            programme("Tagesschau", startOffset: 0, stopOffset: 900),
            programme("Wetter", startOffset: 1200, stopOffset: 1500),
        ]
        let result = NowNext.select(from: programmes, at: start.addingTimeInterval(900))

        #expect(result.now == nil)
        #expect(result.next?.title == "Wetter")
    }

    @Test func programmluecke() {
        let programmes = [
            programme("Tagesschau", startOffset: 0, stopOffset: 900),
            programme("Wetter", startOffset: 1200, stopOffset: 1500),
        ]
        // Zwischen 900 und 1200 läuft nichts.
        let result = NowNext.select(from: programmes, at: start.addingTimeInterval(1000))

        #expect(result.now == nil)
        #expect(result.next?.title == "Wetter")
    }

    @Test func nichtsMehrKommend() {
        let programmes = [programme("Tagesschau", startOffset: 0, stopOffset: 900)]
        let result = NowNext.select(from: programmes, at: start.addingTimeInterval(2000))

        #expect(result.now == nil)
        #expect(result.next == nil)
    }

    @Test func leereListe() {
        let result = NowNext.select(from: [], at: start)

        #expect(result.now == nil)
        #expect(result.next == nil)
    }

    @Test func fehlendeEPGKennungStartetKeineAbfrage() {
        #expect(LiveProgrammeLayout.queryTVGID(nil) == nil)
        #expect(LiveProgrammeLayout.queryTVGID("") == nil)
        #expect(LiveProgrammeLayout.queryTVGID("ndr.de") == "ndr.de")
    }

    @Test func unsortierteEingabeWirdKorrektAusgewaehlt() {
        let programmes = [
            programme("Wetter", startOffset: 900, stopOffset: 1200),
            programme("Tagesschau", startOffset: 0, stopOffset: 900),
        ]
        let result = NowNext.select(from: programmes, at: start.addingTimeInterval(300))

        #expect(result.now?.title == "Tagesschau")
        #expect(result.next?.title == "Wetter")
    }

    @Test func ueberlappendeSendungenErsteGreift() {
        let programmes = [
            programme("Hauptprogramm", startOffset: 0, stopOffset: 900),
            programme("Nebenprogramm", startOffset: 300, stopOffset: 600),
        ]
        let result = NowNext.select(from: programmes, at: start.addingTimeInterval(400))

        #expect(result.now?.title == "Hauptprogramm")
    }

    // MARK: - Auswahl als Positionen (B-890)

    @Test func selectedIndicesPointAtTheChosenEntriesEvenWithEqualTitles() {
        let programmes = [
            programme("Gleich", startOffset: 600, stopOffset: 1200),
            programme("Gleich", startOffset: 0, stopOffset: 900),
            programme("Gleich", startOffset: 900, stopOffset: 1500),
        ]
        let chosen = NowNext.selectedIndices(from: programmes, at: start.addingTimeInterval(300))
        #expect(chosen.now == 1)
        #expect(chosen.next == 2)
    }

    @Test func selectedIndicesPickTheEarlierStartAndTheEarlierPositionOnATie() {
        let programmes = [
            programme("A", startOffset: 0, stopOffset: 900),
            programme("B", startOffset: 0, stopOffset: 900),
        ]
        #expect(NowNext.selectedIndices(from: programmes, at: start.addingTimeInterval(10)).now == 0)
    }

    @Test func selectedIndicesAndSelectAgree() {
        let programmes = [
            programme("Spät", startOffset: 2000, stopOffset: 3000),
            programme("Jetzt", startOffset: 0, stopOffset: 900),
            programme("Mitte", startOffset: 900, stopOffset: 2000),
        ]
        let at = start.addingTimeInterval(100)
        let chosen = NowNext.selectedIndices(from: programmes, at: at)
        let result = NowNext.select(from: programmes, at: at)
        #expect(result.now == chosen.now.map { programmes[$0] })
        #expect(result.next == chosen.next.map { programmes[$0] })
    }
}
