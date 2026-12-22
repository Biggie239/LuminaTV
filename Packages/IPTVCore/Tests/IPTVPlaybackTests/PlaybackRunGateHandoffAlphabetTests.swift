import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b (Neuentwurf N8, K1, K7): **Eingabe-Alphabet der Übernahmephase**, vollständig aufgezählt statt
/// einzeln gewählt. Jede Folge läuft gleichzeitig am Gate und am unabhängigen Referenzmodell
/// (`PlaybackRunGateReferenceModel.swift`); verglichen werden Aufträge, Abfragen und die Invarianten H1–H7:
///
/// - **H1** Bei offener Phase gibt es kein `.playing`, keinen Uhrstart und kein Entstummen.
/// - **H2** Ein Neuansatz beendet die Phase nie (Stufe und Ticket bleiben, der Bildvorbehalt beginnt neu).
/// - **H3** `openMedia(muted:)` stimmt mit dem Modell überein (`audioHeld`).
/// - **H4** Höchstens eine offene Anfrage, als letzter Auftrag, nur mit eigenem Bild.
/// - **H5** Nach einer Ablehnung startet nichts bis `play()` (aus H1 und der Stufe, hier eigens geprüft).
/// - **H6** Der Abbruch folgt genau seiner Bedingung, danach ist Ruhe.
/// - **H7** Eine fremde Antwort ändert den Wert nicht.
@Suite("Lauf-Gate – Alphabet der Übernahmephase")
struct PlaybackRunGateHandoffAlphabetTests {
    /// Das Alphabet der Übernahmephase aus D2-3b (21 Symbole); die Symbole der Statistikproben stehen in
    /// `PlaybackRunGateHeldStartAlphabetTests`.
    static let symbols: [RefSymbol] = RefSymbol.allCases.filter {
        ![.evFlow, .evStuck, .evFlowNoVideo, .evGap, .seekLanded, .seekTimedOut, .reopenAnswer].contains($0)
    }

    /// Alle Folgen der Längen 1 bis `maxLength` über `alphabet`.
    static func sequences(over alphabet: [RefSymbol], upTo maxLength: Int) -> [[RefSymbol]] {
        var all: [[RefSymbol]] = []
        var level: [[RefSymbol]] = [[]]
        for _ in 1...maxLength {
            level = level.flatMap { prefix in alphabet.map { prefix + [$0] } }
            all += level
        }
        return all
    }

    static func run(_ sequence: [RefSymbol], start: RefHarness.Start) -> [String] {
        var harness = RefHarness(start)
        for symbol in sequence { harness.step(symbol) }
        return harness.problems
    }

