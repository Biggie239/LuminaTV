import Testing
import Foundation
@testable import IPTVSync

/// B-908 P3: die Fortsetzen-Entscheidung über Fassungen (§19 K13) als reine Funktion.
@Suite struct TitleResumeDecisionTests {
    @Test func gleicheUhrzeitBeiGleicherDauerUndAngebotBeiAbweichung() {
        func snapshot(_ stream: String, position: Double, duration: Double) -> WatchProgressSnapshot {
            WatchProgressSnapshot(
                streamID: stream, sourceID: nil, kind: .vod, positionSeconds: position, durationSeconds: duration,
                updatedAt: .now, finished: false, displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
            )
        }
        let stand = snapshot("a", position: 1800, duration: 6000)
        #expect(TitleResumeDecision.decide(authoritative: stand, playingStreamID: "a", playingDuration: 1) == .resume(atSeconds: 1800))
        let near = TitleResumeDecision.decide(authoritative: stand, playingStreamID: "b", playingDuration: 6300)
        #expect(near == .resume(atSeconds: 1800), "5 % Abweichung")
        #expect(TitleResumeDecision.decide(authoritative: stand, playingStreamID: "b", playingDuration: 6600) == .resume(atSeconds: 1800), "9,1 % Abweichung")
        #expect(TitleResumeDecision.decide(authoritative: stand, playingStreamID: "b", playingDuration: 7000) == .offer(atSeconds: 1800), "mehr als 10 %")
        #expect(TitleResumeDecision.decide(authoritative: stand, playingStreamID: "b", playingDuration: 5000) == .offer(atSeconds: 1800), "kürzere Fassung")
        let unknown = TitleResumeDecision.decide(authoritative: stand, playingStreamID: "b", playingDuration: nil)
        #expect(unknown == .resume(atSeconds: 1800), "keine belegte Abweichung")
        #expect(TitleResumeDecision.decide(authoritative: nil, playingStreamID: "b", playingDuration: 1) == .none)
    }
}
