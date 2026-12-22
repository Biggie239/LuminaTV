import Foundation
import Testing
import IPTVModels
import IPTVPlayback
@testable import IPTVPlayer_iOS

/// B-907 PR 4b: Apple TV mit AVKit zeigt „Überspringen“ und „Nächste Folge“ als Systemaktion, ohne Zählung. Hier
/// stehen die reinen Werte (Route, Liste, Leistenzustand, Besitz). Der Abgleich mit dem `AVPlayerViewController` gibt es
/// nur auf tvOS; ihn belegt das Fokusprotokoll im Simulator.
@Suite("Systemaktionen auf Apple TV (B-907 PR 4b)")
struct SkipOfferSystemActionsHostedTests {

    // MARK: - Route

    @Test("Route: nur Apple TV mit AVKit nimmt den Systemweg")
    func routeTable() {
        #expect(SkipOfferRoute.route(isTV: true, engineIsAVKit: true) == .systemActions)
        #expect(SkipOfferRoute.route(isTV: true, engineIsAVKit: false) == .capsule)
        #expect(SkipOfferRoute.route(isTV: false, engineIsAVKit: true) == .capsule)
        #expect(SkipOfferRoute.route(isTV: false, engineIsAVKit: false) == .capsule)
    }

    @Test("Zählung: der Systemweg bildet „mit Zählung“ auf „ohne“ ab, die Kapsel lässt sie")
    func routeMapsCountdown() {
        let counting = SkipOffer.nextEpisode(countdown: true, postCreditsScene: false)
        #expect(SkipOfferRoute.systemActions.presentation(for: counting) == .nextEpisode(countdown: false))
        #expect(SkipOfferRoute.capsule.presentation(for: counting) == .nextEpisode(countdown: true))
        // Mit Szene nach dem Abspann: dieselbe Abbildung.
        let withScene = SkipOffer.nextEpisode(countdown: true, postCreditsScene: true)
        #expect(SkipOfferRoute.systemActions.presentation(for: withScene) == .nextEpisode(countdown: false))
        // Intro bleibt unverändert, kein Angebot bleibt keins.
        let intro = SkipOffer.skip(kind: .intro, target: 70)
        #expect(SkipOfferRoute.systemActions.presentation(for: intro) == .skip(.intro))
        #expect(SkipOfferRoute.systemActions.presentation(for: .none) == nil)
    }

    // MARK: - Aktionsliste

    @Test("Liste: Intro und Rückblick sind „Überspringen“ mit dem Abschnitt im VoiceOver-Label")
    func listForSkip() {
        let intro = SkipOfferSystemActionList(ticket: 1, presentation: .skip(.intro))
        #expect(intro.actions == [SkipOfferSystemAction(role: .skip, title: .skip, spokenLabel: .skipIntro)])
        let recap = SkipOfferSystemActionList(ticket: 1, presentation: .skip(.recap))
        #expect(recap.actions == [SkipOfferSystemAction(role: .skip, title: .skip, spokenLabel: .skipRecap)])
    }

    @Test("Liste: Abspann ist „Nächste Folge“, mit und ohne Zählung dieselbe einzelne Aktion")
    func listForNextEpisode() {
        let plain = SkipOfferSystemActionList(ticket: 1, presentation: .nextEpisode(countdown: false))
        let counting = SkipOfferSystemActionList(ticket: 1, presentation: .nextEpisode(countdown: true))
        #expect(plain.actions == [SkipOfferSystemAction(role: .playNext, title: .nextEpisode, spokenLabel: .nextEpisode)])
        #expect(counting == plain)
        // Kein „Abbrechen“ auf dem Systemweg.
        #expect(!counting.actions.contains { $0.title == .cancel })
    }