    /// Das volle Produkt bis Länge 4 (21 Symbole, 204 204 Folgen) gegen das Modell.
    @Test("Übernahme: volles Produkt bis Länge 4 folgt dem Modell und den Invarianten H1–H7")
    func fullProductUpToLengthFour() {
        let sequences = Self.sequences(over: Self.symbols, upTo: 4)
        var problems: [String] = []
        for sequence in sequences where problems.count < 5 {
            problems += Self.run(sequence, start: .takeover)
        }
        #expect(sequences.count == 204_204)
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    /// 120 Reihenfolgen der fünf Kernereignisse, dazu jedes Störsymbol an jeder der sechs Positionen.
    @Test("Übernahme: 120 Permutationen mit jedem Störsymbol an jeder Position")
    func permutationsWithDisturbance() {
        let core: [RefSymbol] = [.rawPlaying, .evAudio, .evClock, .evPicture, .consentGranted]
        let disturbances: [RefSymbol] = RefSymbol.allCases.filter { !core.contains($0) }
        let permutations = PlaybackRunGateAlphabetSupport.permutations(core)
        #expect(permutations.count == 120)
        var problems: [String] = []
        var runs = 0
        for order in permutations {
            for disturbance in disturbances {
                for position in 0...order.count {
                    var sequence = order
                    sequence.insert(disturbance, at: position)
                    runs += 1
                    if problems.count < 5 { problems += Self.run(sequence, start: .takeover) }
                }
            }
        }
        #expect(runs == 120 * disturbances.count * 6)
        #expect(problems.isEmpty, "\(problems.prefix(5).joined(separator: "\n"))")
    }

    /// Die 120 Reihenfolgen der Kernereignisse ohne Störsymbol, jeweils vor der Entscheidung: nichts startet (H1).
    @Test("Übernahme: vor der Entscheidung kein „spielt“, kein Uhrstart, keine verankerte Ersatzuhr (120 Reihenfolgen)")
    func nothingStartsBeforeTheDecision() {
        let core: [RefSymbol] = [.rawPlaying, .bufferEdge, .evAudio, .evClock, .evPicture]
        var problems: [String] = []
        for order in PlaybackRunGateAlphabetSupport.permutations(core) {
            for answer in [RefSymbol.consentGranted, .consentDenied] {
                var harness = RefHarness(.takeover)
                for symbol in order {
                    harness.step(symbol)
                    let run = harness.gate.currentOrIssue
                    if harness.gate.handoff != .none, harness.gate.permits(.publishPlaying, for: run) || harness.gate.permits(.anchorWallClock, for: run) {
                        problems.append("\(order) nach \(symbol)")
                    }
                    if harness.lastOrders.contains(.publish(.playing)) || harness.lastOrders.contains(.startWallClock) { problems.append("\(order)") }
                }
                harness.step(answer)
                problems += harness.problems
            }
        }
        #expect(problems.isEmpty, "\(problems.prefix(5))")
    }

    /// H2/H3 am Neuansatz, an dem sich die Fehlerklasse zeigte: Nach Ton vor Bild, nach Freigabe und nach
    /// Ablehnung ist der neue Lauf stumm, behält Ticket und Stufe und fragt erst nach seinem eigenen Bild.
    @Test("H2/H3: Neuansatz erbt die Phase, öffnet stumm, fragt erst mit dem eigenen Bild")
    func retryInheritsThePhase() {
        for prefix: [RefSymbol] in [
            [.rawPlaying, .evAudio], [.rawPlaying, .evPicture, .consentDenied], [.rawPlaying, .evPicture, .consentDenied, .play, .consentDenied]
        ] {
            var harness = RefHarness(.takeover)
            for symbol in prefix { harness.step(symbol) }
            guard let ticket = harness.gate.handoffTicket else {
                Issue.record("Die Phase fehlt vor dem Neuansatz: \(prefix)")
                continue
            }
            harness.step(.retryEnd)
            #expect(harness.gate.handoffTicket == ticket, "dasselbe Ticket: \(prefix)")
            #expect(harness.gate.handoff == .open(ticket, .awaitingPicture), "Bildvorbehalt von vorn: \(prefix)")
            #expect(harness.gate.audioHeld, "neuer Lauf stumm: \(prefix)")
            #expect(harness.problems.isEmpty, "\(harness.problems)")
        }
    }

    /// H5: Nach einer Ablehnung bleibt alles stumm und angehalten, bis ein Play erneut fragt und die Sitzung zustimmt.
    @Test("H5: nach Ablehnung startet nichts bis zum erneuten Play und einem Ja")
    func nothingStartsAfterDenialUntilPlayAndConsent() {
        var harness = RefHarness(.takeover)
        for symbol in [RefSymbol.rawPlaying, .evPicture, .consentDenied, .rawPaused, .rawPlaying, .evPicture, .evClock, .seek, .bufferEdge] {
            harness.step(symbol)
            let run = harness.gate.currentOrIssue
            #expect(!harness.gate.permits(.publishPlaying, for: run) && !harness.gate.permits(.anchorWallClock, for: run))
            #expect(harness.gate.audioHeld)
        }
        harness.step(.play)
        #expect(harness.gate.consentOpen, "Play fragt neu")
        harness.step(.consentGranted)
        #expect(harness.gate.handoff == .none)
        #expect(harness.problems.isEmpty, "\(harness.problems)")
    }
}

enum PlaybackRunGateAlphabetSupport {
    static func permutations<T>(_ items: [T]) -> [[T]] {
        guard items.count > 1 else { return [items] }
        return items.indices.flatMap { index -> [[T]] in
            var rest = items
            let head = rest.remove(at: index)
            return permutations(rest).map { [head] + $0 }
        }
    }
}
