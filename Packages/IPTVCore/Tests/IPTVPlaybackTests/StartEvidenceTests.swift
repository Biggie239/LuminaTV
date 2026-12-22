import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Abschnitt 2, G4/G5): der Startbeleg.
@Suite("Startbeleg")
struct StartEvidenceTests {
    private let film = StartEvidence.MediaProfile(isLive: false)
    private let live = StartEvidence.MediaProfile(isLive: true)
    private let radio = StartEvidence.MediaProfile(isLive: false, expectsVideo: false)

    private func confirms(_ reading: StartEvidence.Reading, _ profile: StartEvidence.MediaProfile, steps: Int = 0) -> Bool {
        StartEvidence.confirms(reading, profile: profile, dataGrowthSteps: steps)
    }

    @Test("Bild, Ton und belegte Uhr bestätigen jedes Medium; nichts davon: nicht")
    func outputOrClockConfirms() {
        for profile in [film, live, radio] {
            #expect(confirms(.init(displayedPicturesGain: 1), profile))
            #expect(confirms(.init(audioGain: 1), profile))
            #expect(confirms(.init(clockProven: true), profile))
            #expect(!confirms(.init(), profile))
        }
    }

    @Test("Datenzufluss allein bestätigt nur Live und Radio — und nur wenn er wächst (zwei Ablesungen)")
    func dataFlowOnlyForLiveAndRadio() {
        let flowing = StartEvidence.Reading(readBytesGain: 50_000)
        #expect(!confirms(flowing, film, steps: 5))
        #expect(!confirms(flowing, live, steps: 1))
        #expect(!confirms(flowing, radio, steps: 1))
        #expect(confirms(flowing, live, steps: StartEvidence.requiredDataGrowthSteps))
        #expect(confirms(flowing, radio, steps: StartEvidence.requiredDataGrowthSteps))
        #expect(StartEvidence.requiredDataGrowthSteps == 2)
    }

    @Test("Orte: Vergleich nur innerhalb einer Art, mit Toleranz")
    func locationOrdering() {
        #expect(RunLocation.seconds(10.6).isBeyond(.seconds(10)))
        #expect(!RunLocation.seconds(10.5).isBeyond(.seconds(10)))
        #expect(RunLocation.fraction(0.51).isBeyond(.fraction(0.5)))
        #expect(!RunLocation.fraction(0.505).isBeyond(.fraction(0.5)))
        #expect(!RunLocation.fraction(0.9).isBeyond(.seconds(1)))
    }
}
