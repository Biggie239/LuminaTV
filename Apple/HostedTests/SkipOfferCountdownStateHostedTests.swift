import Foundation
import Testing
import IPTVPlayback
@testable import IPTVPlayer_iOS

private let counting = CountdownFixture.counting

private func live(_ ticket: Int = 1, countdown: Bool = true, playing: Bool = true, stored: Bool = false) -> SkipOfferLive<Int> {
    CountdownFixture.live(ticket, countdown: countdown, playing: playing, stored: stored)
}

private func stage(_ ticket: Int = 1, countdown: Bool = true, covered: Bool = false, playing: Bool = true) -> SkipOfferStage<Int> {
    CountdownFixture.stage(ticket, countdown: countdown, covered: covered, playing: playing)
}

// MARK: - D Ticketwechsel, E Lebensende, F Fokus, H Zwischenstände (Automat und Treiber)

@MainActor
@Suite("Überspringen-Knopf — Zählung: Ticketwechsel, Lebensende, Zwischenstände (B-907)")
struct SkipOfferCountdownStateHostedTests {

    // D Ticketwechsel bei bestehender Ansicht

    @Test("D1 A (zählt) nach B (zählt): B startet bei 10 aus den aktuellen Eingaben, nie mit dem Rest von A")
    func d1NewTicketStartsFresh() {
        var machine = SkipOfferCountdownMachine<Int>()
        _ = machine.observe(stage(1), live: live(1), now: .zero)
        guard let runA = machine.begin(live(1), now: .zero).run else { Issue.record("kein Lauf für A"); return }
        _ = machine.wake(runA, live: live(1), now: .seconds(3))
        #expect(machine.remaining(for: 1) == 7)

        // B erscheint pausiert: startet bei 10, zählt nicht, kennt nichts von A.
        _ = machine.observe(stage(2, playing: false), live: live(2, playing: false), now: .seconds(3))
        guard let runB = machine.begin(live(2, playing: false), now: .seconds(3)).run else { Issue.record("kein Lauf für B"); return }
        #expect(machine.remaining(for: 2) == 10)
        #expect(machine.remaining(for: 1) == 10)
        #expect(machine.wake(runB, live: live(2, playing: false), now: .seconds(9)) == .wait(SkipOfferCountdownMachine<Int>.idlePoll))
    }

    @Test("D2 Der Lauf von A endet erst nach dem Start von B: B bleibt unverändert und reagiert weiter auf Pause")
    func d2LateEndOfTheOldRun() async {
        let world = CountdownWorld()
        let gate = SleepGate()
        world.render()
        let taskA = Task { @MainActor [startTicket = world.ticket] in
            await world.driver.run(for: startTicket, live: { world.live }, sleep: { try await gate.sleep($0) }, onFire: { world.fired.append($0) })
        }
        await gate.waitUntilStarted(1)
        taskA.cancel()
        // B beginnt, bevor der Schlaf von A zurückkehrt.
        world.ticket = 2
        world.render()
        let taskB = Task { @MainActor [startTicket = world.ticket] in
            await world.driver.run(for: startTicket, live: { world.live }, sleep: { try await gate.sleep($0) }, onFire: { world.fired.append($0) })
        }
        await gate.waitUntilStarted(2)
        gate.release(throwing: CancellationError())
        await taskA.value

        // Nach dem späten Ende von A muss B Pause und Fortsetzung noch bekommen: 1 s gezählt, dann 2 s Pause.
        world.time = .seconds(1)
        world.message(playing: false)
        gate.release()
        await gate.waitUntilStarted(3)
        world.time = .seconds(3)
        world.message(playing: true)
        gate.release()
        await gate.waitUntilStarted(4)
        // Hätte B die Pause nicht bemerkt, stünde der Rest nach 3 s Uhrzeit bei 7.
        #expect(world.driver.remaining(for: 2) == 9)
        #expect(world.fired.isEmpty)
        taskB.cancel()
        gate.release(throwing: CancellationError())
        await taskB.value
    }

