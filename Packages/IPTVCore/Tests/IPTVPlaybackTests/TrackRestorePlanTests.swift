import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-3: Spurwahl nach neuem Medium oder Neuansatz (Plan, Async-Tabelle „Spuren").
@Suite("Spur-Wiederherstellung")
struct TrackRestorePlanTests {
    private func step(
        _ plan: inout TrackRestorePlan, epoch: Int = 3, audio: [String] = [], subtitles: [String] = [],
        selectedAudio: TrackSelection = .unknown, selectedSubtitle: TrackSelection = .off
    ) -> [TrackRestorePlan.Action] {
        plan.step(
            epoch: epoch, availableAudio: audio, availableSubtitles: subtitles,
            selectedAudio: selectedAudio, selectedSubtitle: selectedSubtitle
        )
    }

    @Test("Die gewünschte Tonspur wird erst gesetzt, wenn ihre Kennung erscheint (TS: zweite Spur nach Playing)")
    func waitsForTheTrackToAppear() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .track("b"), subtitle: .unknown, epoch: 3)
        #expect(step(&plan, audio: []).isEmpty)
        #expect(step(&plan, audio: ["a"], selectedAudio: .track("a")).isEmpty)
        #expect(plan.isArmed)
        #expect(step(&plan, audio: ["a", "b"], selectedAudio: .track("a")) == [.selectAudio("b")])
        #expect(!plan.isArmed)
        // Erfolg beendet den Plan: Ein späteres Erscheinen derselben Spur setzt nichts mehr.
        #expect(step(&plan, audio: ["a", "b"], selectedAudio: .track("a")).isEmpty)
    }

    @Test("Steht die Wahl schon so, endet der Plan ohne Aktion")
    func alreadySelectedEndsWithoutAction() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .track("a"), subtitle: .unknown, epoch: 3)
        #expect(step(&plan, audio: ["a"], selectedAudio: .track("a")).isEmpty)
        #expect(!plan.isArmed)
    }

    @Test("Spur „0“ und „aus“ sind echte Wünsche, „unbekannt“ ist keiner (A5)")
    func zeroOffAndUnknown() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .track("0"), subtitle: .off, epoch: 3)
        #expect(step(&plan, audio: ["0"], selectedAudio: .track("1"), selectedSubtitle: .track("t")) == [.selectAudio("0"), .deselectSubtitles])
        var none = TrackRestorePlan()
        none.arm(audio: .unknown, subtitle: .unknown, epoch: 3)
        #expect(!none.isArmed)
        #expect(step(&none, audio: ["x"]).isEmpty)
    }

    @Test("Eine Untertitelspur wird erst gesetzt, wenn sie in der Liste steht")
    func subtitleWaitsToo() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .unknown, subtitle: .track("s2"), epoch: 3)
        #expect(step(&plan, subtitles: ["s1"]).isEmpty)
        #expect(step(&plan, subtitles: ["s1", "s2"], selectedSubtitle: .off) == [.selectSubtitle("s2")])
        #expect(!plan.isArmed)
    }

    @Test("Nutzerwahl beendet den Wunsch dieser Spurart, die andere bleibt")
    func userChoiceEndsOnlyItsKind() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .track("b"), subtitle: .track("s"), epoch: 3)
        plan.userChose(.audio)
        #expect(step(&plan, audio: ["a", "b"], subtitles: ["s"], selectedAudio: .track("a")) == [.selectSubtitle("s")])
        var other = TrackRestorePlan()
        other.arm(audio: .track("b"), subtitle: .unknown, epoch: 3)
        other.userChose(.audio)
        #expect(!other.isArmed)
        #expect(step(&other, audio: ["a", "b"], selectedAudio: .track("a")).isEmpty)
    }

    @Test("Anderer Lauf oder neues Medium: nichts wird gesetzt und der Plan endet")
    func staleEpochAndDisarm() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .track("b"), subtitle: .unknown, epoch: 3)
        #expect(step(&plan, epoch: 4, audio: ["a", "b"], selectedAudio: .track("a")).isEmpty)
        #expect(!plan.isArmed)
        var other = TrackRestorePlan()
        other.arm(audio: .track("b"), subtitle: .unknown, epoch: 3)
        other.disarm()
        #expect(step(&other, audio: ["a", "b"], selectedAudio: .track("a")).isEmpty)
    }

    @Test("Ein neuer Wunsch ersetzt den alten ganz, auch mit anderer Epoche")
    func rearmReplaces() {
        var plan = TrackRestorePlan()
        plan.arm(audio: .track("b"), subtitle: .track("s"), epoch: 3)
        plan.arm(audio: .track("c"), subtitle: .unknown, epoch: 5)
        #expect(step(&plan, epoch: 5, audio: ["b", "c"], subtitles: ["s"], selectedAudio: .track("b")) == [.selectAudio("c")])
    }
}
