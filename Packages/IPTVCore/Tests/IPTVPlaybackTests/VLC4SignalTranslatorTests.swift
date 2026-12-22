import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-930 D2-1: Übersetzer der 4.x-Rohereignisse. Das Eingabe-Alphabet wird vollständig
/// aufgezählt: jeder Laufzustand × jedes Ereignis × jeder Stempel. Die Schutzbedingung der
/// Ein Stopp-, Ende- oder Fehlersignal bestimmt den Lauf nur, wenn es zur
/// aktuellen Epoche gehört, belegt ist und durch das Ende-Urteil läuft.
@Suite("VLC4SignalTranslator – Ereignisse auf Rohzustände")
struct VLC4SignalTranslatorTests {
    typealias Translator = VLC4SignalTranslator
    typealias Out = VLC4SignalTranslator.Output

    private enum Step {
        case opened
        case ownMediaChange
        case ownStop
        /// Beleg mit Stempel der aktuellen Epoche.
        case life
        case synthesizedOpening
        case event(Translator.Event)
    }

    /// Laufzustand, erreicht über eine Vorgeschichte im aktiven Lauf.
    private struct Scenario {
        let name: String
        let prelude: [Step]
        /// Erwartung für `Stopping` und `Stopped`.
        let stop: Out?
        /// Terminal: außer einem Startbefehl erzeugt nichts mehr eine Ausgabe — auch kein `opening`.
        let terminal: Bool
    }

    private static let scenarios: [Scenario] = [
        Scenario(name: "frisch", prelude: [], stop: nil, terminal: false),
        Scenario(name: "Medienwechsel, frisch", prelude: [.ownMediaChange], stop: nil, terminal: false),
        Scenario(name: "nur Zustand playing", prelude: [.event(.playing)], stop: nil, terminal: false),
        Scenario(name: "nur Zustand paused", prelude: [.event(.paused)], stop: nil, terminal: false),
        Scenario(name: "Medienwechsel, playing ohne opening", prelude: [.ownMediaChange, .event(.playing)], stop: nil, terminal: false),
        Scenario(name: "nur Beleg, ohne opening", prelude: [.life], stop: nil, terminal: false),
        Scenario(name: "opening, ohne Beleg", prelude: [.event(.opening)], stop: nil, terminal: false),
        Scenario(name: "opening + playing + paused, ohne Beleg", prelude: [.event(.opening), .event(.playing), .event(.paused)], stop: nil, terminal: false),
        Scenario(name: "nur gepuffert", prelude: [.event(.opening), .event(.buffering(0.5))], stop: nil, terminal: false),
        Scenario(name: "opening + Beleg", prelude: [.event(.opening), .life], stop: .runEnded, terminal: false),
        Scenario(name: "Beleg, dann opening", prelude: [.life, .event(.opening)], stop: nil, terminal: false),
        Scenario(
            name: "Medienwechsel, Beleg, dann opening", prelude: [.ownMediaChange, .life, .event(.opening)],
            stop: nil, terminal: false
        ),
        Scenario(name: "opening, Beleg, nochmal opening", prelude: [.event(.opening), .life, .event(.opening)], stop: .runEnded, terminal: false),
        Scenario(name: "synthetisiertes opening, ohne Beleg", prelude: [.synthesizedOpening], stop: nil, terminal: false),
        Scenario(name: "Beleg, dann synthetisiertes opening", prelude: [.life, .synthesizedOpening], stop: nil, terminal: false),
        Scenario(name: "synthetisiertes opening + Beleg", prelude: [.synthesizedOpening, .life], stop: .runEnded, terminal: false),
        Scenario(name: "Medienwechsel, opening + Beleg", prelude: [.ownMediaChange, .event(.opening), .life], stop: .runEnded, terminal: false),
        Scenario(name: "eigener Stopp im Wechselfenster", prelude: [.ownStop], stop: .raw(.stopped), terminal: false),
        Scenario(name: "eigener Stopp, dann opening", prelude: [.ownStop, .event(.opening)], stop: .raw(.stopped), terminal: false),
        Scenario(name: "eigener Stopp, belegter Lauf", prelude: [.event(.opening), .life, .ownStop], stop: .raw(.stopped), terminal: false),
        Scenario(name: "Fehler im Wechselfenster", prelude: [.event(.error)], stop: nil, terminal: true),
        Scenario(name: "Fehler nach belegtem Lauf", prelude: [.event(.opening), .life, .event(.error)], stop: nil, terminal: true),
        Scenario(name: "Lauf-Ende ausgegeben", prelude: [.event(.opening), .life, .event(.stopping)], stop: nil, terminal: true),
        Scenario(name: "eigener Stopp ausgegeben", prelude: [.ownStop, .event(.stopped)], stop: nil, terminal: true)
    ]

