import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4 (K10): **Alphabet des Start-Rücksprungs, des Bildbeweises und des Rücksprungs.** Jede Folge läuft am Gate und am
/// unabhängigen Referenzmodell (`PlaybackRunGateReferenceModel.swift`, aus den Plantabellen geschrieben). Die Symbole der
/// Statistikproben tragen **Raten** (`evFlow`, `evStuck`, `evFlowNoVideo`, `evGap`), nie das erwartete Urteil.
///
/// Zusätzlich zu H1–H9 (D2-3b) gelten, am Gate gemessen:
/// - **A1** Der Start-Rücksprung steht nur im Start einer Übernahme, unmittelbar vor `sendPlay`, genau einmal; nie in einem Schritt.
/// - **A2** Über den Start hinaus höchstens ein weiterer Rücksprung je Übernahmelauf (R-B1/R-B2, gemeinsamer Merker); nie im Haltezustand (außer als Teil eines freigegebenen
///   Fortsetzens), nie bei offenem Urteil, nie im Neuansatz-Lauf, nie für einen fremden Lauf.
/// - **A3** Der Rücksprung gibt selbst Ton, „spielt“ oder Uhr frei.
/// - **A4** Der Beweis schreitet nur in zählbaren Proben fort.
/// - **A5** Die Bildfreigabe höchstens einmal je Lauf und bei einer Übernahme erst nach eigenem Bild.
@Suite("Lauf-Gate – Alphabet des Bildbeweises")
struct PlaybackRunGateHeldStartAlphabetTests {
    /// Das Alphabet des Beweises: Rohereignisse, Proben, Pause, Zustimmung und Neuansatz.
    static let proofAlphabet: [RefSymbol] = [
        .rawPlaying, .rawPaused, .evFlow, .evStuck, .evFlowNoVideo, .evGap, .pause, .play, .consentDenied, .consentGranted,
        .seek, .seekLanded, .retryStall
    ]

    static func run(_ sequence: [RefSymbol], start: RefHarness.Start = .takeover) -> [String] {
        var harness = RefHarness(start)
        for symbol in sequence { harness.step(symbol) }
        return harness.problems
    }

    /// Die Anzahl der Symbole ist Teil des Vertrags: Fällt eines unbemerkt aus der Aufzählung, wird es hier rot.
    @Test("Das Alphabet umfasst 28 Symbole, davon 5 neue für Statistikproben und Sprungende und 2 für das Gegenmittel (D2-4b)")
    func alphabetSize() {
        #expect(RefSymbol.allCases.count == 28)
        let new: [RefSymbol] = [.evFlow, .evStuck, .evFlowNoVideo, .evGap, .seekLanded]
        #expect(RefSymbol.allCases.filter(new.contains).count == 5)
        #expect(PlaybackRunGateHandoffAlphabetTests.symbols.count == 21)
    }