    @Test("Gleichheit: gleiches Ticket und Angebot sind gleich, anderes Ticket oder Angebot nicht")
    func listEquality() {
        let base = SkipOfferSystemActionList(ticket: 1, presentation: .skip(.intro))
        #expect(base == SkipOfferSystemActionList(ticket: 1, presentation: .skip(.intro)))
        #expect(base != SkipOfferSystemActionList(ticket: 2, presentation: .skip(.intro)))
        #expect(base != SkipOfferSystemActionList(ticket: 1, presentation: .skip(.recap)))
        #expect(base != SkipOfferSystemActionList(ticket: 1, presentation: .nextEpisode(countdown: false)))
    }

    @Test("Titel und VoiceOver-Label stehen in beiden Sprachen")
    func titlesInBothLanguages() throws {
        let de = try Self.bundle("de")
        let en = try Self.bundle("en")
        let intro = SkipOfferSystemActionList(ticket: 1, presentation: .skip(.intro)).actions[0]
        #expect(intro.title.string(in: de) == "Überspringen")
        #expect(intro.spokenLabel.string(in: de) == "Intro überspringen")
        #expect(intro.title.string(in: en) == "Skip")
        let next = SkipOfferSystemActionList(ticket: 1, presentation: .nextEpisode(countdown: true)).actions[0]
        #expect(next.title.string(in: de) == "Nächste Folge")
        #expect(next.title.string(in: en) == "Next episode")
        #expect(next.spokenLabel.string(in: en) == "Next episode")
    }

    // MARK: - Ansage ohne Zählung

