import Testing
import Foundation
@testable import IPTVEPG

@Suite struct LiveProgrammeLayoutTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func programme(
        _ title: String,
        startOffset: TimeInterval,
        stopOffset: TimeInterval,
        desc: String? = nil
    ) -> ProgrammeInfo {
        ProgrammeInfo(
            title: title,
            start: start.addingTimeInterval(startOffset),
            stop: start.addingTimeInterval(stopOffset),
            desc: desc
        )
    }

    @Test(arguments: [
        (offset: -600.0, expected: 0.0),
        (offset: 900.0, expected: 0.5),
        (offset: 2_400.0, expected: 1.0)
    ])
    func fortschrittWirdAufNullBisEinsGeklemmt(offset: TimeInterval, expected: Double) {
        let programme = programme("Jetzt", startOffset: 0, stopOffset: 1_800)
        let progress = LiveProgrammeLayout.progress(
            for: programme,
            at: start.addingTimeInterval(offset)
        )

        #expect(progress == expected)
    }

    @Test(arguments: [900.0, 300.0])
    func fortschrittIstBeiUngueltigemZeitraumNull(stopOffset: TimeInterval) {
        let programme = programme("Defekt", startOffset: 900, stopOffset: stopOffset)

        #expect(LiveProgrammeLayout.progress(for: programme, at: start) == 0)
    }

    @Test func beschreibungIstStandardmaessigNil() {
        let programme = programme("Tagesschau", startOffset: 0, stopOffset: 900)

        #expect(programme.desc == nil)
    }

    @Test func beschreibungWirdUebernommen() {
        let programme = programme(
            "Tagesschau",
            startOffset: 0,
            stopOffset: 900,
            desc: "Die Nachrichtensendung."
        )

        #expect(programme.desc == "Die Nachrichtensendung.")
    }
}
