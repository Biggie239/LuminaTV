import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (V3.6): Ein Sprung ist erst gelandet, wenn Bilder wachsen UND die Uhrprobe zu
/// diesem Sprung gehört (nicht Ziel, nicht alter Stand, im Korridor).
@Suite("Sprunglandung 4.x")
struct SeekLandingRuleTests {
    private struct Probe {
        let elapsed: TimeInterval
        let gain: Int
        let clock: TimeInterval
    }

    private func verdict(
        gain: Int, clock: TimeInterval?, elapsed: TimeInterval, target: TimeInterval = 3_600, atIssue: TimeInterval = 2
    ) -> SeekLandingRule.Verdict {
        SeekLandingRule.evaluate(target: target, clockAtIssue: atIssue, displayedPicturesGain: gain, clock: clock, elapsed: elapsed)
    }

    @Test("Gelandet: Bilder wachsen und die Uhr liegt im Korridor um das Ziel, weg von Ziel und altem Stand")
    func landed() {
        #expect(verdict(gain: 5, clock: 3_601.2, elapsed: 2.5) == .landed)
        // Landung in einem Schlüsselbild vor dem Ziel zählt ebenfalls.
        #expect(verdict(gain: 1, clock: 3_598, elapsed: 2.5) == .landed)
    }

    @Test("Eine alte Probe nie: Ziel 3600 s, Stand 2 s, ein Bild mehr ergibt keine Landung")
    func staleProbeNeverLands() {
        #expect(verdict(gain: 1, clock: 2, elapsed: 1) == .pending)
        #expect(verdict(gain: 1, clock: 2.4, elapsed: 1) == .pending) // innerhalb des Rauschens um den alten Stand
        // Auch ein Wert irgendwo anders (weder alt noch am Ziel) ist keine Landung: außerhalb des Korridors.
        #expect(verdict(gain: 1, clock: 1_800, elapsed: 1) == .pending)
        #expect(verdict(gain: 1, clock: 3_589, elapsed: 1) == .pending)
        #expect(verdict(gain: 1, clock: 3_700, elapsed: 1) == .pending)
        // Kurzer Sprung: Der alte Stand liegt im Korridor und zählt trotzdem nicht.
        #expect(verdict(gain: 3, clock: 10, elapsed: 1, target: 12, atIssue: 10) == .pending)
        #expect(verdict(gain: 3, clock: 12.8, elapsed: 1, target: 12, atIssue: 10) == .landed)
    }

