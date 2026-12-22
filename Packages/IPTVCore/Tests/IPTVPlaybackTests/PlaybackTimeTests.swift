import Testing
@testable import IPTVPlayback

/// `PlaybackTime` ist reine Value-Logik (Sanitisierung, Seek-Klemmung, Formatierung) — ohne
/// abspielendes Medium testbar, anders als die Engine-Getter selbst (siehe `AVKitPlaybackEngine`).
@Suite struct PlaybackTimeTests {
    // MARK: - sanitized

    @Test func sanitizedKeepsNormalValues() {
        let time = PlaybackTime.sanitized(position: 42, duration: 120)
        #expect(time.position == 42)
        #expect(time.duration == 120)
    }

    @Test func sanitizedNaNPositionBecomesZero() {
        let time = PlaybackTime.sanitized(position: .nan, duration: 120)
        #expect(time.position == 0)
    }

    @Test func sanitizedInfinitePositionBecomesZero() {
        let time = PlaybackTime.sanitized(position: .infinity, duration: 120)
        #expect(time.position == 0)
    }

    @Test func sanitizedNegativePositionBecomesZero() {
        let time = PlaybackTime.sanitized(position: -5, duration: 120)
        #expect(time.position == 0)
    }

    @Test func sanitizedNaNDurationBecomesNil() {
        let time = PlaybackTime.sanitized(position: 10, duration: .nan)
        #expect(time.duration == nil)
    }

    @Test func sanitizedInfiniteDurationBecomesNil() {
        let time = PlaybackTime.sanitized(position: 10, duration: .infinity)
        #expect(time.duration == nil)
    }

    @Test func sanitizedZeroDurationBecomesNil() {
        let time = PlaybackTime.sanitized(position: 10, duration: 0)
        #expect(time.duration == nil)
    }

    @Test func sanitizedNegativeDurationBecomesNil() {
        let time = PlaybackTime.sanitized(position: 10, duration: -1)
        #expect(time.duration == nil)
    }

    @Test func sanitizedNilDurationStaysNil() {
        let time = PlaybackTime.sanitized(position: 10, duration: nil)
        #expect(time.duration == nil)
    }

    // MARK: - clampedSeekTarget

    @Test func clampedSeekTargetBelowZeroClampsToZero() {
        let target = PlaybackTime.clampedSeekTarget(-10, duration: 100)
        #expect(target == 0)
    }

    @Test func clampedSeekTargetAboveDurationClampsToDuration() {
        let target = PlaybackTime.clampedSeekTarget(150, duration: 100)
        #expect(target == 100)
    }

    @Test func clampedSeekTargetWithinRangeIsUnchanged() {
        let target = PlaybackTime.clampedSeekTarget(50, duration: 100)
        #expect(target == 50)
    }

    @Test func clampedSeekTargetWithoutDurationOnlyClampsBelow() {
        let target = PlaybackTime.clampedSeekTarget(10_000, duration: nil)
        #expect(target == 10_000)
        let negative = PlaybackTime.clampedSeekTarget(-5, duration: nil)
        #expect(negative == 0)
    }

    @Test func clampedSeekTargetNaNBecomesZero() {
        let target = PlaybackTime.clampedSeekTarget(.nan, duration: 100)
        #expect(target == 0)
    }

    // MARK: - formatted

    @Test func formattedZeroSeconds() {
        #expect(PlaybackTime.formatted(0) == "0:00")
    }

    @Test func formattedUnderOneMinute() {
        #expect(PlaybackTime.formatted(59) == "0:59")
    }

    @Test func formattedOverOneMinute() {
        #expect(PlaybackTime.formatted(61) == "1:01")
    }

    @Test func formattedOverOneHour() {
        #expect(PlaybackTime.formatted(3_661) == "1:01:01")
    }

    // MARK: - VLC-Clock (B-509)

    @Test func vlcClockUsesTimeWhenValid() {
        let time = PlaybackTime.fromVLCClock(timeMs: 12_500, lengthMs: 120_000, positionFraction: 0.5)
        #expect(time.position == 12.5)
        #expect(time.duration == 120)
    }

    @Test func vlcClockFallsBackToFractionWhenTimeNegative() {
        let time = PlaybackTime.fromVLCClock(timeMs: -1, lengthMs: 100_000, positionFraction: 0.25)
        #expect(time.position == 25)
        #expect(time.duration == 100)
    }

