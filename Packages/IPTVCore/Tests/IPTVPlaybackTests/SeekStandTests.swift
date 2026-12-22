import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3b, Tabelle U: Sprungfolgen einschließlich der gemessenen Meldefolge (V3.6, M2) und der
/// drei getrennt spezifizierten Belege (Landebeleg, Ortswiedergewinnung; G5, G11).
@Suite("Sprungstand: none, pending, landed, unconfirmed")
struct SeekStandTests {
    private func landed(_ stand: SeekStand) -> Bool { stand.stand == .landed }

    @Test("Vier Zustände, Ausgang none; nur ein Sprung führt nach pending")
    func fourStates() {
        #expect(SeekStand.Stand.allCases == [.none, .pending, .landed, .unconfirmed])
        var seek = SeekStand()
        #expect(seek.stand == .none && seek.hasConfirmedLocation)
        // Ohne Sprung löst nichts etwas auf.
        #expect(seek.resolve(.init(rule: .landed)) == .none)
        #expect(seek.recover(hasVideo: true, displayedPicturesGain: 5, audioGain: 5, clockProven: true) == .none)
        seek.issue()
        #expect(seek.stand == .pending && !seek.hasConfirmedLocation)
    }

    @Test("Video: Regel landed → landed; timedOut → unconfirmed (kein bestätigter Stand); pending bleibt")
    func videoFollowsLandingRule() {
        var pending = SeekStand()
        pending.issue()
        #expect(pending.resolve(.init(rule: .pending)) == .pending)
        var landing = pending
        #expect(landing.resolve(.init(rule: .landed)) == .landed && landing.hasConfirmedLocation)
        var timedOut = pending
        #expect(timedOut.resolve(.init(rule: .timedOut)) == .unconfirmed && !timedOut.hasConfirmedLocation)
        // Ein aufgelöster Sprung bleibt, bis ein neuer ausgelöst wird.
        #expect(landing.resolve(.init(rule: .timedOut)) == .landed)
    }

    @Test("Gemessene Meldefolge: ~2,5 s lang meldet VLC den Zielwert — die Regel lässt nur echte Landung zu")
    func measuredReportSequence() {
        // Ziel 3600 s, Stand davor 2 s. 0–2,5 s: Zielwert gemeldet, ein Bild mehr — keine Landung.
        for elapsed in [0.5, 1.5, 2.5] {
            let verdict = SeekLandingRule.evaluate(
                target: 3_600, clockAtIssue: 2, displayedPicturesGain: 1, clock: 3_600, elapsed: elapsed
            )
            var seek = SeekStand()
            seek.issue()
            #expect(seek.resolve(.init(rule: verdict)) == .pending, "elapsed \(elapsed)")
        }
        // Danach übernimmt die Uhr (3 603 s) mit Bild: gelandet.
        let verdict = SeekLandingRule.evaluate(
            target: 3_600, clockAtIssue: 2, displayedPicturesGain: 2, clock: 3_603, elapsed: 3.5
        )
        var seek = SeekStand()
        seek.issue()
        #expect(seek.resolve(.init(rule: verdict)) == .landed)
        // Meldet VLC über die Frist weiter den Zielwert: unbestätigt.
        let stuck = SeekLandingRule.evaluate(
            target: 3_600, clockAtIssue: 2, displayedPicturesGain: 1, clock: 3_600, elapsed: 5
        )
        var open = SeekStand()
        open.issue()
        #expect(open.resolve(.init(rule: stuck)) == .unconfirmed)
    }

    @Test("Der Stand folgt allein dem Urteil der passenden Regel (Sekunden, Anteil, Ton)")
    func standFollowsTheRule() {
        for (rule, expected) in [(SeekLandingRule.Verdict.landed, SeekStand.Stand.landed), (.timedOut, .unconfirmed), (.pending, .pending)] {
            var seek = SeekStand()
            seek.issue()
            #expect(seek.resolve(.init(rule: rule)) == expected)
        }
    }