    /// Bei kurzem Sprung liegt die weiterlaufende alte Uhr im Korridor.
    @Test("Kurzer Sprung 10 → 12 s: Die weiterlaufende alte Uhr mit Bildzuwachs ist keine Landung, bis ein Sprung belegt ist")
    func oldPlaybackAtShortJumpNeverLands() {
        func short(_ probe: Probe) -> SeekLandingRule.Verdict {
            SeekLandingRule.evaluate(
                target: 12, clockAtIssue: 10, displayedPicturesGain: probe.gain, clock: probe.clock, elapsed: probe.elapsed
            )
        }
        // Start 10 s, nach 1 s Uhr 11 s, +1 Bild: alle Einzelbedingungen erfüllt, aber nur Weiterspielen.
        #expect(short(Probe(elapsed: 1, gain: 1, clock: 11)) == .pending)
        // Weiterspielen bleibt im Takt der alten Uhr (grob, mit Rauschen): nie gelandet.
        let oldPlayback = [
            Probe(elapsed: 1, gain: 1, clock: 11), Probe(elapsed: 2, gain: 5, clock: 12.2),
            Probe(elapsed: 3, gain: 30, clock: 13), Probe(elapsed: 4, gain: 60, clock: 14.4)
        ]
        for probe in oldPlayback {
            #expect(short(probe) == .pending, "elapsed \(probe.elapsed)")
        }
        // Ohne Beleg endet die Regel mit Zeitablauf; der Aufrufer entscheidet.
        #expect(short(Probe(elapsed: 5, gain: 90, clock: 15)) == .timedOut)
        // Belegter Sprung: weicht von der Fortsetzung ab (Schlüsselbild vor dem Ziel bei 11,2 s nach 3 s).
        #expect(short(Probe(elapsed: 3, gain: 30, clock: 11.2)) == .landed)
        // Gleiches Ergebnis für einen Sprung zurück, der von der Fortsetzung abweicht.
        #expect(SeekLandingRule.evaluate(
            target: 6, clockAtIssue: 10, displayedPicturesGain: 2, clock: 6.9, elapsed: 2
        ) == .landed)
    }

    @Test("Die Fortsetzung des alten Stands skaliert mit dem Tempo")
    func continuationScalesWithRate() {
        // Alt 10 s, Tempo 2, nach 2 s erwartet die alte Wiedergabe 14 s.
        let old = SeekLandingRule.evaluate(
            target: 15, clockAtIssue: 10, displayedPicturesGain: 3, clock: 14, elapsed: 2, rateFactor: 2
        )
        #expect(old == .pending)
    }

    @Test("Rand der Fortsetzungstoleranz: Abstand 1,5 s zur Fortsetzung ist noch erklärbar, 1,51 s nicht")
    func continuationToleranceEdge() {
        func probe(_ clock: TimeInterval) -> SeekLandingRule.Verdict {
            SeekLandingRule.evaluate(target: 15, clockAtIssue: 10, displayedPicturesGain: 3, clock: clock, elapsed: 1)
        }
        #expect(probe(12.5) == .pending)
        #expect(probe(12.51) == .landed)
    }

    @Test("Echte Schlüsselbildlandung vor dem Ziel bei weitem Sprung bleibt eine Landung (kein Verlust durch die Fortsetzungsregel)")
    func keyframeLandingBeforeTarget() {
        #expect(verdict(gain: 4, clock: 3_594.8, elapsed: 3.2) == .landed)
        #expect(SeekLandingRule.continuationTolerance == 1.5)
    }

    @Test("Exaktes Ziel wird nie als Landung akzeptiert, auch mit Bildzuwachs (VLC meldet 2–2,5 s den Zielwert)")
    func exactTargetIsNeverAccepted() {
        for elapsed in [0.3, 1.5, 2.5, 4.0] {
            #expect(verdict(gain: 10, clock: 3_600, elapsed: elapsed) == .pending, "\(elapsed)")
        }
    }

    @Test("Schwellenvergleich: Abstand 0,5 s zum Ziel zählt noch nicht, 0,51 s schon")
    func thresholdComparison() {
        #expect(verdict(gain: 10, clock: 3_600.5, elapsed: 1.5) == .pending)
        #expect(verdict(gain: 10, clock: 3_599.5, elapsed: 1.5) == .pending)
        #expect(verdict(gain: 10, clock: 3_600.51, elapsed: 1.5) == .landed)
    }

    @Test("Ohne Bildzuwachs keine Landung, auch wenn die Uhr im Korridor liegt")
    func noPicturesNoLanding() {
        #expect(verdict(gain: 0, clock: 3_601, elapsed: 2) == .pending)
        #expect(verdict(gain: -3, clock: 3_601, elapsed: 2) == .pending)
    }

    @Test("Frist: ab 5 s ohne Landung ein Zeitablauf; davor offen; die Landung geht vor")
    func deadline() {
        #expect(SeekLandingRule.landingDeadline == 5)
        #expect(SeekLandingRule.landingDeadline >= 3) // V3.6
        #expect(verdict(gain: 0, clock: 3_600, elapsed: 4.99) == .pending)
        #expect(verdict(gain: 0, clock: 3_600, elapsed: 5) == .timedOut)
        #expect(verdict(gain: 4, clock: 3_604, elapsed: 9) == .landed)
    }

    @Test("Ohne Uhr oder mit unbrauchbaren Werten nie gelandet")
    func noClock() {
        #expect(verdict(gain: 9, clock: nil, elapsed: 1) == .pending)
        #expect(verdict(gain: 9, clock: nil, elapsed: 6) == .timedOut)
        #expect(verdict(gain: 9, clock: .nan, elapsed: 1) == .pending)
        #expect(verdict(gain: 9, clock: 3_601, elapsed: .nan) == .pending)
    }

    @Test("Der obere Korridorrand wächst mit dem Abspielen: Tempo und verstrichene Zeit")
    func corridorUpperEdge() {
        #expect(verdict(gain: 1, clock: 3_603.5, elapsed: 3) == .landed) // 3600 + 3 + 0,5
        #expect(verdict(gain: 1, clock: 3_603.6, elapsed: 3) == .pending)
        let fast = SeekLandingRule.evaluate(
            target: 3_600, clockAtIssue: 2, displayedPicturesGain: 1, clock: 3_606.4, elapsed: 3, rateFactor: 2
        )
        #expect(fast == .landed)
    }

    /// Gemessene Meldefolge: 2–2,5 s Zielwert, dann grobe Uhr im Sekundentakt. Die Landung muss vor
    /// der Frist erkannt werden — auch wenn der erste echte Wert noch am Rand liegt.
    @Test("Gemessene Meldefolge (Ziel 2,5 s lang, dann Sekundentakt): Landung vor der Frist")
    func measuredReportingSequence() {
        // (elapsed, Bildzuwachs, Uhr)
        let sequence = [
            Probe(elapsed: 0.5, gain: 0, clock: 3_600), Probe(elapsed: 1.0, gain: 0, clock: 3_600),
            Probe(elapsed: 1.5, gain: 0, clock: 3_600), Probe(elapsed: 2.0, gain: 1, clock: 3_600),
            Probe(elapsed: 2.5, gain: 2, clock: 3_600),
            Probe(elapsed: 3.5, gain: 40, clock: 3_600.4), // erster Takt der echten Uhr, noch im Rauschen um das Ziel
            Probe(elapsed: 4.5, gain: 70, clock: 3_601.4)
        ]
        var landedAt: TimeInterval?
        for probe in sequence where landedAt == nil {
            let result = verdict(gain: probe.gain, clock: probe.clock, elapsed: probe.elapsed)
            if result == .landed { landedAt = probe.elapsed }
            #expect(result != .timedOut, "Frist vor der Landung bei \(probe.elapsed) s")
        }
        let found = landedAt ?? .infinity
        #expect(found == 4.5)
        #expect(found < SeekLandingRule.landingDeadline)
    }

    /// Gemeinsame Sequenz mit der glaubwürdigen Uhr: Bei anhängigem Sprung verwirft sie jede Probe,
    /// die Landung wertet die rohe Zeit; erst danach zählt die Uhr wieder — ab der Landestelle.
    @Test("Gemeinsame Sequenz mit CrediblePlaybackClock: erst Landung, dann rebase, dann zählt die Uhr")
    func sharedSequenceWithCredibleClock() {
        var clock = CrediblePlaybackClock()
        for second in 0...2 {
            _ = clock.observe(timeMs: second * 1_000, lengthMs: 0, seekPending: false, uptime: TimeInterval(second))
        }
        #expect(clock.lastCredibleTime == 2)
        let raw = [
            Probe(elapsed: 1.0, gain: 0, clock: 3_600), Probe(elapsed: 2.0, gain: 1, clock: 3_600),
            Probe(elapsed: 3.5, gain: 30, clock: 3_601.4)
        ]
        var landedAt: TimeInterval?
        for probe in raw {
            let (elapsed, gain, time) = (probe.elapsed, probe.gain, probe.clock)
            let uptime = 2 + elapsed
            // Anhängig: Die glaubwürdige Uhr nimmt keine Probe, egal was VLC meldet.
            let credible = clock.observe(timeMs: Int(time * 1_000), lengthMs: 7_200_000, seekPending: landedAt == nil, uptime: uptime)
            if landedAt == nil {
                #expect(credible == nil)
                if verdict(gain: gain, clock: time, elapsed: elapsed) == .landed { landedAt = time }
            }
        }
        #expect(landedAt == 3_601.4)
        clock.rebase(expectedStart: landedAt ?? 0)
        #expect(clock.observe(timeMs: 3_602_400, lengthMs: 7_200_000, seekPending: false, uptime: 7.5) == 3_602.4)
        // Der Stand vor dem Sprung zählt nach der Landung nicht mehr.
        #expect(clock.observe(timeMs: 2_000, lengthMs: 7_200_000, seekPending: false, uptime: 8.5) == nil)
    }
}