    @Test func vlcClockFallsBackToFractionWhenTimeStuckAtZero() {
        let time = PlaybackTime.fromVLCClock(timeMs: 0, lengthMs: 200_000, positionFraction: 0.1)
        // VLCKit liefert `position` als Float; 0,1 ist darin nicht exakt darstellbar.
        #expect(abs(time.position - 20) < 0.001)
        #expect(time.duration == 200)
    }

    @Test func vlcClockKeepsZeroAtStart() {
        let time = PlaybackTime.fromVLCClock(timeMs: 0, lengthMs: 200_000, positionFraction: 0)
        #expect(time.position == 0)
        #expect(time.duration == 200)
    }

    /// B-930 D1 (P4): Was `fromVLCClock` heute für Werte AUSSERHALB der Laufzeit liefert. Das ist
    /// kein gewünschtes Verhalten, sondern der Stand vor dem Umstieg — die Abweichung einer
    /// späteren VLC-Fassung wird so sichtbar, statt unbemerkt in die Anzeige zu laufen.
    @Test func uhrwerteAusserhalbDerLaufzeit() {
        // Zeit über der Länge: wird NICHT auf die Länge gekappt.
        let ueber = PlaybackTime.fromVLCClock(timeMs: 130_000, lengthMs: 120_000, positionFraction: 0.5)
        #expect(ueber.position == 130)
        #expect(ueber.duration == 120)

        // Negative Zeit ohne brauchbaren Anteil: Position 0.
        let negativOhneAnteil = PlaybackTime.fromVLCClock(timeMs: -1, lengthMs: 100_000, positionFraction: 0)
        #expect(negativOhneAnteil.position == 0)
        #expect(negativOhneAnteil.duration == 100)

        // Negative Länge: keine Laufzeit, die Zeit gilt unverändert.
        let negativeLaenge = PlaybackTime.fromVLCClock(timeMs: 12_500, lengthMs: -5_000, positionFraction: 0.5)
        #expect(negativeLaenge.position == 12.5)
        #expect(negativeLaenge.duration == nil)

        // Länge 0 mit Position: ebenso keine Laufzeit.
        let laenge0 = PlaybackTime.fromVLCClock(timeMs: 12_500, lengthMs: 0, positionFraction: 0.5)
        #expect(laenge0.position == 12.5)
        #expect(laenge0.duration == nil)

        // Länge 0 und Zeit 0: Der Anteil kann ohne Laufzeit nichts ausrechnen.
        let ohneAlles = PlaybackTime.fromVLCClock(timeMs: 0, lengthMs: 0, positionFraction: 0.5)
        #expect(ohneAlles.position == 0)
        #expect(ohneAlles.duration == nil)

        // Anteil über 1,01 gilt als unbrauchbar.
        let anteilZuHoch = PlaybackTime.fromVLCClock(timeMs: 0, lengthMs: 200_000, positionFraction: 1.5)
        #expect(anteilZuHoch.position == 0)
    }

    // MARK: - Scrub-Interaktion

    @Test func scrubEndReleasesInteractionAndReturnsClampedTarget() {
        var scrub = PlaybackScrubState()
        scrub.begin(at: 30)
        scrub.update(to: 150)

        let target = scrub.end(duration: 100)

        #expect(target == 100)
        #expect(scrub.isActive == false)
    }

    @Test func duplicateScrubEndDoesNotSeekTwice() {
        var scrub = PlaybackScrubState()
        scrub.begin(at: 30)
        scrub.update(to: 40)

        #expect(scrub.end(duration: 100) == 40)
        #expect(scrub.end(duration: 100) == nil)
    }

    @Test func moveWithoutBeginStillEndsAtFingerPosition() {
        var scrub = PlaybackScrubState()
        scrub.move(to: 48)

        #expect(scrub.isActive)
        #expect(scrub.end(duration: 100) == 48)
    }

    @Test func fingerOnTrackMapsToClampedSeconds() {
        #expect(PlaybackScrubState.position(at: 25, width: 100, duration: 200) == 50)
        #expect(PlaybackScrubState.position(at: -10, width: 100, duration: 200) == 0)
        #expect(PlaybackScrubState.position(at: 150, width: 100, duration: 200) == 200)
        #expect(PlaybackScrubState.position(at: 10, width: 0, duration: 200) == 0)
    }
}
