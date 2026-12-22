import Foundation
import Testing
@testable import IPTVPlayback

// B-533 ④ Task 1: reine „Endet um"-Berechnung, Banner-Auto-Hide-Dauer und Engine-Rebuild-
// Entscheidung für das tvOS-Player-Overlay.

// MARK: - endDate

@Test func endDateWithKnownDurationAddsRemainingTime() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    // 100 s Dauer, 40 s Position -> 60 s Rest -> exakt auf der Minute, keine Rundung nötig.
    let endDate = PlaybackOverlayClock.endDate(now: now, position: 40, duration: 100)
    #expect(endDate == Date(timeIntervalSinceReferenceDate: 60))
}

@Test func endDateIsNilWithoutDuration() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    #expect(PlaybackOverlayClock.endDate(now: now, position: 40, duration: nil) == nil)
}

@Test func endDateIsNilForNonPositiveOrNonFiniteDuration() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    #expect(PlaybackOverlayClock.endDate(now: now, position: 0, duration: 0) == nil)
    #expect(PlaybackOverlayClock.endDate(now: now, position: 0, duration: -5) == nil)
    #expect(PlaybackOverlayClock.endDate(now: now, position: 0, duration: .infinity) == nil)
    #expect(PlaybackOverlayClock.endDate(now: now, position: 0, duration: .nan) == nil)
}

@Test func endDateRoundsDownBelowHalfMinute() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    // Rest 1:29 -> rundet ab auf die volle Minute.
    let endDate = PlaybackOverlayClock.endDate(now: now, position: 0, duration: 89)
    #expect(endDate == Date(timeIntervalSinceReferenceDate: 60))
}

@Test func endDateRoundsUpAboveHalfMinute() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    // Rest 1:31 -> rundet auf auf die nächste volle Minute.
    let endDate = PlaybackOverlayClock.endDate(now: now, position: 0, duration: 91)
    #expect(endDate == Date(timeIntervalSinceReferenceDate: 120))
}

// Exakter Gleichstand bei 30 s Rest: `.rounded()`s Standardregel (von Null weg) rundet den
// exakten Tie-Break aufwärts — der einzige Fall, der die "kaufmännisch runden"-Doku-Aussage
// tatsächlich belegt (29/31 s treffen die Kante selbst nicht).
@Test func endDateRoundsHalfMinuteTieUpward() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    // Rest exakt 1:30 -> Gleichstand, rundet aufwärts auf die nächste volle Minute.
    let endDate = PlaybackOverlayClock.endDate(now: now, position: 0, duration: 90)
    #expect(endDate == Date(timeIntervalSinceReferenceDate: 120))
}

// `position.isFinite`-Guard: NaN/Infinity als Position ergeben ein definiertes `nil` statt
// eines Crashs oder einer undefinierten Restzeit-Berechnung.
@Test func endDateIsNilForNonFinitePosition() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    #expect(PlaybackOverlayClock.endDate(now: now, position: .nan, duration: 100) == nil)
    #expect(PlaybackOverlayClock.endDate(now: now, position: .infinity, duration: 100) == nil)
    #expect(PlaybackOverlayClock.endDate(now: now, position: -.infinity, duration: 100) == nil)
}

// Rundungsdrift der Engine (Position > Dauer) darf den Rest nie negativ werden lassen.
@Test func endDateClampsPositionBeyondDurationToNow() {
    let now = Date(timeIntervalSinceReferenceDate: 0)
    let endDate = PlaybackOverlayClock.endDate(now: now, position: 150, duration: 100)
    #expect(endDate == now)
}

// MARK: - zapBannerDuration

@Test func zapBannerDurationIsFourSeconds() {
    #expect(PlaybackOverlayClock.zapBannerDuration == 4)
}

// MARK: - engineNeedsRebuild

@Test func engineNeedsRebuildIsFalseForSameKind() {
    #expect(!PlaybackOverlayClock.engineNeedsRebuild(current: .vlc, next: .vlc))
    #expect(!PlaybackOverlayClock.engineNeedsRebuild(current: .avkit, next: .avkit))
}

@Test func engineNeedsRebuildIsTrueForDifferentKind() {
    #expect(PlaybackOverlayClock.engineNeedsRebuild(current: .vlc, next: .avkit))
    #expect(PlaybackOverlayClock.engineNeedsRebuild(current: .avkit, next: .vlc))
}