    private static func named(_ name: String) -> Scenario {
        guard let scenario = scenarios.first(where: { $0.name == name }) else { preconditionFailure(name) }
        return scenario
    }

    private static let events: [Translator.Event] = [
        .nothingSpecial, .opening, .playing, .paused, .stopping, .stopped, .error,
        .buffering(0), .buffering(0.5), .buffering(1), .buffering(.nan),
        .trackAdded, .trackRemoved, .trackUpdated, .trackSelected
    ]

    private func stamp(_ translator: Translator) -> Translator.Stamp {
        Translator.Stamp(epoch: translator.activeEpoch, role: .active)
    }

    private func run(_ steps: [Step], on translator: inout Translator) {
        for step in steps {
            switch step {
            case .opened: translator.apply(.opened)
            case .ownMediaChange: translator.apply(.ownMediaChange)
            case .ownStop: translator.apply(.ownStop)
            case .life: translator.apply(.lifeSignObserved(stamp(translator)))
            case .synthesizedOpening: translator.apply(.openingSynthesized(stamp(translator)))
            case .event(let event): _ = translator.receive(event, stamp: stamp(translator))
            }
        }
    }

    private func prepared(_ scenario: Scenario) -> Translator {
        var translator = Translator()
        translator.apply(.opened)
        run(scenario.prelude, on: &translator)
        return translator
    }

    /// Die Spezifikation als Tabelle, unabhängig von der Implementierung formuliert.
    private func expected(_ event: Translator.Event, in scenario: Scenario) -> Out? {
        if scenario.terminal { return nil }
        switch event {
        case .nothingSpecial: return .raw(.other)
        case .opening: return .raw(.opening)
        case .playing: return .raw(.playing)
        case .paused: return .raw(.paused)
        case .stopping, .stopped: return scenario.stop
        case .error: return .raw(.error)
        case .buffering(let progress): return progress.isNaN ? nil : .bufferProgress(progress)
        case .trackAdded, .trackRemoved, .trackUpdated, .trackSelected: return .raw(.tracksChanged)
        }
    }

