import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-907 — Automat für „Überspringen“ und „Nächste Folge“, ohne Uhr: Ein Aufruf von `evaluate`
/// ist ein Takt.
@Suite struct SkipOfferStateTests {
    private static let duration: TimeInterval = 2_700

    private static func seg(_ kind: SkipSegmentKind, _ start: TimeInterval, _ end: TimeInterval) -> SkipSegment {
        guard let segment = SkipSegment(kind: kind, start: start, end: end) else {
            preconditionFailure("Testsegment ungültig")
        }
        return segment
    }

    private static func input(
        _ position: TimeInterval,
        duration: TimeInterval? = SkipOfferStateTests.duration,
        playing: Bool = true,
        next: Bool = true,
        autoplay: Bool = true,
        awaiting: Bool = false
    ) -> SkipOfferInput {
        SkipOfferInput(
            position: position, duration: duration, isPlaying: playing,
            hasNextEpisode: next, autoplayEnabled: autoplay, isAwaitingSeekLanding: awaiting
        )
    }

    private static func introState() -> SkipOfferState {
        SkipOfferState(segments: EpisodeSegments(intro: seg(.intro, 10, 70)))
    }

    // MARK: Sichtbarkeit

    @Test func introVisibleFromStartUntilThreeSecondsBeforeEnd() {
        var state = Self.introState()
        #expect(state.evaluate(Self.input(9.9)) == .none)
        #expect(state.evaluate(Self.input(10)) == .skip(kind: .intro, target: 70))
        #expect(state.evaluate(Self.input(66.9)) == .skip(kind: .intro, target: 70))
        #expect(state.evaluate(Self.input(67)) == .none)
        #expect(state.evaluate(Self.input(70)) == .none)
    }