    @Test("Rückläufe sind an den Sprung gebunden und wirken nur beim Übergang")
    func transitionsAreBoundToTheSeek() {
        var seek = SeekStand()
        let first = seek.issue()
        let second = seek.issue()
        // Die Frist von Sprung A trifft nach Sprung B ein: nichts.
        #expect(seek.transition(.init(rule: .timedOut), seekID: first) == nil)
        #expect(seek.stand == .pending)
        #expect(seek.transition(.init(rule: .landed), seekID: second) == .landed)
        // Ein zweiter Aufruf nach der Landung: kein erneuter Übergang.
        #expect(seek.transition(.init(rule: .landed), seekID: second) == nil)
        #expect(seek.transition(.init(rule: .timedOut), seekID: second) == nil)
        // Wiedergewinnung: nur der eigene, unbestätigte Sprung, nur einmal.
        let third = seek.issue()
        _ = seek.transition(.init(rule: .timedOut), seekID: third)
        #expect(seek.recoverTransition(seekID: second, .init(hasVideo: true, displayedPicturesGain: 3, audioGain: 0, clockProven: true)) == nil)
        #expect(seek.recoverTransition(seekID: third, .init(hasVideo: true, displayedPicturesGain: 3, audioGain: 0, clockProven: true)) == .landed)
        #expect(seek.recoverTransition(seekID: third, .init(hasVideo: true, displayedPicturesGain: 3, audioGain: 0, clockProven: true)) == nil)
        // Ein neuer Lauf macht jeden alten Sprung fremd.
        let fourth = seek.issue()
        seek.reset()
        #expect(seek.transition(.init(rule: .landed), seekID: fourth) == nil)
    }

    @Test("Wiedergewinnung des Orts: nur aus unconfirmed, mit Ausgabe seit dem Sprung und belegter Uhr")
    func recoveryTable() {
        func unconfirmed() -> SeekStand {
            var seek = SeekStand()
            seek.issue()
            seek.resolve(.init(rule: .timedOut))
            return seek
        }
        for (video, pictures, audio, clock, expected) in [
            (true, 1, 0, true, true), (true, 0, 9, true, false), (true, 1, 0, false, false),
            (false, 0, 1, true, true), (false, 9, 0, true, false), (false, 0, 1, false, false)
        ] {
            var seek = unconfirmed()
            seek.recover(hasVideo: video, displayedPicturesGain: pictures, audioGain: audio, clockProven: clock)
            #expect(landed(seek) == expected, "video=\(video) pic=\(pictures) audio=\(audio) clock=\(clock)")
            #expect(seek.hasConfirmedLocation == expected)
        }
        // Aus pending oder landed wird nichts wiedergewonnen.
        var pending = SeekStand()
        pending.issue()
        #expect(pending.recover(hasVideo: true, displayedPicturesGain: 1, audioGain: 1, clockProven: true) == .pending)
    }

    @Test("Ein neuer Sprung verwirft jeden Stand, auch unconfirmed und landed")
    func newSeekDiscards() {
        var seek = SeekStand()
        seek.issue()
        seek.resolve(.init(rule: .timedOut))
        seek.issue()
        #expect(seek.stand == .pending)
        seek.resolve(.init(rule: .landed))
        seek.issue()
        #expect(seek.stand == .pending)
        seek.reset()
        #expect(seek.stand == .none)
    }

    @Test("Gemeinsame Sequenz mit der Uhr: unbestätigt → Umsetzen ohne Erwartung → zwei Proben → Ort belegt")
    func sequenceWithClock() {
        var seek = SeekStand()
        var clock = CrediblePlaybackClock()
        seek.issue()
        _ = clock.observe(timeMs: 3_600_000, lengthMs: 7_200_000, seekPending: true, uptime: 1)
        seek.resolve(.init(rule: .timedOut))
        clock.rebaseWithoutExpectation()
        // VLC steht tatsächlich bei 12 s (der Sprung kam nie an); das Ziel 3600 s gilt nicht.
        _ = clock.observe(timeMs: 12_000, lengthMs: 7_200_000, seekPending: false, uptime: 7)
        #expect(clock.provenTime == nil)
        _ = clock.observe(timeMs: 13_000, lengthMs: 7_200_000, seekPending: false, uptime: 8)
        #expect(clock.provenTime == 13)
        seek.recover(hasVideo: true, displayedPicturesGain: 4, audioGain: 0, clockProven: clock.provenTime != nil)
        #expect(seek.stand == .landed)
    }
}
