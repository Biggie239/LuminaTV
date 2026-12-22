import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (G2): Bei bekannter Laufzeit folgt ohne Ortsbeleg nie `.ended`. E-Tab: Laufzeit
/// bekannt oder nicht × Beleglagen × Folge-Lagen × Budget, mit einer Erwartung, die nicht aus der
/// Implementierung abgeleitet ist.
@Suite("Ende-Urteil: Ortsbeleg (G2, E-Tab)")
struct RunEndLocationEvidenceTests {
    private let expected = 6_000.0
    /// Die Sprung-ID, deren Landung der Folgelauf belegt (und die noch die aktuelle ist).
    static let landingSeek = 1

    private func decide(_ facts: RunEndFacts) -> RunEndVerdict {
        PlaybackEndDecision.decideRunEnd(facts, maxRetries: 3)
    }

    private func facts(
        expected: TimeInterval?, time: TimeInterval?, position: Double?, retries: Int,
        followUp: RunEndFacts.FollowUp?, unconfirmed: Bool = false
    ) -> RunEndFacts {
        RunEndFacts(
            kind: .onDemand, expectedDuration: expected, lastCredibleTime: time, lastPosition: position,
            retriesWithoutProgress: retries, followUp: followUp, seekUnconfirmed: unconfirmed,
            currentSeekID: Self.landingSeek
        )
    }

    @Test("G2-Negativfolge: Sprung auf 98 %, Neuansatz, VLC spielt am Anfang, Abriss — nie .ended")
    func lateJumpThenRestartFromBeginningNeverEnds() {
        // Erster Abriss nach Sprung auf 98 %: Ort unbestätigt, also kein Beleg → Neuansatz.
        let first = decide(facts(expected: expected, time: nil, position: nil, retries: 0, followUp: nil, unconfirmed: true))
        #expect(first == .retry(at: .startWithoutSeek))
        // Folgelauf: Ansatzstelle 98 % (5 880 s), aber die Landung ist nicht belegt; VLC spielte am Anfang.
        let late = RunEndFacts.FollowUp(anchorTime: 5_880)
        #expect(decide(facts(expected: expected, time: nil, position: nil, retries: 1, followUp: late)) == .retry(at: .startWithoutSeek))
        #expect(decide(facts(expected: expected, time: 3, position: nil, retries: 1, followUp: late)) == .retry(at: .fraction(3 / expected)))
        // Deckel erschöpft: Fehler statt „gesehen".
        #expect(decide(facts(expected: expected, time: nil, position: nil, retries: 3, followUp: late)) == .failed)
    }

    @Test("G2-Positivfolge: echte späte Landung ist das Titelende")
    func provenLateLandingEnds() {
        let proven = RunEndFacts.FollowUp(anchorTime: 5_880, landingProven: true, landingSeekID: Self.landingSeek)
        #expect(decide(facts(expected: expected, time: nil, position: nil, retries: 1, followUp: proven)) == .ended)
        // Mit bestätigter Endposition entscheidet der Ortsbeleg selbst.
        #expect(decide(facts(expected: expected, time: 5_990, position: nil, retries: 1, followUp: proven)) == .ended)
    }

    @Test("Späte Ansatzstelle mit Landung, aber früher Zeitbeleg: der Beleg gilt, nicht die Ausnahme")
    func evidenceBeatsLateException() {
        let proven = RunEndFacts.FollowUp(anchorTime: 5_880, landingProven: true, landingSeekID: Self.landingSeek)
        #expect(decide(facts(expected: expected, time: 10, position: nil, retries: 1, followUp: proven)) == .retry(at: .fraction(10 / expected)))
    }

    @Test("Nachgewiesene Landung bei früher Ansatzstelle ist kein Titelende")
    func provenLandingEarlyAnchorDoesNotEnd() {
        let early = RunEndFacts.FollowUp(anchorTime: 1_000, landingProven: true, landingSeekID: Self.landingSeek)
        #expect(decide(facts(expected: expected, time: nil, position: nil, retries: 1, followUp: early)) == .retry(at: .startWithoutSeek))
    }

    @Test("Unbestätigter Sprung entzieht Zeit und Position den Beleg")
    func unconfirmedSeekIgnoresTimeAndPosition() {
        // Ohne den Riegel wäre 5 990 s ein Titelende; mit ihm ist es ein Neuansatz ohne Stelle
        // (die Stelle wäre das nie erreichte Ziel).
        #expect(decide(facts(expected: expected, time: 5_990, position: 0.99, retries: 0, followUp: nil, unconfirmed: true)) == .retry(at: .startWithoutSeek))
        #expect(decide(facts(expected: expected, time: 5_990, position: nil, retries: 3, followUp: nil, unconfirmed: true)) == .failed)
    }

    private enum Evidence: CaseIterable {
        case none, earlyTime, endTime, endPosition, earlyPosition

        var time: TimeInterval? {
            switch self {
            case .earlyTime: 100
            case .endTime: 5_990
            default: nil
            }
        }

        var position: Double? {
            switch self {
            case .endPosition: 0.99
            case .earlyPosition: 0.2
            default: nil
            }
        }

        var isEarly: Bool { self == .earlyTime || self == .earlyPosition }
        var isEnd: Bool { self == .endTime || self == .endPosition }
    }

    private enum Follow: CaseIterable {
        case none, anchorEarly, anchorLateUnproven, anchorLateProven

        var followUp: RunEndFacts.FollowUp? {
            switch self {
            case .none: nil
            case .anchorEarly: .init(anchorTime: 100)
            case .anchorLateUnproven: .init(anchorTime: 5_900)
            case .anchorLateProven: .init(anchorTime: 5_900, landingProven: true, landingSeekID: RunEndLocationEvidenceTests.landingSeek)
            }
        }
    }

    @Test("E-Tab: Laufzeit × Beleglage × Folge-Lage × Deckel")
    func verdictTable() {
        for known in [true, false] {
            for evidence in Evidence.allCases {
                for follow in Follow.allCases {
                    for retries in [0, 2, 3] {
                        let verdict = decide(facts(
                            expected: known ? expected : nil, time: evidence.time, position: evidence.position,
                            retries: retries, followUp: follow.followUp
                        ))
                        let want = Self.expectedVerdict(known: known, evidence: evidence, follow: follow, retries: retries)
                        #expect(verdict == want, "known=\(known) \(evidence) \(follow) retries=\(retries)")
                    }
                }
            }
        }
    }

    /// Erwartung als Prosa-Tabelle, nicht als Spiegel der Implementierung.
    private static func expectedVerdict(known: Bool, evidence: Evidence, follow: Follow, retries: Int) -> RunEndVerdict {
        let point: RetryPoint
        if known, let time = evidence.time {
            point = .fraction(time / 6_000)
        } else if let position = evidence.position {
            point = .fraction(position)
        } else {
            point = .startWithoutSeek
        }
        let retry: RunEndVerdict = retries >= 3 ? .failed : .retry(at: point)
        if known {
            if evidence.isEnd { return .ended }
            if evidence.isEarly { return retry }
            return follow == .anchorLateProven ? .ended : retry
        }
        // Laufzeit unbekannt: erster Abriss Neuansatz; Folge-Epoche ohne Fortschritt über Anker + 5 s endet.
        guard follow != .none else { return retry }
        let anchor: TimeInterval = follow == .anchorEarly ? 100 : 5_900
        return (evidence.time ?? -1) > anchor + 5 ? retry : .ended
    }
}