    @Test func visibleWhenStartingAtZeroInsideSegment() {
        var state = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 0, 45)))
        #expect(state.evaluate(Self.input(0)) == .skip(kind: .intro, target: 45))
    }

    @Test func visibleAfterJumpInsideAndOnResume() {
        var state = Self.introState()
        #expect(state.evaluate(Self.input(500)) == .none)
        #expect(state.evaluate(Self.input(40)) == .skip(kind: .intro, target: 70))
    }

    @Test func nonFinitePositionOffersNothing() {
        var state = Self.introState()
        #expect(state.evaluate(Self.input(.nan)) == .none)
        #expect(state.evaluate(Self.input(.infinity)) == .none)
    }

    // MARK: Plausibilität Intro/Rückblick

    @Test func introLengthBounds() {
        var tooShort = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 10, 14.9)))
        #expect(tooShort.evaluate(Self.input(10)) == .none)
        var minimal = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 10, 15)))
        #expect(minimal.evaluate(Self.input(10)) == .skip(kind: .intro, target: 15))
        var maximal = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 0, 600)))
        #expect(maximal.evaluate(Self.input(0)) == .skip(kind: .intro, target: 600))
        var tooLong = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 0, 600.1)))
        #expect(tooLong.evaluate(Self.input(0)) == .none)
    }

    @Test func recapIsOfferedLikeIntro() {
        var state = SkipOfferState(segments: EpisodeSegments(recap: Self.seg(.recap, 0, 60)))
        #expect(state.evaluate(Self.input(5)) == .skip(kind: .recap, target: 60))
    }

    @Test func introAllowedWithUnknownDuration() {
        var state = Self.introState()
        #expect(state.evaluate(Self.input(20, duration: nil)) == .skip(kind: .intro, target: 70))
        #expect(state.evaluate(Self.input(20, duration: 0)) == .skip(kind: .intro, target: 70))
    }

    @Test func introMustStartInFirstHalfWhenDurationKnown() {
        var state = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 1_400, 1_460)))
        #expect(state.evaluate(Self.input(1_410, duration: 2_700)) == .none)
        #expect(state.evaluate(Self.input(1_410, duration: nil)) == .skip(kind: .intro, target: 1_460))
    }

    @Test func introTargetMustStayBelowNinetyPercent() {
        // 90 % von 100 s = 90 s; end = 90 ist nicht mehr „darunter“.
        var rejected = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 10, 90)))
        #expect(rejected.evaluate(Self.input(20, duration: 100)) == .none)
        var accepted = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 10, 89)))
        #expect(accepted.evaluate(Self.input(20, duration: 100)) == .skip(kind: .intro, target: 89))
    }

    @Test func durationKnownLateIsReevaluatedEveryTick() {
        var state = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 10, 95)))
        #expect(state.evaluate(Self.input(20, duration: nil)) == .skip(kind: .intro, target: 95))
        // Dauer 100 s wird bekannt: Ziel 95 ≥ 90 % → verwerfen.
        #expect(state.evaluate(Self.input(21, duration: 100)) == .none)
        #expect(state.evaluate(Self.input(22, duration: 1_000)) == .skip(kind: .intro, target: 95))
    }

    // MARK: Abspann

    @Test func outroNeedsKnownDurationAndNextEpisode() {
        let segments = EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700))
        var state = SkipOfferState(segments: segments)
        #expect(state.evaluate(Self.input(2_550, duration: nil)) == .none)
        #expect(state.evaluate(Self.input(2_550, next: false)) == .none)
        #expect(state.evaluate(Self.input(2_550, autoplay: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    @Test func outroMustStartInSecondHalfAndEndWithinTolerance() {
        var early = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 1_000, 2_700)))
        #expect(early.evaluate(Self.input(1_500, autoplay: false)) == .none)
        var tolerated = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_710)))
        #expect(tolerated.evaluate(Self.input(2_550, autoplay: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        var beyond = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_710.1)))
        #expect(beyond.evaluate(Self.input(2_550, autoplay: false)) == .none)
    }

    @Test func outroNeverOffersASkip() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        let offer = state.evaluate(Self.input(2_550))
        guard case .nextEpisode = offer else {
            Issue.record("erwartet nextEpisode, bekam \(offer)")
            return
        }
    }

    @Test func outroWindowEndsThreeSecondsBeforeEnd() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_696.9, autoplay: false)) != .none)
        #expect(state.evaluate(Self.input(2_697, autoplay: false)) == .none)
    }

    // MARK: Sperre nach Überspringen

    @Test func lockedUntilOutsideObservedAndLanded() {
        var state = Self.introState()
        #expect(state.evaluate(Self.input(20)) == .skip(kind: .intro, target: 70))
        state.didSkip(.intro)
        // Engine wartet noch, Position noch alt: gesperrt.
        #expect(state.evaluate(Self.input(20, awaiting: true)) == .none)
        // Position außerhalb, aber Landung noch nicht bestätigt: Sperre bleibt.
        #expect(state.evaluate(Self.input(70, awaiting: true)) == .none)
        // Landung bestätigt: Sperre gelöst; Rückspringen ins Intro bietet es wieder an.
        #expect(state.evaluate(Self.input(70)) == .none)
        #expect(state.evaluate(Self.input(30)) == .skip(kind: .intro, target: 70))
    }

    @Test func lockHoldsWhileLandedButNeverObservedOutside() {
        var state = Self.introState()
        state.didSkip(.intro)
        for _ in 0..<5 {
            #expect(state.evaluate(Self.input(20)) == .none)
        }
    }

    @Test func lockReleasesAfterMaximumTicksWhenSeekNeverLands() {
        var state = Self.introState()
        state.didSkip(.intro)
        for _ in 0..<(SkipSegmentPolicy.maximumLockTicks - 1) {
            #expect(state.evaluate(Self.input(20, awaiting: true)) == .none)
        }
        // Der zehnte Takt löst die Sperre; schon dieser Takt zeigt das Angebot wieder.
        #expect(state.evaluate(Self.input(20, awaiting: true)) == .skip(kind: .intro, target: 70))
    }

    @Test func lockOfOneKindDoesNotBlockOthers() {
        var state = SkipOfferState(segments: EpisodeSegments(
            intro: Self.seg(.intro, 60, 120), recap: Self.seg(.recap, 0, 50)
        ))
        state.didSkip(.recap)
        #expect(state.evaluate(Self.input(10)) == .none)
        #expect(state.evaluate(Self.input(80)) == .skip(kind: .intro, target: 120))
    }

    // MARK: Überlappung

    @Test func earlierStartWinsOnOverlap() {
        var state = SkipOfferState(segments: EpisodeSegments(
            intro: Self.seg(.intro, 30, 100), recap: Self.seg(.recap, 0, 60)
        ))
        #expect(state.evaluate(Self.input(40)) == .skip(kind: .recap, target: 60))
        // Hinter dem Ende des früheren gilt der spätere, sein Ziel bleibt unverändert.
        #expect(state.evaluate(Self.input(61)) == .skip(kind: .intro, target: 100))
    }

    @Test func adjacentSegmentsAreNotMerged() {
        var state = SkipOfferState(segments: EpisodeSegments(
            intro: Self.seg(.intro, 60, 120), recap: Self.seg(.recap, 0, 60)
        ))
        #expect(state.evaluate(Self.input(10)) == .skip(kind: .recap, target: 60))
        #expect(state.evaluate(Self.input(59)) == .none)
        #expect(state.evaluate(Self.input(60)) == .skip(kind: .intro, target: 120))
    }

    // MARK: Szene nach dem Abspann

    @Test func sceneDetectedWhenOutroEndsMoreThanThirtySecondsBeforeDuration() {
        var scene = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_400, 2_669)))
        #expect(scene.evaluate(Self.input(2_450)) == .nextEpisode(countdown: false, postCreditsScene: true))
        var boundary = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_400, 2_670)))
        #expect(boundary.evaluate(Self.input(2_450)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    // MARK: Zählung

    @Test func countdownRequiresAllConditions() {
        let segments = EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700))
        var noAutoplay = SkipOfferState(segments: segments)
        #expect(noAutoplay.evaluate(Self.input(2_550, autoplay: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        var paused = SkipOfferState(segments: segments)
        #expect(paused.evaluate(Self.input(2_550, playing: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        var tooLate = SkipOfferState(segments: segments)
        #expect(tooLate.evaluate(Self.input(2_686)) == .nextEpisode(countdown: false, postCreditsScene: false))
        var ok = SkipOfferState(segments: segments)
        #expect(ok.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    @Test func countdownBoundaryIsFifteenSecondsRemaining() {
        let segments = EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700))
        var exactly = SkipOfferState(segments: segments)
        #expect(exactly.evaluate(Self.input(2_685)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    @Test func countdownStaysRunningInOutroAndStartsAtMostOnce() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.hasStartedCountdown)
        // Zustand, kein Impuls: der nächste Takt meldet die laufende Zählung weiter.
        #expect(state.evaluate(Self.input(2_551)) == .nextEpisode(countdown: true, postCreditsScene: false))
        // Pause hält die Zählung im Zustand (Restsekunden hält der Knopf an).
        #expect(state.evaluate(Self.input(2_552, playing: false)) == .nextEpisode(countdown: true, postCreditsScene: false))
        // Rücksprung beendet sie; beim Wiedereintritt kommt sie nicht erneut.
        #expect(state.evaluate(Self.input(100)) == .none)
        #expect(!state.isCountdownRunning)
        #expect(state.evaluate(Self.input(2_560)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    @Test func turningAutoplayOffStopsARunningCountdown() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.evaluate(Self.input(2_551, autoplay: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(state.evaluate(Self.input(2_552)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    @Test func pausedTickDoesNotConsumeTheOneShot() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550, playing: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    // MARK: Abbrechen

    @Test func cancelKeepsButtonButNeverCountsAgain() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(!state.suppressesEndOfEpisodeAutoplay)
        state.didCancelCountdown()
        state.didCancelCountdown()
        #expect(state.suppressesEndOfEpisodeAutoplay)
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    @Test func cancelIsKeptWhenSegmentsAreReplaced() {
        var state = SkipOfferState(segments: EpisodeSegments())
        state.didCancelCountdown()
        state.replaceSegments(EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.suppressesEndOfEpisodeAutoplay)
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    // MARK: Ohne nächste Folge, späte Abschnitte

    @Test func noOutroOfferWithoutNextEpisodeButIntroStillWorks() {
        var state = SkipOfferState(segments: EpisodeSegments(
            intro: Self.seg(.intro, 10, 70), outro: Self.seg(.outro, 2_500, 2_700)
        ))
        #expect(state.evaluate(Self.input(20, next: false)) == .skip(kind: .intro, target: 70))
        #expect(state.evaluate(Self.input(2_550, next: false)) == .none)
    }

    @Test func segmentsArrivingLateAreOfferedImmediately() {
        var state = SkipOfferState(segments: EpisodeSegments())
        #expect(state.evaluate(Self.input(20)) == .none)
        state.replaceSegments(EpisodeSegments(intro: Self.seg(.intro, 10, 70)))
        #expect(state.evaluate(Self.input(21)) == .skip(kind: .intro, target: 70))
    }
}

