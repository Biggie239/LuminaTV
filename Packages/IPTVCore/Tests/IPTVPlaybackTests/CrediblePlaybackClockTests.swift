import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (V1.5, A8): nur die gelesene VLC-Uhr zählt. Testfolgen aus den Messungen D0b/M2.
@Suite("Glaubwürdige VLC-Uhr")
struct CrediblePlaybackClockTests {
    /// Eine Probe je Sekunde (Uptime = Index), Zeiten in ms.
    private func run(
        _ clock: inout CrediblePlaybackClock, timesMs: [Int], lengthMs: Int = 0, startUptime: TimeInterval = 100
    ) -> [TimeInterval?] {
        timesMs.enumerated().map { index, time in
            clock.observe(timeMs: time, lengthMs: lengthMs, seekPending: false, uptime: startUptime + TimeInterval(index))
        }
    }

    @Test("TS mit Startversatz: −454 ms und negative Länge sind unbrauchbar, danach zählt die Uhr")
    func tsWithStartOffset() {
        var clock = CrediblePlaybackClock()
        #expect(clock.observe(timeMs: -454, lengthMs: -1, seekPending: false, uptime: 1) == nil)
        #expect(clock.observe(timeMs: 1_000, lengthMs: -1, seekPending: false, uptime: 2) == nil)
        #expect(!clock.everUsable)
        let samples = run(&clock, timesMs: [0, 900, 1_900, 2_900], startUptime: 3)
        #expect(samples == [0, 0.9, 1.9, 2.9])
        #expect(clock.everUsable)
    }

    @Test("HLS-Ausreißer am Anfang (6104165 ms, Länge unbekannt) und 6121909 ms zählen nicht")
    func hlsOutlier() {
        var clock = CrediblePlaybackClock()
        let samples = run(&clock, timesMs: [6_104_165, 6_121_909, 400, 1_400, 2_400])
        #expect(samples == [nil, nil, 0.4, 1.4, 2.4])
        // Auch mitten im Lauf: Ein Sprung weit über das Wiedergabetempo hinaus wird verworfen.
        #expect(clock.observe(timeMs: 6_121_909, lengthMs: 0, seekPending: false, uptime: 105) == nil)
        #expect(clock.lastCredibleTime == 2.4)
        #expect(clock.observe(timeMs: 3_400, lengthMs: 0, seekPending: false, uptime: 106) == 3.4)
    }

    @Test("Seek mit veralteter Position: Während der Sprung anhängig ist, gibt es keinen Wert")
    func pendingSeekYieldsNothing() {
        var clock = CrediblePlaybackClock()
        _ = run(&clock, timesMs: [0, 1_000, 2_000])
        // VLC meldet ~2 s lang den Zielwert (3600 s) bzw. den alten Wert.
        #expect(clock.observe(timeMs: 3_600_000, lengthMs: 7_200_000, seekPending: true, uptime: 103) == nil)
        #expect(clock.observe(timeMs: 2_000, lengthMs: 7_200_000, seekPending: true, uptime: 104) == nil)
        #expect(clock.lastCredibleTime == 2)
        // Landung: neue Erwartung; der alte Wert zählt nicht mehr, die Stelle am Ziel schon.
        clock.rebase(expectedStart: 3_600)
        #expect(clock.observe(timeMs: 2_100, lengthMs: 7_200_000, seekPending: false, uptime: 105) == nil)
        #expect(clock.observe(timeMs: 3_601_500, lengthMs: 7_200_000, seekPending: false, uptime: 106) == 3_601.5)
        #expect(clock.everUsable)
    }

