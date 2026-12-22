import Testing
@testable import IPTVDesignSystem

/// Rechentest der Fokushaltung (B-898 R8a-3, Apple TV): Wann bleibt der Fokus auf dem gewählten Chip?
@Suite struct ChipFocusHoldTests {
    private let t0 = ContinuousClock.now

    @Test func clickOnOtherChipWithContentArms() {
        let hold = ChipFocusHold.arm(clicked: "HD", selection: "Alle", contentIsEmpty: false, now: t0)
        #expect(hold == ChipFocusHold(chip: "HD", armedAt: t0))
    }

    @Test func noArmingOnSameChipOrAlreadyEmptyContent() {
        #expect(ChipFocusHold.arm(clicked: "Alle", selection: "Alle", contentIsEmpty: false, now: t0) == nil)
        #expect(ChipFocusHold.arm(clicked: "★", selection: "HD", contentIsEmpty: true, now: t0) == nil)
    }

    @Test func otherChipWithinWindowAndEmptyContentGivesTheClickedChip() {
        let hold = ChipFocusHold(chip: "HD", armedAt: t0)
        #expect(hold.target(arrivedAt: "Alle", contentIsEmpty: true, now: t0.advanced(by: .milliseconds(30))) == "HD")
        #expect(hold.target(arrivedAt: "Liste", contentIsEmpty: true, now: t0.advanced(by: ChipFocusHold.window)) == "HD")
    }

    @Test func nothingForNilSameChipExpiredOrFilledContent() {
        let hold = ChipFocusHold(chip: "HD", armedAt: t0)
        let soon = t0.advanced(by: .milliseconds(30))
        #expect(hold.target(arrivedAt: nil, contentIsEmpty: true, now: soon) == nil)
        #expect(hold.target(arrivedAt: "HD", contentIsEmpty: true, now: soon) == nil)
        #expect(hold.target(arrivedAt: "Alle", contentIsEmpty: true, now: t0.advanced(by: ChipFocusHold.window + .milliseconds(1))) == nil)
        #expect(hold.target(arrivedAt: "Alle", contentIsEmpty: false, now: soon) == nil)
    }

    @Test func windowStaysWithinTheMeasuredBounds() {
        #expect(ChipFocusHold.window >= .milliseconds(150))
        #expect(ChipFocusHold.window <= .milliseconds(500))
        #expect(ChipFocusHold(chip: "HD", armedAt: t0).isExpired(now: t0.advanced(by: ChipFocusHold.window + .milliseconds(1))))
        #expect(!ChipFocusHold(chip: "HD", armedAt: t0).isExpired(now: t0))
    }

    /// Jeder Halter trägt seinen eigenen Klick und seine eigene Frist. Dass ein neuer Klick den gemeinsamen Halter
    /// am Bildschirm ersetzt, belegt nicht dieser Rechentest, sondern der Aufrufer (`GenreChipRow`, Messtest HD/★).
    @Test func eachHoldKeepsItsOwnChipAndWindow() {
        let first = ChipFocusHold.arm(clicked: "HD", selection: "Alle", contentIsEmpty: false, now: t0)
        let second = ChipFocusHold.arm(clicked: "★", selection: "HD", contentIsEmpty: false, now: t0.advanced(by: .milliseconds(40)))
        let arrival = t0.advanced(by: .milliseconds(60))
        #expect(first?.target(arrivedAt: "Alle", contentIsEmpty: true, now: arrival) == "HD")
        #expect(second?.target(arrivedAt: "Alle", contentIsEmpty: true, now: arrival) == "★")
        // Die Frist läuft je Klick: Nach 150 ms ab dem ersten gilt der erste nicht mehr, der zweite noch.
        let late = t0.advanced(by: .milliseconds(160))
        #expect(first?.target(arrivedAt: "Alle", contentIsEmpty: true, now: late) == nil)
        #expect(second?.target(arrivedAt: "Alle", contentIsEmpty: true, now: late) == "★")
    }

    /// Wieder gefüllter Inhalt (Nachladen, Filterwechsel) entwertet die Korrektur, auch innerhalb der Frist.
    @Test func refilledContentCancelsTheCorrection() {
        let hold = ChipFocusHold(chip: "HD", armedAt: t0)
        let soon = t0.advanced(by: .milliseconds(20))
        #expect(hold.target(arrivedAt: "Alle", contentIsEmpty: true, now: soon) == "HD")
        #expect(hold.target(arrivedAt: "Alle", contentIsEmpty: false, now: soon) == nil)
    }
}