// MARK: - Durchgehende Beispiele

extension SkipOfferStateTests {

    @Test func walkthroughEpisodeWithSceneAfterCredits() {
        // 45-min-Folge, Abspann 2 500–2 560, danach Szene bis 2 700.
        var state = SkipOfferState(segments: EpisodeSegments(
            intro: Self.seg(.intro, 30, 90), outro: Self.seg(.outro, 2_500, 2_560)
        ))
        #expect(state.evaluate(Self.input(31)) == .skip(kind: .intro, target: 90))
        state.didSkip(.intro)
        #expect(state.evaluate(Self.input(31, awaiting: true)) == .none)
        #expect(state.evaluate(Self.input(90)) == .none)
        #expect(state.evaluate(Self.input(1_000)) == .none)
        // Im Abspann: nur der Knopf, keine Zählung — auch mit Autoplay.
        #expect(state.evaluate(Self.input(2_510)) == .nextEpisode(countdown: false, postCreditsScene: true))
        #expect(state.evaluate(Self.input(2_557)) == .none)
        #expect(!state.hasStartedCountdown)
        #expect(!state.suppressesEndOfEpisodeAutoplay)
    }

    @Test func walkthroughCancelCountdownThenPlayToTheEnd() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_500)) == .nextEpisode(countdown: true, postCreditsScene: false))
        state.didCancelCountdown()
        // Die Folge läuft weiter, der Knopf bleibt, die Zählung kehrt nie zurück.
        for second in stride(from: 2_501.0, to: 2_697.0, by: 1) {
            #expect(state.evaluate(Self.input(second)) == .nextEpisode(countdown: false, postCreditsScene: false))
        }
        #expect(state.evaluate(Self.input(2_699)) == .none)
        #expect(state.evaluate(Self.input(2_700)) == .none)
        // Die Sitzung unterdrückt deshalb die heutige Ende-Zählung.
        #expect(state.suppressesEndOfEpisodeAutoplay)
    }
}

