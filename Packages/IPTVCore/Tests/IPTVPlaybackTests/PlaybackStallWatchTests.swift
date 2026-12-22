import Foundation
import Testing
@testable import IPTVPlayback

@Suite("Versiegter Film — Selbstheilung (B-819)")
struct PlaybackStallWatchTests {
    private let threshold = PlaybackStallWatch.stallThreshold

    @Test("Laufende Uhr löst nie einen Neuansatz aus")
    func advancingClockNeverRecovers() {
        var watch = PlaybackStallWatch()
        for second in 0...60 {
            let decision = watch.observe(
                position: TimeInterval(second), isEligible: true, nowUptime: TimeInterval(second)
            )
            #expect(decision == .none)
        }
    }

    @Test("Stehende Uhr löst nach der Schwelle genau einen Neuansatz aus")
    func frozenClockRecoversAfterThreshold() {
        var watch = PlaybackStallWatch()
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: 0) == .none)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold - 1) == .none)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold) == .recover)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold + 1) == .none)
    }

    @Test("Pause und Live zählen nicht als Stillstand")
    func ineligibleSamplesNeverRecover() {
        var watch = PlaybackStallWatch()
        for second in 0...60 {
            let decision = watch.observe(position: 30, isEligible: false, nowUptime: TimeInterval(second))
            #expect(decision == .none)
        }
    }

    @Test("Nach einer Pause beginnt die Wartezeit neu")
    func pauseRestartsTheTimer() {
        var watch = PlaybackStallWatch()
        _ = watch.observe(position: 30, isEligible: true, nowUptime: 0)
        _ = watch.observe(position: 30, isEligible: false, nowUptime: 8)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: 9) == .none)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: 8 + threshold - 1) == .none)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: 8 + threshold) == .recover)
    }

    @Test("Ohne Fortschritt wird nach der Höchstzahl aufgegeben, genau einmal")
    func givesUpAfterMaximumRecoveries() {
        var watch = PlaybackStallWatch()
        var now: TimeInterval = 0
        _ = watch.observe(position: 30, isEligible: true, nowUptime: now)
        for _ in 0..<PlaybackStallWatch.maxRecoveriesWithoutProgress {
            now += threshold
            #expect(watch.observe(position: 30, isEligible: true, nowUptime: now) == .recover)
        }
        now += threshold
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: now) == .giveUp)
        now += threshold
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: now) == .none)
    }

    @Test("Echter Fortschritt setzt die Zahl der Neuansätze zurück")
    func progressResetsRecoveryCount() {
        var watch = PlaybackStallWatch()
        _ = watch.observe(position: 30, isEligible: true, nowUptime: 0)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold) == .recover)
        #expect(watch.recoveriesWithoutProgress == 1)
        #expect(watch.observe(position: 32, isEligible: true, nowUptime: threshold + 2) == .none)
        #expect(watch.recoveriesWithoutProgress == 0)
    }

    @Test("Uhr ohne Wert nach dem Neuansatz zählt nicht als Fortschritt")
    func missingClockAfterRecoveryIsNoProgress() {
        var watch = PlaybackStallWatch()
        _ = watch.observe(position: 30, isEligible: true, nowUptime: 0)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold) == .recover)
        // Der neue Player meldet erst nichts, dann die Startstelle, und bleibt dort stehen.
        #expect(watch.observe(position: nil, isEligible: true, nowUptime: threshold + 1) == .none)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold + 2) == .none)
        #expect(watch.recoveriesWithoutProgress == 1)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: threshold * 2) == .recover)
        #expect(watch.recoveriesWithoutProgress == 2)
    }

    @Test("Ein neuer Titel vergisst auch ein früheres Aufgeben")
    func resetClearsGiveUp() {
        var watch = PlaybackStallWatch()
        var now: TimeInterval = 0
        _ = watch.observe(position: 30, isEligible: true, nowUptime: now)
        for _ in 0...PlaybackStallWatch.maxRecoveriesWithoutProgress {
            now += threshold
            _ = watch.observe(position: 30, isEligible: true, nowUptime: now)
        }
        watch.reset()
        _ = watch.observe(position: 30, isEligible: true, nowUptime: now)
        #expect(watch.observe(position: 30, isEligible: true, nowUptime: now + threshold) == .recover)
    }

    @Test("Rücksprung nach dem Neuansatz setzt die Grenze nicht zurück (PR #622)")
    func rewindAfterRecoveryDoesNotResetBudget() {
        var watch = PlaybackStallWatch()
        var now: TimeInterval = 0
        _ = watch.observe(position: 300, isEligible: true, nowUptime: now)
        var decisions: [PlaybackStallWatch.Decision] = []
        for _ in 0...PlaybackStallWatch.maxRecoveriesWithoutProgress {
            now += threshold
            decisions.append(watch.observe(position: 300, isEligible: true, nowUptime: now))
            // Der neue Player meldet erst eine Stelle kurz davor, dann wieder dieselbe Stelle.
            now += 1
            _ = watch.observe(position: 298, isEligible: true, nowUptime: now)
            now += 1
            _ = watch.observe(position: 300, isEligible: true, nowUptime: now)
        }
        #expect(decisions.filter { $0 == .recover }.count == PlaybackStallWatch.maxRecoveriesWithoutProgress)
        #expect(decisions.last == .giveUp)
    }

    @Test("Ein Sprung des Nutzers beginnt neu, auch rückwärts")
    func userSeekRestartsBudgetAndAnchor() {
        var watch = PlaybackStallWatch()
        _ = watch.observe(position: 300, isEligible: true, nowUptime: 0)
        #expect(watch.observe(position: 300, isEligible: true, nowUptime: threshold) == .recover)
        watch.noteUserSeek(to: 100, nowUptime: threshold + 1)
        #expect(watch.recoveriesWithoutProgress == 0)
        _ = watch.observe(position: 100, isEligible: true, nowUptime: threshold + 2)
        #expect(watch.observe(position: 102, isEligible: true, nowUptime: threshold + 4) == .none)
        #expect(watch.recoveriesWithoutProgress == 0)
    }

    @Test("Rückwärtssprung mit verzögerter Landung gibt bei echtem Fortschritt nicht auf (PR #622)")
    func delayedLandingAfterBackwardSeekKeepsBudget() {
        var watch = PlaybackStallWatch()
        var now: TimeInterval = 0
        _ = watch.observe(position: 300, isEligible: true, nowUptime: now)
        now += 1
        watch.noteUserSeek(to: 100, nowUptime: now)
        // Bis zur Landung reicht der Aufrufer keine Uhrprobe durch.
        now += 1
        _ = watch.observe(position: nil, isEligible: true, nowUptime: now)
        now += 1
        _ = watch.observe(position: 100, isEligible: true, nowUptime: now)
        var decisions: [PlaybackStallWatch.Decision] = []
        for step in 1...4 {
            now += threshold
            decisions.append(watch.observe(position: 100 + Double(step - 1) * 2, isEligible: true, nowUptime: now))
            now += 1
            _ = watch.observe(position: 100 + Double(step) * 2, isEligible: true, nowUptime: now)
        }
        #expect(!decisions.contains(.giveUp))
        #expect(watch.recoveriesWithoutProgress == 0)
    }
}

