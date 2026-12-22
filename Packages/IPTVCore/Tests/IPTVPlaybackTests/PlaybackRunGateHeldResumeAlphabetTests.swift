import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4b (Plan 7): **Eingabe-Alphabet des Gegenmittels**, von den Starts Laden, Neuansatz und Medienwechsel aus und für beide
/// Profile („Sprung“ und „neu öffnen“). Jede Folge läuft am Gate und am unabhängigen Referenzmodell
/// (`PlaybackRunGateReferenceModel.swift`, aus den Tabellen des Plans 4.2 geschrieben, nicht aus dem Gate-Code); verglichen werden
/// Aufträge, Abfragen (auch das Prädikat `needsHeldRemedy`) und die am Gate gemessenen Invarianten B1–B8 (`checkResumeInvariants`).
///
/// Zwei neue Symbole (`seekTimedOut`, `reopenAnswer`) bringen das Alphabet auf 28; die Symbolzahl ist Vertrag.
enum HeldAlphabet {
    /// Alle Starts und Profile, von denen aus gesucht wird.
    static let combinations: [(RefHarness.Start, HeldResumeProfile)] = {
        let starts: [RefHarness.Start] = [.confirmedLoad, .load, .retryRun, .mediaChange]
        return starts.flatMap { start in HeldResumeProfile.allCases.map { (start, $0) } }
    }()

    /// Das Alphabet des Halts: Rohereignisse, Pause und Play, Proben, Sprung, Frist, Neuöffnen, Neuansatz (12 Symbole).
    static let haltAlphabet: [RefSymbol] = [
        .rawPlaying, .rawPaused, .pause, .play, .evPicture, .evFlow, .evStuck, .seek, .seekLanded, .seekTimedOut, .reopenAnswer, .retryEnd
    ]

    static func run(_ sequence: [RefSymbol], start: RefHarness.Start, resume: HeldResumeProfile) -> [String] {
        var harness = RefHarness(start, resume: resume)
        for symbol in sequence { harness.step(symbol) }
        return harness.problems
    }

    /// Das Halt-Alphabet bis Länge 4 von allen Starts und Profilen — **einmal** berechnet und von den benannten Invarianten-Tests nach
    /// ihrem Kennzeichen („B1:“ …) gefiltert.
    static let sweep: [String] = {
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: haltAlphabet, upTo: 4)
        var problems: [String] = []
        for (start, resume) in combinations {
            for sequence in sequences where problems.count < 200 {
                problems += run(sequence, start: start, resume: resume)
            }
        }
        return problems
    }()

    /// Die Befunde dieser Invariante (Kennzeichen am Anfang der Meldung nach dem Pfeil-Protokoll).
    static func problems(tag: String) -> [String] {
        sweep.filter { $0.contains(": \(tag)") }
    }
}

@Suite("Lauf-Gate – Alphabet des Gegenmittels")
struct PlaybackRunGateHeldResumeAlphabetTests {
    static let stuck5: [RefSymbol] = Array(repeating: .evStuck, count: 5)
    static let flow5: [RefSymbol] = Array(repeating: .evFlow, count: 5)

    @Test("Das Alphabet umfasst 28 Symbole: die 26 des Bildbeweises und zwei neue (Sprung im Halt mit abgelaufener Frist, Antwort auf das Neuöffnen)")
    func alphabetSize() {
        #expect(RefSymbol.allCases.count == 28)
        #expect(RefSymbol.allCases.filter { [.seekTimedOut, .reopenAnswer].contains($0) }.count == 2)
        // Das Alphabet der Übernahmephase bleibt bei 21 Symbolen: Die neuen gehören nicht dazu.
        #expect(PlaybackRunGateHandoffAlphabetTests.symbols.count == 21)
        #expect(!PlaybackRunGateHandoffAlphabetTests.symbols.contains(.seekTimedOut))
        #expect(!PlaybackRunGateHandoffAlphabetTests.symbols.contains(.reopenAnswer))
    }