    @Test("Replay mit alten Uhrwerten: Nach dem Neuansatz zählt der Wert vom Ende des alten Laufs nicht")
    func replayWithOldClockValues() {
        var clock = CrediblePlaybackClock()
        _ = run(&clock, timesMs: [0, 1_000, 2_000, 3_000])
        clock.rebase(expectedStart: 0)
        let samples = run(&clock, timesMs: [5_400_000, 5_401_000, 200, 1_200], startUptime: 200)
        #expect(samples == [nil, nil, 0.2, 1.2])
        // Die Brauchbarkeit überlebt den Neuansatz, nicht ein neues Medium.
        #expect(clock.everUsable)
        clock.reset()
        #expect(!clock.everUsable)
        #expect(clock.lastCredibleTime == nil)
    }

    @Test("Rücksprung nach Nachpuffern (3,5 s) verwirft die Probe; Rauschen bis 1 s bleibt")
    func backwardJumpAfterRebuffering() {
        var clock = CrediblePlaybackClock()
        _ = run(&clock, timesMs: Array(0...10).map { $0 * 1_000 })
        #expect(clock.lastCredibleTime == 10)
        #expect(clock.observe(timeMs: 6_500, lengthMs: 0, seekPending: false, uptime: 111) == nil)
        #expect(clock.lastCredibleTime == 10)
        // Rauschen bis 1 s zurück zählt (Grenze eingeschlossen).
        #expect(clock.observe(timeMs: 9_000, lengthMs: 0, seekPending: false, uptime: 112) == 9)
        #expect(clock.observe(timeMs: 7_999, lengthMs: 0, seekPending: false, uptime: 113) == nil)
    }

    @Test("Zeit über der bekannten Länge und negative Längen gelten als unbrauchbar")
    func beyondKnownLength() {
        var clock = CrediblePlaybackClock()
        #expect(clock.observe(timeMs: 100_000, lengthMs: 60_000, seekPending: false, uptime: 1) == nil)
        #expect(clock.observe(timeMs: 5_000, lengthMs: -1, seekPending: false, uptime: 3) == nil)
        #expect(clock.lastCredibleTime == nil)
        #expect(clock.observe(timeMs: 0, lengthMs: 60_000, seekPending: false, uptime: 4) == 0)
    }

    @Test("Negative Zeit und nicht endliche Uptime erzeugen nie einen Wert")
    func garbage() {
        var clock = CrediblePlaybackClock()
        #expect(clock.observe(timeMs: -1, lengthMs: 0, seekPending: false, uptime: 1) == nil)
        #expect(clock.observe(timeMs: 100, lengthMs: 0, seekPending: false, uptime: .nan) == nil)
        #expect(clock.lastCredibleTime == nil)
    }

    @Test("Tempo: Bei doppelter Geschwindigkeit darf die Zeit doppelt so schnell vorwärts laufen")
    func rateScalesForwardBound() {
        var clock = CrediblePlaybackClock()
        _ = clock.observe(timeMs: 0, lengthMs: 0, seekPending: false, uptime: 0, rateFactor: 2)
        #expect(clock.observe(timeMs: 9_000, lengthMs: 0, seekPending: false, uptime: 4, rateFactor: 1) == nil)
        #expect(clock.observe(timeMs: 9_000, lengthMs: 0, seekPending: false, uptime: 4, rateFactor: 2) == 9)
    }

    @Test("Gemessener Replay (kurz.ts): alter Endstand 6,792 s zählt nicht, der richtige Wert nahe 0 danach schon")
    func measuredReplayOfShortFile() {
        var clock = CrediblePlaybackClock()
        // Erster Lauf bis zum Ende: Sekundentakt bis 6,792 s.
        _ = run(&clock, timesMs: [0, 1_000, 2_000, 3_000, 4_000, 5_000, 6_000, 6_792])
        #expect(clock.lastCredibleTime == 6.792)
        clock.rebase(expectedStart: 0)
        // VLC zeigt beim Neustart noch den alten Endstand (D0b), dann den neuen Wert.
        #expect(clock.observe(timeMs: 6_792, lengthMs: 0, seekPending: false, uptime: 200) == nil)
        #expect(clock.observe(timeMs: 6_792, lengthMs: 0, seekPending: false, uptime: 200.5) == nil)
        #expect(clock.lastCredibleTime == nil)
        #expect(clock.observe(timeMs: 120, lengthMs: 0, seekPending: false, uptime: 201) == 0.12)
        #expect(clock.observe(timeMs: 1_120, lengthMs: 0, seekPending: false, uptime: 202) == 1.12)
    }