@Suite("Neuansatz aus anderem Anlass zählt gegen dieselbe Obergrenze (B-930 V1.3)")
struct PlaybackStallWatchExternalRecoveryTests {
    @Test("Jeder externe Neuansatz erhöht den Zähler bis zur Obergrenze")
    func countsAgainstTheSameCap() {
        var watch = PlaybackStallWatch()
        for attempt in 1...PlaybackStallWatch.maxRecoveriesWithoutProgress {
            watch.noteExternalRecovery(nowUptime: TimeInterval(attempt))
            #expect(watch.recoveriesWithoutProgress == attempt)
        }
        // Mit erreichter Obergrenze gibt auch der Stillstandswächter auf (nicht ein vierter Neuansatz).
        _ = watch.observe(position: 5, isEligible: true, nowUptime: 10)
        #expect(watch.observe(position: 5, isEligible: true, nowUptime: 10 + PlaybackStallWatch.stallThreshold) == .giveUp)
    }

    @Test("Echter Fortschritt über die weiteste Stelle hinaus setzt den Zähler zurück")
    func realProgressResetsTheCount() {
        var watch = PlaybackStallWatch()
        _ = watch.observe(position: 5, isEligible: true, nowUptime: 0)
        watch.noteExternalRecovery(nowUptime: 1)
        watch.noteExternalRecovery(nowUptime: 2)
        #expect(watch.recoveriesWithoutProgress == 2)
        _ = watch.observe(position: 5.1, isEligible: true, nowUptime: 3)   // unter der Toleranz
        #expect(watch.recoveriesWithoutProgress == 2)
        _ = watch.observe(position: 9, isEligible: true, nowUptime: 4)
        #expect(watch.recoveriesWithoutProgress == 0)
    }

    @Test("Der externe Neuansatz startet die Wartezeit neu, ein Stillstand löst nicht sofort einen zweiten aus")
    func restartsTheTimer() {
        var watch = PlaybackStallWatch()
        _ = watch.observe(position: 5, isEligible: true, nowUptime: 0)
        watch.noteExternalRecovery(nowUptime: 8)
        #expect(watch.observe(position: 5, isEligible: true, nowUptime: 8 + PlaybackStallWatch.stallThreshold - 1) == .none)
        #expect(watch.observe(position: 5, isEligible: true, nowUptime: 8 + PlaybackStallWatch.stallThreshold) == .recover)
    }

    @Test("Ein neuer Titel vergisst die externen Neuansätze")
    func resetForgets() {
        var watch = PlaybackStallWatch()
        watch.noteExternalRecovery(nowUptime: 1)
        watch.reset()
        #expect(watch.recoveriesWithoutProgress == 0)
    }
}