    /// 28 + 784 + 21 952 = 22 764 Folgen über das volle Alphabet bis Länge 3.
    @Test("Übernahme: volles Alphabet bis Länge 3 folgt dem Modell und den Invarianten H1–H9, A1–A5")
    func fullAlphabetUpToLengthThree() {
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: RefSymbol.allCases, upTo: 3)
        var problems: [String] = []
        for sequence in sequences where problems.count < 5 { problems += Self.run(sequence) }
        #expect(sequences.count == 22_764)
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    /// 13 + 169 + 2 197 + 28 561 + 371 293 Folgen bis Länge 5 wären zu viel; Länge 5 nur über die Kernsymbole des Beweises.
    @Test("Übernahme: Beweis-Alphabet (13 Symbole) bis Länge 4 folgt dem Modell und den Invarianten")
    func proofAlphabetUpToLengthFour() {
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: Self.proofAlphabet, upTo: 4)
        var problems: [String] = []
        for sequence in sequences where problems.count < 5 { problems += Self.run(sequence) }
        #expect(sequences.count == 13 + 169 + 2_197 + 28_561)
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    /// Das Urteil braucht fünf Proben; Folgen der Länge 5 bis 7 über die Proben und je ein Störsymbol an jeder Stelle.
    @Test("Übernahme: fünf Proben mit jedem Störsymbol an jeder Position (Rücksprung und Fehlerweg)")
    func samplesWithDisturbanceAtEveryPosition() {
        let kinds: [[RefSymbol]] = [
            [.rawPlaying, .evStuck, .evStuck, .evStuck, .evStuck, .evStuck],
            [.rawPlaying, .evFlow, .evFlow, .evFlow, .evFlow, .evFlow],
            [.rawPlaying, .evStuck, .evStuck, .evFlow, .evFlow, .evFlow],
            [.rawPlaying, .evFlowNoVideo, .evStuck, .evStuck, .evStuck, .evStuck, .evStuck]
        ]
        let disturbances = RefSymbol.allCases
        var problems: [String] = []
        var runs = 0
        for base in kinds {
            for disturbance in disturbances {
                for position in 0...base.count {
                    var sequence = base
                    sequence.insert(disturbance, at: position)
                    runs += 1
                    if problems.count < 5 { problems += Self.run(sequence) }
                }
            }
        }
        #expect(runs == kinds.reduce(0) { $0 + ($1.count + 1) * disturbances.count })
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    /// Gezielte lange Folgen (K10): Ablehnung → Play → Ja → Rücksprung → weitere schlechte Proben und ähnliche.
    @Test("Gezielte lange Folgen: Ablehnung, Play, Ja, Rücksprung, weitere schlechte Proben und Verwandte")
    func targetedLongSequences() {
        let stuck5: [RefSymbol] = Array(repeating: .evStuck, count: 5)
        let flow5: [RefSymbol] = Array(repeating: .evFlow, count: 5)
        let sequences: [[RefSymbol]] = [
            [.rawPlaying, .evPicture, .consentDenied, .rawPaused, .play, .consentGranted, .rawPlaying] + stuck5 + stuck5,
            [.rawPlaying, .evPicture, .consentDenied, .rawPaused, .play, .consentDenied, .play, .consentGranted] + stuck5,
            [.rawPlaying] + stuck5 + [.pause, .rawPaused, .play, .rawPlaying] + stuck5,
            [.rawPlaying, .evFlow, .evFlow, .pause, .rawPaused, .play, .consentGranted, .rawPlaying] + stuck5 + flow5,
            [.rawPlaying, .evStuck, .evStuck, .pause, .play, .evStuck, .evStuck, .evStuck],
            [.rawPlaying, .evStuck, .evGap, .evStuck, .evStuck, .evStuck, .evStuck, .evStuck],
            [.rawPlaying, .evFlowNoVideo, .evFlowNoVideo, .evStuck, .evStuck, .evStuck, .evStuck, .evStuck],
            [.rawPlaying, .evStuck, .seek, .seekLanded] + stuck5 + [.pause, .rawPaused, .play],
            [.rawPlaying, .evStuck, .rawPaused, .rawPlaying] + stuck5 + stuck5,
            [.rawPlaying, .evStuck, .retryStall, .rawPlaying] + stuck5 + stuck5,
            [.rawPlaying, .evStuck, .evStuck, .retryEnd, .rawPlaying, .evPicture, .consentDenied] + stuck5,
            [.rawPlaying] + stuck5 + [.foreignRun, .foreignTicket, .consentGranted] + stuck5 + [.abandon] + stuck5
        ]
        var problems: [String] = []
        for sequence in sequences { problems += Self.run(sequence) }
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    @Test("A1: Der Start einer Übernahme enthält den Rücksprung unmittelbar vor sendPlay, der eines Ladelaufs nicht")
    func startOrdersCarryTheRewind() throws {
        let takeover = RefHarness(.takeover)
        let rewind = try #require(takeover.startOrders.firstIndex(of: .rewindToStart))
        #expect(takeover.startOrders[rewind + 1] == .sendPlay)
        #expect(takeover.startOrders.filter { $0 == .rewindToStart }.count == 1)
        #expect(takeover.problems.isEmpty, "\(takeover.problems)")
        #expect(!RefHarness(.confirmedLoad).startOrders.contains(.rewindToStart))
    }

    @Test("A2/A4: Ein Neuansatz beendet Beweis und Rücksprung")
    func retryEndsRewindAndProof() {
        var harness = RefHarness(.takeover)
        for symbol in [RefSymbol.rawPlaying, .evFlow, .evStuck, .retryStall] { harness.step(symbol) }
        // D2-4b: Der Beweis läuft in jedem Lauf, löst im Neuansatz aber nie einen Rücksprung aus.
        #expect(!harness.gate.takeoverRun && harness.gate.pictureProof == HeldStartPictureProof())
        #expect(!harness.lastOrders.contains(.rewindToStart), "der Neuansatz springt nicht zurück")
        for symbol in [RefSymbol.rawPlaying] + Array(repeating: RefSymbol.evStuck, count: 8) { harness.step(symbol) }
        #expect(harness.problems.isEmpty, "\(harness.problems)")
    }
}