// MARK: - Bestätigte Position und Zählfenster

/// Fehlerklasse: Zustand, der nur durch eine Position gewonnen wird, darf nur aus einer bestätigten
/// Probe (endlich, keine ausstehende Sprunglandung) entstehen. Aufgezählte Wege: Freigabe der
/// Sperre (`updateLocks`), Start der einmaligen Zählung (`outroOffer`). Ungültige Proben rechnen
/// mit der letzten gültigen Position als unbestätigte Probe gegen alle aktuellen Eingaben.
extension SkipOfferStateTests {
    @Test func provisionalOutsideSampleDoesNotReleaseLock() {
        var state = Self.introState()
        #expect(state.evaluate(Self.input(20)) == .skip(kind: .intro, target: 70))
        state.didSkip(.intro)
        // VLC meldet schon das Ziel, die Landung steht aber aus …
        #expect(state.evaluate(Self.input(70, awaiting: true)) == .none)
        // … und misslingt: die Anzeige fällt auf die alte Position zurück. Sperre hält.
        #expect(state.evaluate(Self.input(20)) == .none)
        #expect(state.evaluate(Self.input(21)) == .none)
        // Erst eine bestätigte Außenprobe löst die Sperre.
        #expect(state.evaluate(Self.input(75)) == .none)
        #expect(state.evaluate(Self.input(30)) == .skip(kind: .intro, target: 70))
    }