    /// 28 + 784 + 21 952 = 22 764 Folgen je Start und Profil.
    @Test("Laden, Neuansatz, Medienwechsel: volles Alphabet bis Länge 3 folgt dem Modell und den Invarianten, beide Profile")
    func fullAlphabetUpToLengthThree() {
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: RefSymbol.allCases, upTo: 3)
        #expect(sequences.count == 22_764)
        var problems: [String] = []
        for (start, resume) in HeldAlphabet.combinations {
            for sequence in sequences where problems.count < 5 {
                problems += HeldAlphabet.run(sequence, start: start, resume: resume).map { "\(start)/\(resume): \($0)" }
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    @Test("Übernahme: volles Alphabet bis Länge 3 für beide Profile — kein Gegenmittel, R-B1 unverändert (D12)")
    func takeoverFullAlphabetBothProfiles() {
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: RefSymbol.allCases, upTo: 3)
        var problems: [String] = []
        for resume in HeldResumeProfile.allCases {
            for sequence in sequences where problems.count < 5 {
                problems += HeldAlphabet.run(sequence, start: .takeover, resume: resume).map { "\(resume): \($0)" }
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    @Test("Halt-Alphabet (12 Symbole) bis Länge 4 von allen Starts und Profilen folgt dem Modell und B1–B8")
    func haltAlphabetUpToLengthFour() {
        #expect(HeldAlphabet.sweep.isEmpty, "\(HeldAlphabet.sweep.prefix(5).joined(separator: "\n"))")
    }

    @Test("Pause und Play (Alphabet aus P1–P5, dazu Sprungende und Neuöffnen) bis Länge 5 von allen Starts und Profilen")
    func pausePlayAlphabetFromAllStarts() {
        let alphabet: [RefSymbol] = [.pause, .play, .rawPaused, .rawPlaying, .evPicture, .retryEnd, .seekLanded, .reopenAnswer]
        let sequences = PlaybackRunGateHandoffAlphabetTests.sequences(over: alphabet, upTo: 5)
        var problems: [String] = []
        for (start, resume) in HeldAlphabet.combinations {
            for sequence in sequences where problems.count < 5 {
                problems += HeldAlphabet.run(sequence, start: start, resume: resume).map { "\(start)/\(resume): \($0)" }
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    /// Die sechs gezielten langen Folgen aus Plan 7 und „wiederholtes Play vor Roh-Paused“ (K1), dazu der Deckel der Neuöffnungen.
    @Test("Gezielte lange Folgen: Sprung im Halt mit Frist, Stufe 3, Reife, Selbstanhalten, Neuansatz in der Phase, Laufende im Halt, K1, Deckel")
    func targetedLongSequences() {
        let sequences: [[RefSymbol]] = [
            // 1. Pause, Roh-Paused, Sprung, Frist, Play.
            [.rawPlaying, .evPicture, .pause, .rawPaused, .seek, .seekTimedOut, .play, .rawPlaying] + Self.flow5,
            [.rawPlaying, .evPicture, .pause, .rawPaused, .seek, .seekLanded, .play, .rawPlaying] + Self.flow5,
            [.rawPlaying, .evPicture, .pause, .seek, .rawPaused, .seekTimedOut, .play, .rawPlaying, .evFlow] + Self.stuck5,
            // 2. Pause, Play, fünf schlechte Proben, Stufe 3.
            [.rawPlaying, .evPicture, .pause, .rawPaused, .play, .rawPlaying, .seekLanded] + Self.stuck5 + Self.stuck5,
            // 3. Reife, Pause, Play: kein Gegenmittel.
            [.rawPlaying, .evPicture] + Self.flow5 + [.pause, .rawPaused, .play, .rawPlaying] + Self.stuck5,
            // 4. Selbstanhalten vor der Reife, spontanes Playing.
            [.rawPlaying, .evPicture, .rawPaused, .rawPlaying, .seekLanded] + Self.stuck5 + Self.flow5,
            [.rawPlaying, .evPicture, .rawPaused, .rawPlaying, .reopenAnswer, .rawPlaying, .evPicture] + Self.flow5,
            // 5. Neuansatz in offener Phase, Ablehnung, Play, Ja.
            [.rawPlaying, .evPicture, .retryEnd, .rawPlaying, .evPicture, .consentDenied, .rawPaused, .play, .consentGranted, .rawPlaying]
                + Self.stuck5,
            // 6. Laufende im Halt, Neuansatz, Play.
            [.rawPlaying, .evPicture, .pause, .rawPaused, .retryEnd, .rawPlaying, .evPicture, .play, .rawPlaying, .seekLanded] + Self.flow5,
            // K1: wiederholtes Play vor dem späten Roh-Paused.
            [.rawPlaying, .evPicture, .pause, .play, .play, .rawPaused, .play, .rawPlaying],
            [.rawPlaying, .evPicture, .pause, .play, .rawPaused, .play, .rawPaused, .rawPlaying],
            // K3: Selbstanhalten, Pausenwunsch, spontanes Playing.
            [.rawPlaying, .evPicture, .rawPaused, .pause, .rawPlaying, .rawPaused, .play, .rawPlaying],
            // K4a: Neuöffnung, Halt, Neuöffnung, Halt, Neuöffnung ohne Reife (Deckel).
            [.rawPlaying, .evPicture, .pause, .rawPaused, .play, .reopenAnswer, .rawPlaying, .evPicture, .pause, .rawPaused, .play, .reopenAnswer,
             .rawPlaying, .evPicture, .pause, .rawPaused, .play, .reopenAnswer],
            // K4b: Neuöffnung ausgegeben, bevor sie läuft kommt ein Pausenwunsch, ein Laufende oder ein Abbau.
            [.rawPlaying, .evPicture, .pause, .rawPaused, .play, .pause, .reopenAnswer, .play],
            [.rawPlaying, .evPicture, .pause, .rawPaused, .play, .retryEnd, .reopenAnswer, .rawPlaying],
            [.rawPlaying, .evPicture, .pause, .rawPaused, .play, .abandon, .reopenAnswer]
        ]
        var problems: [String] = []
        for (start, resume) in HeldAlphabet.combinations + [(.takeover, .seekBack), (.takeover, .reopen)] {
            for sequence in sequences {
                problems += HeldAlphabet.run(sequence, start: start, resume: resume).map { "\(start)/\(resume) \(sequence): \($0)" }
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    @Test("K1: Wiederholtes Play vor Roh-Paused gibt genau ein Gegenmittel je Halt, der späte Ausgleich keins")
    func repeatedPlayBeforeRawPaused() {
        var harness = RefHarness(.confirmedLoad)
        for symbol in [RefSymbol.pause, .play] { harness.step(symbol) }
        #expect(harness.lastOrders.contains(.resyncHeldPosition))
        harness.step(.play)
        #expect(!harness.lastOrders.contains(.resyncHeldPosition), "zweites Play im selben Halt")
        harness.step(.rawPaused)
        #expect(harness.lastOrders == [.sendPlay], "der späte Ausgleich")
        #expect(harness.remedyCount == 1)
        #expect(harness.problems.isEmpty, "\(harness.problems)")
    }

    @Test("Jeder neue Lauf hat seine eigene Reife: Reife, Neuansatz, Pause, Play ergibt wieder ein Gegenmittel")
    func maturityIsPerRun() {
        var harness = RefHarness(.confirmedLoad)
        for symbol in Self.flow5 + [RefSymbol.pause, .rawPaused, .play] { harness.step(symbol) }
        #expect(harness.remedyCount == 0, "gereift: kein Gegenmittel")
        for symbol in [RefSymbol.rawPlaying, .retryEnd, .rawPlaying, .evPicture, .pause, .rawPaused, .play] { harness.step(symbol) }
        #expect(harness.remedyCount == 1, "der neue Lauf ist unreif")
        #expect(harness.problems.isEmpty, "\(harness.problems)")
    }
}
