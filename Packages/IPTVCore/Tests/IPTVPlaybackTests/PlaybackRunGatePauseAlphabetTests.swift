import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Neuentwurf N8, K2, K4, K7): **Eingabe-Alphabet von Pause und Play** am Befehlsbuch. Alle Folgen
/// bis Länge 6 laufen von einem bestätigten Lauf aus am Gate und am unabhängigen Referenzmodell. Die Symbole
/// Zuwachs und Ablesung sind Eingänge, die das Buch **nicht** beeinflussen dürfen (die Zuwachsregel entfällt, K2).
///
/// - **P1** Roh-`Paused` ergibt genau dann `[.sendPlay]`, wenn kein Wunsch besteht und ein offener, überholter
///   Eintrag existiert.
/// - **P2** Nach Roh-`Paused` ist kein Eintrag offen.
/// - **P4** Bei Wunsch oder Selbstanhalten gibt es kein `.playing`, keinen Uhrstart und kein `anchorWallClock`.
/// - **P5** Ein Neuansatz leert das Buch.
@Suite("Lauf-Gate – Alphabet von Pause und Play")
struct PlaybackRunGatePauseAlphabetTests {
    static let alphabet: [RefSymbol] = [.pause, .play, .rawPaused, .rawPlaying, .evPicture, .evPictureNoGrowth, .retryEnd]

    @Test("Pause und Play: alle Folgen bis Länge 6 folgen dem Modell (P1, P2, P4, P5)")
    func pausePlayFollowsTheModel() {
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: Self.alphabet, upTo: 6)
        #expect(sequences.count == 137_256)
        var problems: [String] = []
        for sequence in sequences where problems.count < 5 {
            var harness = RefHarness(.confirmedLoad)
            for symbol in sequence {
                let before = harness.gate
                harness.step(symbol)
                guard let run = harness.gate.current else { continue }
                // P1: Die Antwort ist genau dann `[.sendPlay]`, wenn kein Wunsch besteht und der Eintrag überholt ist.
                if symbol == .rawPaused, before.phase != .opening {
                    let answeredWithPlay = harness.lastOrders == [.sendPlay]
                    let expected = !before.plan.pauseIntent && before.ledger.openPause?.overtaken == true
                    if answeredWithPlay != expected { problems.append("P1 \(sequence)") }
                    // P2: danach ist kein Eintrag offen.
                    if harness.gate.ledger.openPause != nil { problems.append("P2 \(sequence)") }
                }
                // P4: bei Wunsch oder Selbstanhalten nichts, was nach Wiedergabe aussieht.
                if harness.gate.pauseStand != .none || harness.gate.selfHalted {
                    if harness.lastOrders.contains(.publish(.playing)) || harness.lastOrders.contains(.startWallClock) {
                        problems.append("P4 \(sequence)")
                    }
                    if harness.gate.permits(.anchorWallClock, for: run) || harness.gate.permits(.publishPlaying, for: run) {
                        problems.append("P4 permits \(sequence)")
                    }
                }
                // P5: ein Neuansatz leert das Buch.
                if symbol == .retryEnd, before.current != harness.gate.current, harness.gate.ledger.openPause != nil {
                    problems.append("P5 \(sequence)")
                }
            }
            problems += harness.problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    @Test("Pflichtfall (K2): Pause, Play, Zuwachs, Play, Paused ergibt genau ein automatisches Play, ein zweites Paused .paused")
    func mandatoryCase() {
        var (gate, run) = GateRig.confirmedRun()
        _ = gate.requestPause()
        _ = gate.requestPlay()
        _ = gate.noteEvidence(.init(evidence: .init(displayedPicturesGain: 2), outputGrew: true), for: run)
        _ = gate.requestPlay()
        #expect(gate.receive(.paused, stamp: GateRig.stamp(gate)).plain == [.sendPlay])
        #expect(gate.receive(.paused, stamp: GateRig.stamp(gate)).plain == [.freezeWallClock, .publish(.paused)])
    }
}