    @Test("D3 Abbrechen (A mit Zählung nach B ohne): kein Aufruf, eine Ansage für B")
    func d3CancelSwitchesToTheSingleButton() async {
        let world = CountdownWorld(duration: 5)
        world.render()
        world.at(.milliseconds(2_500)) {
            $0.ticket = 2
            $0.presentation = .nextEpisode(countdown: false)
            $0.render()
        }
        await world.run()
        #expect(world.fired.isEmpty)
        #expect(world.announcements == [
            .init(presentation: counting, remaining: 5),
            .init(presentation: .nextEpisode(countdown: false), remaining: 10)
        ])
    }

    @Test("D4 Ticketwechsel unter offener Fläche: still bis frei, dann eine Ansage mit dem Rest von B")
    func d4NewTicketUnderASurface() {
        var machine = SkipOfferCountdownMachine<Int>()
        #expect(machine.observe(stage(1), live: live(1), now: .zero).count == 1)
        #expect(machine.observe(stage(2, covered: true), live: live(2, stored: true), now: .seconds(1)).isEmpty)
        #expect(machine.observe(stage(2, covered: true), live: live(2, stored: true), now: .seconds(2)).isEmpty)
        let effects = machine.observe(stage(2), live: live(2), now: .seconds(3))
        #expect(effects == [.announce(counting, remaining: 10)])
        #expect(machine.observe(stage(2), live: live(2), now: .seconds(4)).isEmpty)
    }

    @Test("D5 Verspätete Meldung für A, nachdem B begonnen hat: verworfen, B unverändert")
    func d5StaleReportIsDropped() {
        var machine = SkipOfferCountdownMachine<Int>()
        _ = machine.observe(stage(2), live: live(2), now: .zero)
        guard let runB = machine.begin(live(2), now: .zero).run else { Issue.record("kein Lauf für B"); return }
        // Die Meldung für A (verdeckt) käme sonst als Abdeckung von B an und hielte B an.
        #expect(machine.observe(stage(1, covered: true), live: live(2), now: .seconds(1)).isEmpty)
        #expect(machine.wake(runB, live: live(2), now: .seconds(1)) == .wait(.seconds(1)))
    }

    // E Lebensende und veraltete Arbeit

    @Test("E1 Ansicht entfernt, Task schläft: kein Aufruf, keine sichtbare Änderung")
    func e1RemovedWhileSleeping() async {
        let world = CountdownWorld()
        let gate = SleepGate()
        world.render()
        let task = Task { @MainActor [startTicket = world.ticket] in
            await world.driver.run(for: startTicket, live: { world.live }, sleep: { try await gate.sleep($0) }, onFire: { world.fired.append($0) })
        }
        await gate.waitUntilStarted(1)
        task.cancel()
        gate.release(throwing: CancellationError())
        await task.value
        #expect(world.fired.isEmpty)
        #expect(world.announcements.count == 1)
        #expect(world.driver.remaining(for: 42) == 10)
    }

    @Test("E2 Ansicht entfernt, Aufwachen war schon eingereiht: kein Aufruf")
    func e2WakeAlreadyQueued() async {
        let world = CountdownWorld(duration: 2)
        let gate = SleepGate()
        world.render()
        let task = Task { @MainActor [startTicket = world.ticket] in
            await world.driver.run(for: startTicket, live: { world.live }, sleep: { try await gate.sleep($0) }, onFire: { world.fired.append($0) })
        }
        await gate.waitUntilStarted(1)
        task.cancel()
        // Die Zeit ist fällig, der Schlaf kehrt normal zurück: Der Abbruch muss vor dem Takt greifen.
        world.time = .seconds(5)
        gate.release()
        await task.value
        #expect(world.fired.isEmpty)
    }

    @Test("E3 Abgebrochener Erststart (Abbruch vor begin): kein Lauf, Zustand unberührt")
    func e3CancelledBeforeBegin() async {
        let world = CountdownWorld()
        let gate = SleepGate()
        world.render()
        let task = Task { @MainActor [startTicket = world.ticket] in
            await world.driver.run(for: startTicket, live: { world.live }, sleep: { try await gate.sleep($0) }, onFire: { world.fired.append($0) })
        }
        task.cancel()
        await task.value
        #expect(gate.started == 0)
        #expect(world.fired.isEmpty)
        // Ein frischer Lauf zählt ganz normal.
        await world.run()
        #expect(world.fired == [42])
        #expect(world.firedAt == [.seconds(10)])
    }

    @Test("E4 Ersatzlauf mit demselben Ticket: Rest und „ausgelöst“ bleiben, alter Lauf stoppt, keine zweite Ansage")
    func e4ReplacementRun() {
        var machine = SkipOfferCountdownMachine<Int>(duration: 5)
        _ = machine.observe(stage(), live: live(), now: .zero)
        guard let first = machine.begin(live(), now: .zero).run else { Issue.record("kein Lauf"); return }
        _ = machine.wake(first, live: live(), now: .seconds(2))
        #expect(machine.remaining(for: 1) == 3)

        let second = machine.begin(live(), now: .seconds(2))
        #expect(second.effects.isEmpty)
        guard let replacement = second.run else { Issue.record("kein Ersatzlauf"); return }
        #expect(machine.remaining(for: 1) == 3)
        #expect(machine.wake(first, live: live(), now: .seconds(2)) == .stop)
        machine.end(first, now: .seconds(2))
        // Der Ersatzlauf lebt weiter und zählt ab seinem Start.
        #expect(machine.wake(replacement, live: live(), now: .seconds(2)) == .wait(.seconds(1)))

        // Zeit ohne Lauf zählt nicht: Nach dem Ende vergeht eine Stunde, der nächste Lauf braucht trotzdem 3 s.
        machine.end(replacement, now: .seconds(2))
        guard let later = machine.begin(live(), now: .seconds(3_600)).run else { Issue.record("kein dritter Lauf"); return }
        #expect(machine.wake(later, live: live(), now: .seconds(3_600)) == .wait(.seconds(1)))
        _ = machine.wake(later, live: live(), now: .seconds(3_601))
        _ = machine.wake(later, live: live(), now: .seconds(3_602))
        #expect(machine.wake(later, live: live(), now: .seconds(3_603)) == .fire(1))
        machine.end(later, now: .seconds(3_603))
        // Ausgelöst bleibt ausgelöst: kein weiterer Lauf.
        #expect(machine.begin(live(), now: .seconds(4_000)).run == nil)
    }

    @Test("E5 Verspätetes end eines alten Laufs nach Ticketwechsel: wirkungslos; Laufnummern werden nie wiederverwendet")
    func e5LateEndAfterTicketChange() {
        var machine = SkipOfferCountdownMachine<Int>()
        _ = machine.observe(stage(1), live: live(1), now: .zero)
        guard let runA = machine.begin(live(1), now: .zero).run else { Issue.record("kein Lauf für A"); return }
        _ = machine.observe(stage(2), live: live(2), now: .seconds(1))
        guard let runB = machine.begin(live(2), now: .seconds(1)).run else { Issue.record("kein Lauf für B"); return }
        #expect(runB.number > runA.number)
        machine.end(runA, now: .seconds(1))
        #expect(machine.wake(runB, live: live(2), now: .seconds(1)) == .wait(.seconds(1)))
        machine.end(runB, now: .seconds(1))
        guard let again = machine.begin(live(2), now: .seconds(2)).run else { Issue.record("kein neuer Lauf"); return }
        #expect(again.number > runB.number)
    }

    // F Fokus (tvOS), die Entscheidung aus beiden neuen Werten

    @Test("F3 Bedienung und Abdeckung wechseln im selben Durchlauf: eine Entscheidung aus beiden neuen Werten")
    func f3OneDecisionFromBothNewValues() {
        // Vorher: Bedienung sichtbar und verdeckt. Nachher beides zugleich: Bedienung weg, Abdeckung weg.
        let new = SkipOfferControlsFocus(controlsVisible: false, isCovered: false)
        #expect(new.takesFocus(focusInCapsule: false))
        // Bedienung weg, aber noch verdeckt: kein Griff, auch wenn die Bedienung eben noch sichtbar war.
        #expect(!SkipOfferControlsFocus(controlsVisible: false, isCovered: true).takesFocus(focusInCapsule: false))
        // F2 und F5: verdeckt, Bedienung sichtbar oder Fokus schon in der Kapsel: kein Griff.
        #expect(!SkipOfferControlsFocus(controlsVisible: true, isCovered: false).takesFocus(focusInCapsule: false))
        #expect(!new.takesFocus(focusInCapsule: true))
    }

    // H Zwischenstände der Abdeckung

    @Test("H1a Preference meldet verdeckt, gespeicherter Wert noch frei: der Start zählt nicht")
    func h1aReportedCoveredStartDoesNotCount() {
        var machine = SkipOfferCountdownMachine<Int>(duration: 2)
        _ = machine.observe(stage(covered: true), live: live(stored: false), now: .zero)
        guard let run = machine.begin(live(stored: false), now: .zero).run else { Issue.record("kein Lauf"); return }
        #expect(machine.wake(run, live: live(stored: false), now: .seconds(5)) == .wait(SkipOfferCountdownMachine<Int>.idlePoll))
    }

    @Test("H1b Preference meldet verdeckt, gespeicherter Wert noch frei: keine Ansage")
    func h1bReportedCoveredNoAnnouncement() {
        var machine = SkipOfferCountdownMachine<Int>()
        #expect(machine.observe(stage(covered: true), live: live(stored: false), now: .zero).isEmpty)
    }

    @Test("H1c Preference meldet verdeckt, gespeicherter Wert noch frei: der überfällige letzte Takt löst nicht aus")
    func h1cReportedCoveredLateTickDoesNotFire() {
        var machine = SkipOfferCountdownMachine<Int>(duration: 2)
        _ = machine.observe(stage(), live: live(), now: .zero)
        guard let run = machine.begin(live(), now: .zero).run else { Issue.record("kein Lauf"); return }
        _ = machine.wake(run, live: live(), now: .seconds(1))
        _ = machine.observe(stage(covered: true), live: live(stored: false), now: .milliseconds(2_100))
        #expect(machine.wake(run, live: live(stored: false), now: .milliseconds(2_100)) == .wait(SkipOfferCountdownMachine<Int>.idlePoll))
    }

    @Test("H2a Preference meldet frei, gespeicherter Wert noch verdeckt: der Start zählt nicht")
    func h2aStoredCoveredStartDoesNotCount() {
        var machine = SkipOfferCountdownMachine<Int>(duration: 2)
        _ = machine.observe(stage(covered: false), live: live(stored: true), now: .zero)
        guard let run = machine.begin(live(stored: true), now: .zero).run else { Issue.record("kein Lauf"); return }
        #expect(machine.wake(run, live: live(stored: true), now: .seconds(5)) == .wait(SkipOfferCountdownMachine<Int>.idlePoll))
    }

    @Test("H2b Preference meldet frei, gespeicherter Wert noch verdeckt: keine Ansage")
    func h2bStoredCoveredNoAnnouncement() {
        var machine = SkipOfferCountdownMachine<Int>()
        #expect(machine.observe(stage(covered: false), live: live(stored: true), now: .zero).isEmpty)
        // Erst wenn beide frei melden, kommt die Ansage.
        #expect(machine.observe(stage(covered: false), live: live(stored: false), now: .seconds(1)).count == 1)
    }

    @Test("H2c Preference meldet frei, gespeicherter Wert noch verdeckt: der überfällige letzte Takt löst nicht aus")
    func h2cStoredCoveredLateTickDoesNotFire() {
        var machine = SkipOfferCountdownMachine<Int>(duration: 2)
        _ = machine.observe(stage(), live: live(), now: .zero)
        guard let run = machine.begin(live(), now: .zero).run else { Issue.record("kein Lauf"); return }
        _ = machine.wake(run, live: live(), now: .seconds(1))
        #expect(machine.wake(run, live: live(stored: true), now: .milliseconds(2_100)) == .wait(SkipOfferCountdownMachine<Int>.idlePoll))
    }

    @Test("H3 Regel-Tabelle: frei nur, wenn alle Lesarten frei melden, einschließlich „noch keine Meldung“")
    func h3CoverageTable() {
        for rendered in [nil, false, true] as [Bool?] {
            for stored in [false, true] {
                let covered = SkipOfferCoverage.effective(rendered: rendered, stored: stored)
                #expect(covered == !(rendered == false && !stored), "\(String(describing: rendered)) / \(stored)")
            }
        }
        for reported in [false, true] {
            for stored in [false, true] {
                #expect(SkipOfferCoverage.resolve(reported: reported, stored: stored) == (reported || stored))
            }
        }
    }

    @Test("H4 Die Kapsel ist nie frei, wo die Wurzel (gespeicherter Wert) verdeckt")
    func h4RootIsNeverFreeWhereTheCapsuleIsCovered() {
        for reported in [false, true] {
            let covered = SkipOfferCoverage.resolve(reported: reported, stored: true)
            #expect(covered)
            #expect(!SkipOfferStage(ticket: 1, presentation: counting, isCovered: covered, isPlaying: true).isFree)
        }
        #expect(SkipOfferStage(ticket: 1, presentation: counting, isCovered: false, isPlaying: true).isFree)
    }
}