    @Test("Volles Produkt: Laufzustand × Ereignis mit gültigem Stempel")
    func fullProductActive() {
        var cells = 0
        for scenario in Self.scenarios {
            for event in Self.events {
                var translator = prepared(scenario)
                #expect(
                    translator.receive(event, stamp: stamp(translator)) == expected(event, in: scenario),
                    "\(scenario.name) / \(event)"
                )
                cells += 1
            }
        }
        #expect(cells == Self.scenarios.count * Self.events.count)
    }

    @Test("Alte Epoche, künftige Epoche und Rolle standby: nie eine Ausgabe, nie eine Zustandsänderung")
    func foreignStampsNeverSteer() {
        for scenario in Self.scenarios {
            for event in Self.events {
                let base = prepared(scenario)
                let epoch = base.activeEpoch
                let stamps = [
                    Translator.Stamp(epoch: epoch - 1, role: .active),
                    Translator.Stamp(epoch: epoch + 1, role: .active),
                    Translator.Stamp(epoch: epoch, role: .standby),
                    Translator.Stamp(epoch: epoch - 1, role: .standby)
                ]
                for stamp in stamps {
                    var translator = base
                    #expect(translator.receive(event, stamp: stamp) == nil, "\(scenario.name) / \(event) / \(stamp)")
                    #expect(translator == base, "Zustand verändert: \(scenario.name) / \(event) / \(stamp)")
                }
            }
        }
    }

    @Test("Belegbefehle tragen Epoche und Rolle: Ein alter oder fremder Beleg gibt den neuen Lauf nie frei")
    func foreignEvidenceCommandsAreRejected() {
        var translator = Translator()
        translator.apply(.opened)
        let oldStamp = stamp(translator)
        translator.apply(.ownMediaChange) // neue Epoche
        let foreign = [
            oldStamp,
            Translator.Stamp(epoch: translator.activeEpoch, role: .standby),
            Translator.Stamp(epoch: translator.activeEpoch + 1, role: .active)
        ]
        let before = translator
        for stamp in foreign {
            translator.apply(.lifeSignObserved(stamp))
            translator.apply(.openingSynthesized(stamp))
            #expect(translator == before, "\(stamp)")
        }
        // Das echte `opening` ohne gültigen Beleg lässt den Stopp weiter nicht durch.
        _ = translator.receive(.opening, stamp: stamp(translator))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil)
        // Mit gültigem Beleg dann doch.
        translator.apply(.lifeSignObserved(stamp(translator)))
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == .runEnded)
    }

    @Test("Ein unaufgeforderter Stopp ist .runEnded, nie .raw(.ended); das zweite Stopp-Ereignis ergibt nichts")
    func runEndedOnlyOnce() {
        var translator = prepared(Self.named("opening + Beleg"))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == .runEnded)
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil)
        for scenario in Self.scenarios {
            for event in [Translator.Event.stopping, .stopped] {
                var fresh = prepared(scenario)
                #expect(fresh.receive(event, stamp: stamp(fresh)) != .raw(.ended), "\(scenario.name)")
            }
        }
    }

    @Test("Terminal: Nach Lauf-Ende, Fehler und eigenem Stopp hebt kein opening die Sperre auf (nur ein Startbefehl)")
    func openingNeverLiftsTerminalLock() {
        let terminals = Self.scenarios.filter(\.terminal)
        for scenario in terminals {
            var translator = prepared(scenario)
            let epoch = translator.activeEpoch
            // Stopping → Opening → Playing → Stopping.
            #expect(translator.receive(.opening, stamp: stamp(translator)) == nil, "\(scenario.name)")
            #expect(translator.receive(.playing, stamp: stamp(translator)) == nil, "\(scenario.name)")
            translator.apply(.lifeSignObserved(stamp(translator)))
            #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil, "\(scenario.name)")
            #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil, "\(scenario.name)")
            #expect(translator.receive(.error, stamp: stamp(translator)) == nil, "\(scenario.name)")
            #expect(translator.activeEpoch == epoch)
            // Nur ein Startbefehl beginnt einen neuen Lauf.
            translator.apply(.opened)
            #expect(translator.receive(.opening, stamp: stamp(translator)) == .raw(.opening), "\(scenario.name)")
        }
    }

    @Test("Nach Error löst kein späteres Ende den Fehler ab — auch nicht nach belegtem laufendem Player")
    func errorIsNotReplacedByLaterEnd() {
        var translator = Translator()
        translator.apply(.opened)
        _ = translator.receive(.opening, stamp: stamp(translator))
        translator.apply(.lifeSignObserved(stamp(translator))) // der Player lief nachweislich
        #expect(translator.receive(.error, stamp: stamp(translator)) == .raw(.error))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil)
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil)
        #expect(translator.receive(.opening, stamp: stamp(translator)) == nil)
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil)
    }

    @Test("eigener Stopp → Opening behält die Eigentümerschaft: Der Stopp danach ist .stopped, kein Lauf-Ende")
    func ownStopSurvivesOpening() {
        var translator = prepared(Self.named("synthetisiertes opening + Beleg"))
        translator.apply(.ownStop)
        #expect(translator.receive(.opening, stamp: stamp(translator)) == .raw(.opening))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == .raw(.stopped))
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil)
    }

    @Test("Puffern ist nur Fortschritt: nie ein Zustand; Werte werden auf 0…1 begrenzt")
    func bufferingIsProgressOnly() {
        var translator = prepared(Self.named("opening + Beleg"))
        #expect(translator.receive(.buffering(0.3), stamp: stamp(translator)) == .bufferProgress(0.3))
        #expect(translator.receive(.buffering(1), stamp: stamp(translator)) == .bufferProgress(1))
        #expect(translator.receive(.buffering(7), stamp: stamp(translator)) == .bufferProgress(1))
        #expect(translator.receive(.buffering(-2), stamp: stamp(translator)) == .bufferProgress(0))
        // Nach der Kante kommt kein neues Playing (M2) — und der Übersetzer erfindet keines.
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == .runEnded)
    }

    /// Prüft die Ausgabe der Folge (genau ein Fehler). Den Wächter selbst — die Terminalsperre —
    /// belegen `errorIsNotReplacedByLaterEnd` und `openingNeverLiftsTerminalLock`: `stopEvent` weist
    /// den Zustand `terminal` auch ohne `receive`-Wächter ab, dieser Test bliebe dabei grün.
    @Test("Fehler nach belegtem laufendem Player: Error, Stopping, Stopped ergibt genau einen Fehler")
    func errorThenStopSwallowed() {
        var translator = Translator()
        translator.apply(.opened)
        #expect(translator.receive(.opening, stamp: stamp(translator)) == .raw(.opening))
        // Der Player lief nachweislich (Beleg nach dem Öffnen): Ein Fehler darf nicht zum Lauf-Ende werden.
        translator.apply(.lifeSignObserved(stamp(translator)))
        #expect(translator.receive(.error, stamp: stamp(translator)) == .raw(.error))
        #expect(translator.receive(.stopping, stamp: stamp(translator)) == nil)
        #expect(translator.receive(.stopped, stamp: stamp(translator)) == nil)
    }

    @Test("Jeder Startbefehl erhöht die Epoche um genau eins; ownStop und Belege nicht")
    func epochCounts() {
        var translator = Translator()
        #expect(translator.activeEpoch == 0)
        translator.apply(.opened)
        translator.apply(.ownMediaChange)
        translator.apply(.ownStop)
        translator.apply(.lifeSignObserved(stamp(translator)))
        translator.apply(.openingSynthesized(stamp(translator)))
        #expect(translator.activeEpoch == 2)
    }

    @Test("accepts: nur aktive Rolle und aktuelle Epoche; unabhängig von der Terminalsperre")
    func acceptsMatchesEpochAndRole() {
        var translator = Translator()
        translator.apply(.opened)
        let epoch = translator.activeEpoch
        #expect(translator.accepts(.init(epoch: epoch, role: .active)))
        #expect(!translator.accepts(.init(epoch: epoch, role: .standby)))
        #expect(!translator.accepts(.init(epoch: epoch - 1, role: .active)))
        #expect(!translator.accepts(.init(epoch: epoch + 1, role: .active)))
        // Terminal: `receive` liefert nichts, die Herkunft bleibt trotzdem die des aktiven Laufs.
        _ = translator.receive(.error, stamp: .init(epoch: epoch, role: .active))
        #expect(translator.accepts(.init(epoch: epoch, role: .active)))
        translator.apply(.opened)
        #expect(!translator.accepts(.init(epoch: epoch, role: .active)))
    }
}