    @Test("Replay: Zeigt der Aufrufer den Roh-Endstand beim Neuansatz, gilt er auch ohne vorherige Probe")
    func replayWithExplicitStaleValue() {
        var clock = CrediblePlaybackClock()
        clock.rebase(expectedStart: 0, vlcTimeAtRebase: 6.792)
        #expect(clock.observe(timeMs: 6_792, lengthMs: 0, seekPending: false, uptime: 1) == nil)
        #expect(clock.observe(timeMs: 40, lengthMs: 0, seekPending: false, uptime: 2) == 0.04)
    }

    @Test("Neuansatz genau an der alten Stelle: Der gleiche Wert ist dort richtig und zählt")
    func retryAtSamePositionAcceptsSameValue() {
        var clock = CrediblePlaybackClock()
        _ = run(&clock, timesMs: [0, 1_000, 2_000, 3_000, 4_000, 5_000, 6_792])
        clock.rebase(expectedStart: 6.792)
        #expect(clock.observe(timeMs: 6_792, lengthMs: 0, seekPending: false, uptime: 300) == 6.792)
    }

    @Test("Normale Meldelücken (~1 s, 1,5 s, 2 s) bleiben glaubwürdig")
    func normalReportingGaps() {
        var clock = CrediblePlaybackClock()
        #expect(clock.observe(timeMs: 0, lengthMs: 0, seekPending: false, uptime: 0) == 0)
        #expect(clock.observe(timeMs: 1_000, lengthMs: 0, seekPending: false, uptime: 1.05) == 1)
        #expect(clock.observe(timeMs: 2_500, lengthMs: 0, seekPending: false, uptime: 2.55) == 2.5)
        #expect(clock.observe(timeMs: 4_500, lengthMs: 0, seekPending: false, uptime: 5.1) == 4.5)
        // Nach einer Meldelücke holt die Uhr auf: 2,9 s Zeit in 1 s Wanduhr bleiben im Spielraum.
        #expect(clock.observe(timeMs: 7_400, lengthMs: 0, seekPending: false, uptime: 6.1) == 7.4)
    }

    @Test("Genauer Rand des Vorwärtsspielraums: Zeitdifferenz = Wanduhr × Tempo + 2 s zählt, 1 ms mehr nicht")
    func forwardSlackEdge() {
        var accepted = CrediblePlaybackClock()
        _ = accepted.observe(timeMs: 0, lengthMs: 0, seekPending: false, uptime: 0)
        #expect(accepted.observe(timeMs: 3_000, lengthMs: 0, seekPending: false, uptime: 1) == 3)
        var rejected = CrediblePlaybackClock()
        _ = rejected.observe(timeMs: 0, lengthMs: 0, seekPending: false, uptime: 0)
        #expect(rejected.observe(timeMs: 3_001, lengthMs: 0, seekPending: false, uptime: 1) == nil)
        #expect(CrediblePlaybackClock.forwardSlack == 2)
    }

    @Test("Zwei Neuansätze ohne Probe dazwischen: Der Endstand des letzten echten Laufs bleibt der alte Wert")
    func doubleRebaseKeepsStaleEnd() {
        var clock = CrediblePlaybackClock()
        _ = run(&clock, timesMs: [0, 1_000, 2_000, 3_000, 4_000, 5_000, 6_000, 6_792])
        clock.rebase(expectedStart: 0)
        clock.rebase(expectedStart: 0)
        #expect(clock.observe(timeMs: 6_792, lengthMs: 0, seekPending: false, uptime: 50) == nil)
        #expect(clock.observe(timeMs: 100, lengthMs: 0, seekPending: false, uptime: 51) == 0.1)
    }
}
