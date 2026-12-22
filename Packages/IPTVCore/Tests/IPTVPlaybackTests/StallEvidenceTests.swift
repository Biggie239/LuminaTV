import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (V3.5, M2): Stillstand nur mit Statistik-Beleg.
@Suite("Stillstand-Beleg aus der Statistik")
struct StallEvidenceTests {
    private func verdict(bytes: Int, pictures: Int, interval: TimeInterval = 10, wants: Bool = true) -> StallEvidence.Verdict {
        StallEvidence.evaluate(readBytesGain: bytes, displayedPicturesGain: pictures, observedInterval: interval, wantsPlayback: wants)
    }

    @Test("Beide Zähler 0 über das volle Intervall: Stillstand")
    func stalled() {
        #expect(StallEvidence.interval == PlaybackStallWatch.stallThreshold)
        #expect(verdict(bytes: 0, pictures: 0) == .stalled)
        #expect(verdict(bytes: 0, pictures: 0, interval: 60) == .stalled)
    }

    @Test("Wächst einer der beiden Zähler, ist es kein Stillstand (Radio: nur Bytes; Standbild: nur Bilder)")
    func oneCounterGrowing() {
        #expect(verdict(bytes: 1, pictures: 0) == .progressing)
        #expect(verdict(bytes: 0, pictures: 1) == .progressing)
        #expect(verdict(bytes: 5_000, pictures: 30, interval: 1) == .progressing)
    }

    @Test("Vor Ablauf des Intervalls: kein Urteil")
    func tooEarly() {
        #expect(verdict(bytes: 0, pictures: 0, interval: 9.99) == .undecided)
        #expect(verdict(bytes: 0, pictures: 0, interval: .nan) == .undecided)
    }

    @Test("Ohne gewollte Wiedergabe (Pause, Sprung, Ende) oder mit negativen Zuwächsen: kein Urteil")
    func notEligibleOrGarbage() {
        #expect(verdict(bytes: 0, pictures: 0, wants: false) == .undecided)
        #expect(verdict(bytes: -1, pictures: 0) == .undecided)
        #expect(verdict(bytes: 0, pictures: -1) == .undecided)
    }

    @Test("Zählerüberlauf modulo 2³²: Der Zuwachs bleibt positiv")
    func counterWraparound() {
        #expect(StallEvidence.gain(previous: 100, current: 160) == 60)
        #expect(StallEvidence.gain(previous: 100, current: 100) == 0)
        #expect(StallEvidence.gain(previous: 4_294_967_290, current: 4) == 10)
    }
}

@Suite("Stillstand – Bezugsprobe (B-930 V3.5)")
struct StallEvidenceTrackerTests {
    private typealias Tracker = StallEvidenceTracker

    @Test("Die erste Probe legt nur die Bezugsprobe fest und gilt als Fortschritt")
    func firstSampleIsNotAStall() {
        var tracker = Tracker()
        #expect(tracker.observe(readBytes: 100, displayedPictures: 5, nowUptime: 0, wantsPlayback: true) == .progressing)
    }

    @Test("Zuwachs verschiebt die Bezugsprobe: die Zeit zählt seit dem letzten Zuwachs")
    func intervalCountsFromTheLastGain() {
        var tracker = Tracker()
        _ = tracker.observe(readBytes: 100, displayedPictures: 5, nowUptime: 0, wantsPlayback: true)
        #expect(tracker.observe(readBytes: 100, displayedPictures: 6, nowUptime: 8, wantsPlayback: true) == .progressing)
        // Seit dem Zuwachs bei 8 s stehen beide Zähler: zehn Sekunden später (18 s) ist es ein Stillstand.
        #expect(tracker.observe(readBytes: 100, displayedPictures: 6, nowUptime: 12, wantsPlayback: true) == .undecided)
        #expect(tracker.observe(readBytes: 100, displayedPictures: 6, nowUptime: 17.9, wantsPlayback: true) == .undecided)
        #expect(tracker.observe(readBytes: 100, displayedPictures: 6, nowUptime: 18, wantsPlayback: true) == .stalled)
    }

    @Test("Ein einziger Zähler genügt als Zuwachs; die Uhr ist kein Eingang")
    func eitherCounterCounts() {
        var tracker = Tracker()
        _ = tracker.observe(readBytes: 0, displayedPictures: 0, nowUptime: 0, wantsPlayback: true)
        #expect(tracker.observe(readBytes: 10, displayedPictures: 0, nowUptime: 11, wantsPlayback: true) == .progressing)
        #expect(tracker.observe(readBytes: 10, displayedPictures: 3, nowUptime: 23, wantsPlayback: true) == .progressing)
    }

    @Test("Pause oder anhängiger Sprung beenden die Messung; danach beginnt sie von vorn")
    func notWantingPlaybackRestarts() {
        var tracker = Tracker()
        _ = tracker.observe(readBytes: 1, displayedPictures: 1, nowUptime: 0, wantsPlayback: true)
        #expect(tracker.observe(readBytes: 1, displayedPictures: 1, nowUptime: 9, wantsPlayback: false) == .undecided)
        // Wäre die Bezugsprobe von 0 s geblieben, wäre das hier schon ein Stillstand.
        #expect(tracker.observe(readBytes: 1, displayedPictures: 1, nowUptime: 12, wantsPlayback: true) == .progressing)
        #expect(tracker.observe(readBytes: 1, displayedPictures: 1, nowUptime: 21, wantsPlayback: true) == .undecided)
    }

    @Test("Ein Überlauf des 32-Bit-Zählers ist Zuwachs, kein Rücksprung")
    func counterWraparound() {
        var tracker = Tracker()
        _ = tracker.observe(readBytes: 4_294_967_290, displayedPictures: 0, nowUptime: 0, wantsPlayback: true)
        #expect(tracker.observe(readBytes: 5, displayedPictures: 0, nowUptime: 20, wantsPlayback: true) == .progressing)
    }

    @Test("reset verwirft die Bezugsprobe")
    func resetDiscards() {
        var tracker = Tracker()
        _ = tracker.observe(readBytes: 1, displayedPictures: 1, nowUptime: 0, wantsPlayback: true)
        tracker.reset()
        #expect(tracker.observe(readBytes: 1, displayedPictures: 1, nowUptime: 30, wantsPlayback: true) == .progressing)
    }
}