    @Test func provisionalOutroSampleDoesNotConsumeCountdown() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        // Vorläufiges Sprungziel im Abspann: Knopf ja, Zählung nein, Startrecht bleibt.
        #expect(state.evaluate(Self.input(2_550, awaiting: true)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(!state.hasStartedCountdown)
        // Sprung misslingt, die Folge läuft weiter.
        #expect(state.evaluate(Self.input(1_000)) == .none)
        // Späterer echter Eintritt startet die Zählung genau einmal.
        #expect(state.evaluate(Self.input(2_520)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.evaluate(Self.input(2_521)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    @Test func countdownNeedsRoomInTheButtonWindow() {
        // Abspann endet genau 30 s vor Schluss: keine Szene, Abspann gilt bis zum Ende.
        let segments = EpisodeSegments(outro: Self.seg(.outro, 2_600, 2_670))
        var late = SkipOfferState(segments: segments)
        // Einstieg eine Sekunde vor Ende des Sichtfensters: nur der Knopf, Startrecht bleibt.
        #expect(late.evaluate(Self.input(2_666)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(!late.hasStartedCountdown)
        // Grenze: genau so viel Fenster wie die Zählung lang ist.
        var exact = SkipOfferState(segments: segments)
        let lastStart = 2_670 - SkipSegmentPolicy.visibleLeadOut - SkipSegmentPolicy.countdownLength
        #expect(exact.evaluate(Self.input(lastStart)) == .nextEpisode(countdown: true, postCreditsScene: false))
        var tooLate = SkipOfferState(segments: segments)
        #expect(tooLate.evaluate(Self.input(lastStart + 1)) == .nextEpisode(countdown: false, postCreditsScene: false))
        // Früher Eintritt startet normal.
        var early = SkipOfferState(segments: segments)
        #expect(early.evaluate(Self.input(2_600)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    @Test func invalidSampleKeepsRunningCountdownWhileItsBasisHolds() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.evaluate(Self.input(.nan)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.isCountdownRunning)
        #expect(state.evaluate(Self.input(2_552)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    @Test func invalidSampleBeforeAnyValidPositionOffersNothing() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(.nan)) == .none)
        #expect(!state.isCountdownRunning)
    }

    @Test func invalidSampleStillHonoursAutoplayOff() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.evaluate(Self.input(.nan, autoplay: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(!state.isCountdownRunning)
    }

    @Test func invalidSampleStillHonoursMissingNextEpisode() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.evaluate(Self.input(.nan, next: false)) == .none)
        #expect(!state.isCountdownRunning)
    }

    @Test func invalidSampleRechecksPlausibilityAgainstNewDuration() {
        // Ziel 95 s war bei unbekannter Dauer erlaubt; mit Dauer 100 s verletzt es A3 (< 90 %).
        var state = SkipOfferState(segments: EpisodeSegments(intro: Self.seg(.intro, 30, 95)))
        #expect(state.evaluate(Self.input(50, duration: nil)) == .skip(kind: .intro, target: 95))
        #expect(state.evaluate(Self.input(.nan, duration: 100)) == .none)
    }

    @Test func invalidSampleDoesNotStartCountdown() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550, playing: false)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(state.evaluate(Self.input(.nan)) == .nextEpisode(countdown: false, postCreditsScene: false))
        #expect(!state.hasStartedCountdown)
        #expect(state.evaluate(Self.input(2_551)) == .nextEpisode(countdown: true, postCreditsScene: false))
    }

    @Test func invalidSampleAfterUserActionDoesNotResurrectOffer() {
        var intro = Self.introState()
        #expect(intro.evaluate(Self.input(20)) == .skip(kind: .intro, target: 70))
        intro.didSkip(.intro)
        #expect(intro.evaluate(Self.input(.nan)) == .none)

        var outro = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(outro.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        outro.didCancelCountdown()
        #expect(outro.evaluate(Self.input(.infinity)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    @Test func compatibleSegmentReplacementKeepsRunningCountdown() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        // Nur die Meldezahl ändert sich: kein Ausblenden, kein Neustart.
        state.replaceSegments(EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700), outroSubmissionCount: 3))
        #expect(state.evaluate(Self.input(.nan)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.evaluate(Self.input(2_552)) == .nextEpisode(countdown: true, postCreditsScene: false))
        #expect(state.isCountdownRunning)
    }

    @Test func incompatibleSegmentReplacementEndsCountdownForGood() {
        var state = SkipOfferState(segments: EpisodeSegments(outro: Self.seg(.outro, 2_500, 2_700)))
        #expect(state.evaluate(Self.input(2_550)) == .nextEpisode(countdown: true, postCreditsScene: false))
        // Neue Marken: Abspann beginnt erst später — die Grundlage der Zählung entfällt.
        state.replaceSegments(EpisodeSegments(outro: Self.seg(.outro, 2_600, 2_700)))
        #expect(state.evaluate(Self.input(2_551)) == .none)
        #expect(!state.isCountdownRunning)
        #expect(state.evaluate(Self.input(2_610)) == .nextEpisode(countdown: false, postCreditsScene: false))
    }

    @Test func invalidSamplesStillCountTowardsLockFallback() {
        var state = Self.introState()
        state.didSkip(.intro)
        for _ in 0..<(SkipSegmentPolicy.maximumLockTicks - 1) {
            #expect(state.evaluate(Self.input(.nan)) == .none)
        }
        // Zehnter Takt (wieder gültig, Landung weiter offen) — Rückfall greift.
        #expect(state.evaluate(Self.input(20, awaiting: true)) == .skip(kind: .intro, target: 70))
    }
}