/// E7: ein verspäteter Erststart des alten Tickets.
extension SkipOfferCountdownStateHostedTests {
    @Test("E7 Verspäteter Erststart für A, die Sitzung zeigt schon B: kein Lauf, B unverändert und zählt selbst")
    func e7LateFirstStartOfTheOldTicket() async {
        let world = CountdownWorld(duration: 2)
        let gate = SleepGate()
        world.render()
        // Der Task für A ist angelegt, startet aber erst, nachdem die Sitzung B veröffentlicht hat.
        let startTicket = world.ticket
        world.ticket = 2
        world.render()
        let taskA = Task { @MainActor in
            await world.driver.run(for: startTicket, live: { world.live }, sleep: { try await gate.sleep($0) }, onFire: { world.fired.append($0) })
        }
        await taskA.value
        #expect(gate.started == 0)
        #expect(world.fired.isEmpty)
        #expect(world.driver.remaining(for: 2) == 2)

        // B läuft mit seinem eigenen Start, reagiert auf Pause und löst genau einmal aus.
        world.at(.milliseconds(500)) { $0.message(playing: false) }
        world.at(.seconds(3)) { $0.message(playing: true) }
        await world.run()
        #expect(world.fired == [2])
        #expect(world.firedAt == [.milliseconds(4_500)])
    }
}