    @MainActor
    @Test("Systemweg: die Ansage kommt einmal, ohne „Startet in …“, und es gibt keinen Zählbestand")
    func systemPathAnnouncesWithoutCountdown() throws {
        let world = CountdownWorld()
        world.presentation = try #require(
            SkipOfferRoute.systemActions.presentation(for: .nextEpisode(countdown: true, postCreditsScene: false))
        )
        world.render()
        world.render()
        #expect(world.announcements == [.init(presentation: .nextEpisode(countdown: false), remaining: AutoplayCountdownState.defaultDuration)])
        let spoken = world.announcements[0].presentation.announcement(remaining: 10, in: try Self.bundle("de"))
        #expect(spoken == "Nächste Folge")
    }

    @MainActor
    @Test("Systemweg: unter der Systemleiste bleibt die Ansage still, nach dem Ausblenden kommt sie einmal")
    func systemPathAnnouncementWaitsForTheBar() throws {
        let world = CountdownWorld()
        world.presentation = .nextEpisode(countdown: false)
        world.reportedCovered = true
        world.storedCovered = true
        world.render()
        #expect(world.announcements.isEmpty)
        world.message(covered: false)
        world.message(covered: false)
        #expect(world.announcements.count == 1)
    }

    // MARK: - Systemleiste

    @Test("Leiste: unbekannt gilt als verdeckt")
    func barUnknownIsCovered() {
        #expect(SkipOfferTransportBar().coversOffer)
    }

    @Test("Leiste: „wird sichtbar“ verdeckt sofort, der Abschluss des Einblendens gibt nie frei")
    func barShowCovers() {
        var bar = SkipOfferTransportBar()
        let hide = bar.willTransition(toVisible: false)
        bar.didFinish(transition: hide, finished: true)
        #expect(!bar.coversOffer)
        let show = bar.willTransition(toVisible: true)
        #expect(bar.coversOffer)
        bar.didFinish(transition: show, finished: true)
        #expect(bar.coversOffer)
    }

    @Test("Leiste: „wird ausgeblendet“ gibt erst nach dem Abschluss frei")
    func barHideFreesOnlyAfterCompletion() {
        var bar = SkipOfferTransportBar()
        let hide = bar.willTransition(toVisible: false)
        #expect(bar.coversOffer)
        bar.didFinish(transition: hide, finished: true)
        #expect(!bar.coversOffer)
    }

    @Test("Leiste: ein verspäteter Abschluss einer überholten Überblendung bleibt wirkungslos")
    func barStaleCompletionIsIgnored() {
        var bar = SkipOfferTransportBar()
        let hide = bar.willTransition(toVisible: false)
        let show = bar.willTransition(toVisible: true)
        // Der alte Abschluss kommt nach dem neuen „wird sichtbar“ (Messung M1).
        bar.didFinish(transition: hide, finished: true)
        #expect(bar.coversOffer)
        bar.didFinish(transition: show, finished: true)
        #expect(bar.coversOffer)
        // Ausblenden, Einblenden, erneut Ausblenden: nur der Abschluss der neuesten gibt frei.
        let hide2 = bar.willTransition(toVisible: false)
        bar.didFinish(transition: show, finished: true)
        #expect(bar.coversOffer)
        bar.didFinish(transition: hide2, finished: true)
        #expect(!bar.coversOffer)
    }

    @Test("Leiste: nach dem Zurücksetzen (Bild-im-Bild) ist sie wieder verdeckt, ein Abschluss von vorher bleibt wirkungslos")
    func barResetToUnknownCoversAndIgnoresEarlierCompletion() {
        var bar = SkipOfferTransportBar()
        let hide = bar.willTransition(toVisible: false)
        bar.didFinish(transition: hide, finished: true)
        #expect(!bar.coversOffer)
        // Ins Bild-im-Bild und zurück, während eine Ausblendung von vorher noch nicht abgeschlossen ist.
        let pendingHide = bar.willTransition(toVisible: false)
        bar.resetToUnknown()
        #expect(bar.coversOffer)
        bar.didFinish(transition: pendingHide, finished: true)
        #expect(bar.coversOffer)
        // Frei erst wieder nach einer neuen, gemeldeten und abgeschlossenen Ausblendung.
        let freshHide = bar.willTransition(toVisible: false)
        bar.didFinish(transition: freshHide, finished: true)
        #expect(!bar.coversOffer)
    }

    @Test("Abdeckung: eine Regel für Stufe und live; die Wiedergabe spielt keine Rolle (wie bei der Kapsel)")
    func systemCoverageTable() {
        for bar in [false, true] {
            for pip in [false, true] {
                for surface in [false, true] {
                    let covered = SkipOfferSystemCoverage.isCovered(
                        barCovers: bar, isPiPActive: pip, surfaceCovers: surface
                    )
                    #expect(covered == (bar || pip || surface))
                }
            }
        }
    }

    @Test("Leiste: ein Abschluss mit finished == false gibt nicht frei")
    func barUnfinishedCompletionDoesNotFree() {
        var bar = SkipOfferTransportBar()
        let hide = bar.willTransition(toVisible: false)
        bar.didFinish(transition: hide, finished: false)
        #expect(bar.coversOffer)
    }

    @Test("Leiste: freigegeben und dann wieder eingeblendet ist verdeckt, ein zweiter Abschluss ändert nichts")
    func barReshowAfterFree() {
        var bar = SkipOfferTransportBar()
        let hide = bar.willTransition(toVisible: false)
        bar.didFinish(transition: hide, finished: true)
        _ = bar.willTransition(toVisible: true)
        #expect(bar.coversOffer)
        bar.didFinish(transition: hide, finished: true)
        #expect(bar.coversOffer)
    }

    // MARK: - Besitz und Bindung (K2)

    @Test("Besitz: aktive Bindung und eigener Controller erlauben, jedes andere nicht")
    func bindingTable() {
        var binding = SkipOfferSystemBinding()
        #expect(binding.allows(controllerOwned: true))
        // „Abschluss/Handler nach Übergabe“: Der Controller gehört dem Nachfolger.
        #expect(!binding.allows(controllerOwned: false))
        // „Abschluss/Handler nach Abbau“: Die Bindung ist invalidiert, auch wenn der Controller noch passt.
        binding.invalidate()
        #expect(!binding.allows(controllerOwned: true))
        #expect(!binding.allows(controllerOwned: false))
    }

    @Test("Besitz: eine einmal beendete Bindung wird nie wieder aktiv")
    func bindingStaysInvalid() {
        var binding = SkipOfferSystemBinding()
        binding.invalidate()
        binding.invalidate()
        #expect(!binding.isActive)
    }

    // MARK: - Hilfen

    private static func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }
}
