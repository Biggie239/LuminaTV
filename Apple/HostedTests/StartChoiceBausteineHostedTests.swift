import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die Welt der Seite: das Angebot von jetzt, die gerufenen Antworten und Starts.
@MainActor @Observable final class StartChoiceWorld {
    struct Answered: Equatable {
        let policy: PlaybackResumePolicy
        let held: EpisodeStartOffer?
    }

    var offer: EpisodeStartOffer?
    @ObservationIgnored var answered: [Answered] = []
    @ObservationIgnored var played: [PlaybackResumePolicy] = []

    init(_ offer: EpisodeStartOffer?) { self.offer = offer }

    var binding: StartChoiceBinding {
        StartChoiceBinding(
            now: { [unowned self] in self.offer },
            answer: { [unowned self] policy, held in self.answered.append(Answered(policy: policy, held: held)) }
        )
    }
}

/// B-908 P5d-3a (Plan §29.29.4, ES-D8, N1; F11): die zwei App-Bausteine der Startwahl auf iPhone und iPad, am echten Baustein in
/// einem Fenster der Szene der App. Geprüft wird über die Wege der Prüfnaht (Tipp, Antwort-Weg, Schließbefehl der Darstellung)
/// und an einigen Stellen über den Dialog, den UIKit dabei wirklich zeigt; die Plattform-Reihenfolge von Schließen und
/// Antwort wird nicht beobachtet, sondern in beiden Reihenfolgen vorgegeben.
///
/// - **Basis (ES-D8):** Ohne Bindung antworten sie wie heute — auch der Film-Weg `onPlayOffered` mit festgehaltenem Angebot.
/// - **Mit Bindung** (nur Tests; kein Aufrufer übergibt eine): Antwort mit dem Festgehaltenen, Schließen bei geändertem
///   Angebot, verspätete Antworten verworfen, reiner Zielwechsel vor dem `onChange` (N1).
///
/// Der Apple-TV-Baustein `TVSeriesEpisodeRow` läuft nicht im iOS-gehosteten Ziel; sein Code ist Zeile für Zeile der der
/// iOS-Zeile (Nachweis: tvOS-Build, Diff-Beleg).
@Suite @MainActor struct StartChoiceBausteineHostedTests {
    typealias World = StartChoiceWorld
    typealias Answered = StartChoiceWorld.Answered

    enum Kind: CaseIterable { case button, row }

    private let stampSource = UUID(uuidString: "00000000-0000-0000-0000-0000000000B1")!

    private func offer(_ episode: String = "e3", visit: Int = 1, standRun: Int? = nil) -> EpisodeStartOffer {
        EpisodeStartOffer(
            episodeID: episode, visit: visit,
            stand: standRun.map {
                EpisodeStandIdentity(
                    stamp: TitleEpisodeStamp(
                        deck: TitleDeckStamp(entry: .series(sourceID: stampSource, streamID: "s"), revision: 0, catalogEpoch: 0),
                        listEpoch: 0, hiddenGroups: [], loadRun: 1
                    ),
                    standRun: $0, visit: visit
                )
            }
        )
    }

    private func presentation(_ id: String = "e3") -> SeriesEpisodePresentation {
        SeriesEpisodePresentation(
            episode: SeriesEpisodeProgressResolver.Episode(
                streamID: id, seasonLabel: "Staffel 1", seasonNumber: 1, episodeLabel: "Folge 3", episodeNumber: 3
            ),
            title: "Die Rückkehr", imageURL: nil, durationText: "42 Min.", plot: nil,
            isFinished: false, progressFraction: 0.4, remainingText: "noch 25 Min.", isLatest: false
        )
    }

    private func place(_ kind: Kind) -> StartChoicePlace { kind == .button ? .playButton : .row("e3") }

    /// Hängt den Baustein in ein Fenster der Szene der App (nur so präsentiert UIKit den Dialog wirklich).
    private func host<Content: View>(
        _ probe: StartChoiceProbe, @ViewBuilder _ content: () -> Content
    ) throws -> UIWindow {
        let size = CGSize(width: 393, height: 500)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window.windowScene = try #require(scene, "verlangt eine UIWindowScene der App")
        window.rootViewController = UIHostingController(
            rootView: content().environment(\.startChoiceProbe, probe).frame(width: size.width, height: size.height)
        )
        window.makeKeyAndVisible()
        window.rootViewController?.view.layoutIfNeeded()
        return window
    }

    private func button(_ world: World, requiresChoice: Bool = true, bound: Bool) -> DetailPlayButton {
        DetailPlayButton(
            title: "Fortsetzen · noch 25 Min.", accessibilityLabel: "Folge 3 fortsetzen, noch 25 Minuten",
            hint: "Startet die Wiedergabe", isEnabled: true, requiresStartChoice: requiresChoice,
            controls: DetailStageMetrics(arrangement: .scene, windowWidth: 393).controls,
            onPlay: { world.played.append($0) },
            startChoice: bound ? world.binding : nil
        )
    }

    private func row(_ world: World, requiresChoice: Bool = true, bound: Bool) -> SeriesEpisodeRow {
        SeriesEpisodeRow(
            item: presentation(), artworkSize: CGSize(width: 120, height: 68), isExpanded: false,
            requiresStartChoice: requiresChoice, onPlay: { world.played.append($0) }, onToggleDescription: {},
            startChoice: bound ? world.binding : nil
        )
    }

    private func build(_ kind: Kind, _ world: World, bound: Bool, probe: StartChoiceProbe) throws -> UIWindow {
        switch kind {
        case .button: try host(probe) { button(world, bound: bound) }
        case .row: try host(probe) { row(world, bound: bound) }
        }
    }

    private func settle(until condition: (() -> Bool)? = nil) async {
        for _ in 0..<(condition == nil ? 12 : 60) {
            try? await Task.sleep(for: .milliseconds(50))
            await Task.yield()
            if let condition, condition() { return }
        }
    }

    private func nativeDialog(_ window: UIWindow) -> UIAlertController? {
        var presented = window.rootViewController?.presentedViewController
        while let controller = presented {
            if let alert = controller as? UIAlertController, !alert.isBeingDismissed { return alert }
            presented = controller.presentedViewController
        }
        return nil
    }

    private func frame(_ probe: StartChoiceProbe, _ kind: Kind) throws -> StartChoiceProbe.Frame {
        try #require(probe.latest[place(kind)], "der Baustein hat sich gemeldet")
    }

    // MARK: - ES-D8: ohne Bindung wie heute

    /// Je Startart eine eigene Öffnung: öffnen, genau eine Antwort, genau ein Aufruf.
    @Test(arguments: Kind.allCases, [PlaybackResumePolicy.automatic, .fromStart])
    func esD8WithoutBindingEachOpeningCallsOnPlayExactlyOnceWithItsPolicy(kind: Kind, policy: PlaybackResumePolicy) async throws {
        let world = World(nil)
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: false, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { (try? frame(probe, kind).isOpen()) == true }
        #expect(try frame(probe, kind).isOpen(), "der Tipp öffnet bei requiresStartChoice")
        await settle { nativeDialog(window) != nil }
        #expect(nativeDialog(window) != nil, "und UIKit zeigt den Dialog")
        try frame(probe, kind).answer(policy)
        #expect(world.played == [policy], "genau ein Aufruf mit der Startart dieser Öffnung")
        #expect(world.answered.isEmpty)
    }

    @Test(arguments: Kind.allCases)
    func esD8WithoutBindingAndWithoutResumePointTheTapStartsDirectly(kind: Kind) async throws {
        let world = World(nil)
        let probe = StartChoiceProbe()
        let window = try host(probe) {
            Group {
                if kind == .button { button(world, requiresChoice: false, bound: false) } else { row(world, requiresChoice: false, bound: false) }
            }
        }
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        #expect(world.played == [.automatic])
        #expect(try !frame(probe, kind).isOpen())
    }

    /// Der Film-Weg: Der Dialog hält das Angebot beim Öffnen fest (`offerNow`) und antwortet mit ihm (`onPlayOffered`),
    /// auch wenn der Stand sich danach ändert — der bestehende Pfad aus `MovieDetailScreen`, nicht nur `onPlay`.
    @Test func esD8TheFilmPathAnswersThroughOnPlayOfferedWithTheHeldOffer() async throws {
        let world = World(nil)
        let probe = StartChoiceProbe()
        let stamp = TitleDeckStamp(entry: .film(sourceID: stampSource, streamID: "f"), revision: 0, catalogEpoch: 0)
        var current = DetailStartOffer(visit: 1, stamp: stamp, standRun: 1)
        var received: [(PlaybackResumePolicy, DetailStartOffer?)] = []
        let window = try host(probe) {
            DetailPlayButton(
                title: "Fortsetzen", hint: "Startet die Wiedergabe", isEnabled: true, requiresStartChoice: true,
                controls: DetailStageMetrics(arrangement: .scene, windowWidth: 393).controls,
                onPlay: { world.played.append($0) },
                offerNow: { current },
                onPlayOffered: { received.append(($0, $1)) }
            )
        }
        defer { window.isHidden = true }
        await settle { probe.latest[.playButton] != nil }
        let opened = current
        try frame(probe, .button).tap()
        current = DetailStartOffer(visit: 1, stamp: stamp, standRun: 2) // der Stand ändert sich bei offenem Dialog
        try frame(probe, .button).answer(.automatic)
        try frame(probe, .button).tap()
        try frame(probe, .button).answer(.fromStart)
        #expect(received.map(\.0) == [.automatic, .fromStart])
        #expect(received.first?.1 == opened, "das beim Öffnen festgehaltene Angebot, nicht das von jetzt")
        #expect(received.last?.1 == current, "ein neuer Dialog hält den neuen Stand fest")
        #expect(world.played.isEmpty, "onPlay wird auf diesem Weg nicht gerufen")
    }

    // MARK: - Mit Bindung

    @Test(arguments: Kind.allCases)
    func bindingAnswerCarriesThePolicyAndTheHeldOfferAndDoesNotCallOnPlay(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { (try? frame(probe, kind).isOpen()) == true }
        #expect(try frame(probe, kind).isOpen())
        try frame(probe, kind).answer(.fromStart)
        #expect(world.answered == [.init(policy: .fromStart, held: offer(standRun: 1))])
        #expect(world.played.isEmpty)
        try frame(probe, kind).answer(.automatic)
        #expect(world.answered.count == 1, "genau einmal")
    }

    @Test(arguments: Kind.allCases)
    func bindingChangedOfferClosesTheNativeDialogAndDropsLateAnswers(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { nativeDialog(window) != nil }
        #expect(nativeDialog(window) != nil, "der Dialog steht")
        let oldAnswer = try frame(probe, kind).answer
        world.offer = offer(standRun: 2) // Entwertung bei offenem Dialog
        await settle { (try? frame(probe, kind).isOpen()) == false }
        #expect(try !frame(probe, kind).isOpen(), "das Angebot änderte sich: der Dialog schließt")
        await settle { nativeDialog(window) == nil }
        #expect(nativeDialog(window) == nil, "auch der von UIKit gezeigte Dialog ist weg")
        oldAnswer(.automatic)
        oldAnswer(.fromStart)
        #expect(world.answered.isEmpty && world.played.isEmpty, "verspätete Antworten starten nichts")
    }

    /// N1: Wechselt nur das Ziel des Knopfes (andere Folge, gleicher Besuch, keine Überlagerung), und die Antwort kommt vor
    /// dem `onChange`, gilt sie nicht — weder für die alte noch für die neue Folge.
    @Test(arguments: Kind.allCases)
    func n1AnswerBeforeOnChangeAfterATargetChangeStartsNothing(kind: Kind) async throws {
        let world = World(offer("e3"))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { (try? frame(probe, kind).isOpen()) == true }
        let answer = try frame(probe, kind).answer
        world.offer = offer("e1") // Ziel gewechselt; das Zeichnen (und damit onChange) lief noch nicht
        answer(.automatic)
        #expect(world.answered.isEmpty && world.played.isEmpty, "die Antwort vor onChange ist verworfen")
    }

    @Test(arguments: Kind.allCases)
    func bindingSameOfferKeepsTheDialogOpen(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { nativeDialog(window) != nil }
        world.offer = offer(standRun: 1) // gleiche Werte, neue Zuweisung
        await settle()
        #expect(try frame(probe, kind).isOpen() && nativeDialog(window) != nil)
        try frame(probe, kind).answer(.automatic)
        #expect(world.answered.count == 1)
    }

    @Test(arguments: Kind.allCases)
    func bindingWithoutAnOfferNeitherOpensNorStarts(kind: Kind) async throws {
        let world = World(nil)
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle()
        #expect(try !frame(probe, kind).isOpen() && nativeDialog(window) == nil)
        #expect(world.played.isEmpty && world.answered.isEmpty)
    }

    @Test(arguments: Kind.allCases)
    func bindingWithoutResumePointStartsDirectlyWithAutomatic(kind: Kind) async throws {
        let world = World(offer())
        let probe = StartChoiceProbe()
        let window = try host(probe) {
            Group {
                if kind == .button { button(world, requiresChoice: false, bound: true) } else { row(world, requiresChoice: false, bound: true) }
            }
        }
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        #expect(world.played == [.automatic] && world.answered.isEmpty)
    }
}

/// VoiceOver-Ansagen (F11).
extension StartChoiceBausteineHostedTests {
    // MARK: - VoiceOver (F11)

    @Test func rowAnnouncementIsTheStaticFunctionOfThePresentationWithUnchangedText() async throws {
        let item = presentation()
        let expected = "Folge 3, Die Rückkehr, 42 Min., noch 25 Min."
        #expect(SeriesEpisodeRow.accessibilityLabel(for: item) == expected)
        let world = World(nil)
        let probe = StartChoiceProbe()
        let window = try host(probe) { row(world, bound: false) }
        defer { window.isHidden = true }
        await settle { probe.latest[.row("e3")] != nil }
        #expect(probe.latest[.row("e3")]?.announcement == expected, "die gezeichnete Zeile sagt genau das an")
    }

    @Test func finishedRowAnnouncesWatchedAsText() {
        let finished = SeriesEpisodePresentation(
            episode: presentation().episode, title: "Die Rückkehr", imageURL: nil, durationText: "42 Min.", plot: nil,
            isFinished: true, progressFraction: nil, remainingText: nil, isLatest: false
        )
        #expect(SeriesEpisodeRow.accessibilityLabel(for: finished) == "Folge 3, Die Rückkehr, 42 Min., Gesehen")
    }

    @Test func buttonAnnouncementIsTheFullSentenceWithRemainingTime() async throws {
        let world = World(nil)
        let probe = StartChoiceProbe()
        let window = try host(probe) { button(world, bound: false) }
        defer { window.isHidden = true }
        await settle { probe.latest[.playButton] != nil }
        #expect(probe.latest[.playButton]?.announcement == "Folge 3 fortsetzen, noch 25 Minuten")
    }
}

/// Antworten und Tipps unter der Öffnung, mit der sie entstanden: je Baustein (Hauptknopf, Zeile).
extension StartChoiceBausteineHostedTests {
    /// Schließt den Dialog programmatisch und ruft **danach** den (privaten) UIKit-Handler der Aktion auf (KVC). Das ist keine
    /// echte Berührung: Es gibt die Reihenfolge „Schließen, dann Handler“ vor und prüft nur, was der Baustein daraus macht.
    private func press(_ title: String, in alert: UIAlertController) async throws {
        alert.dismiss(animated: false)
        let action = try #require(alert.actions.first { $0.title == title }, "Aktion „\(title)“ steht im Dialog")
        let handler = try #require(action.value(forKey: "handler"), "die Aktion trägt einen Handler")
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        unsafeBitCast(handler as AnyObject, to: Handler.self)(action)
    }

    private func isOpen(_ probe: StartChoiceProbe, _ kind: Kind) -> Bool { (try? frame(probe, kind).isOpen()) == true }

    /// (a) A öffnen, Antwort von A festhalten, abbrechen: Die alte Antwort startet nichts.
    @Test(arguments: Kind.allCases)
    func aAnAnswerOfACancelledOpeningStartsNothing(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { isOpen(probe, kind) }
        let oldAnswer = try frame(probe, kind).answer
        try frame(probe, kind).cancel()
        await settle { !isOpen(probe, kind) }
        #expect(!isOpen(probe, kind), "abgebrochen")
        oldAnswer(.automatic)
        oldAnswer(.fromStart)
        #expect(world.answered.isEmpty && world.played.isEmpty, "keine Antwort einer abgebrochenen Öffnung startet")
    }

    /// (a, Handler) Programmatisches Schließen und der Handler von „Abbrechen“ verwerfen die Öffnung ebenso.
    @Test(arguments: Kind.allCases)
    func aCancelHandlerAfterProgrammaticDismissDropsTheOpening(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { nativeDialog(window) != nil }
        let oldAnswer = try frame(probe, kind).answer
        try await press("Abbrechen", in: try #require(nativeDialog(window)))
        await settle { !isOpen(probe, kind) && nativeDialog(window) == nil }
        oldAnswer(.automatic)
        #expect(world.answered.isEmpty && world.played.isEmpty)
    }

    /// Der Handler von „Fortsetzen“ bzw. „Neu beginnen" nach programmatischem Schließen liefert genau eine Antwort mit der eigenen
    /// Startart. Die Gegenrichtung (erst Antwort, dann Schließbefehl) steht in `answerThenCloseCallsAnswerExactlyOnce`.
    @Test(arguments: Kind.allCases, ["Fortsetzen", "Neu beginnen"])
    func answerHandlerAfterProgrammaticDismissAnswersExactlyOnce(kind: Kind, title: String) async throws {
        let policy: PlaybackResumePolicy = title == "Fortsetzen" ? .automatic : .fromStart
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { nativeDialog(window) != nil }
        try await press(title, in: try #require(nativeDialog(window)))
        await settle { !isOpen(probe, kind) }
        await settle()
        #expect(world.answered == [.init(policy: policy, held: offer(standRun: 1))])
        #expect(world.played.isEmpty)
    }

    /// (b) A abbrechen, B mit gleichem Angebot öffnen: Die alte Antwort von A startet nicht und lässt B offen; die
    /// Antwort von B startet genau einmal mit ihrer eigenen Startart.
    @Test(arguments: Kind.allCases)
    func bAnOldAnswerNeverConsumesANewOpeningWithTheSameOffer(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { isOpen(probe, kind) }
        let oldAnswer = try frame(probe, kind).answer
        try frame(probe, kind).cancel()
        await settle { !isOpen(probe, kind) }
        try frame(probe, kind).tap() // Öffnung B, dasselbe Angebot
        await settle { isOpen(probe, kind) }
        #expect(isOpen(probe, kind), "B steht")
        oldAnswer(.automatic)
        #expect(world.answered.isEmpty && world.played.isEmpty, "die alte Antwort startet nicht")
        #expect(isOpen(probe, kind), "und B bleibt offen")
        try frame(probe, kind).answer(.fromStart)
        #expect(world.answered == [.init(policy: .fromStart, held: offer(standRun: 1))], "B startet einmal mit der eigenen Startart")
        try frame(probe, kind).answer(.fromStart)
        #expect(world.answered.count == 1 && world.played.isEmpty)
    }

    /// (c) Direkttipp (kein Resume-Punkt) bei fehlendem Angebot: weder `onPlay` noch `answer`.
    @Test(arguments: Kind.allCases)
    func cADirectTapWithoutAnOfferStartsNothing(kind: Kind) async throws {
        let world = World(offer())
        let probe = StartChoiceProbe()
        let window = try host(probe) {
            Group {
                if kind == .button { button(world, requiresChoice: false, bound: true) } else { row(world, requiresChoice: false, bound: true) }
            }
        }
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        world.offer = nil // das Angebot entfällt unmittelbar vor dem Tipp; das Zeichnen lief noch nicht
        try frame(probe, kind).tap()
        #expect(world.played.isEmpty && world.answered.isEmpty, "ohne Angebot kein Direktstart")
        world.offer = offer()
        try frame(probe, kind).tap()
        #expect(world.played == [.automatic], "mit gültigem Angebot bleibt der Direktstart")
    }

    // MARK: - Schließen an der Schreibstelle

    /// (d) `cancel()` und im selben Zug, ohne Neuzeichnen, die festgehaltene Antwort von A: kein Start.
    @Test(arguments: Kind.allCases)
    func dCancelFollowedByTheHeldAnswerInTheSameTurnStartsNothing(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { isOpen(probe, kind) }
        let frameA = try frame(probe, kind)
        frameA.cancel()          // der Schließbefehl der Darstellung …
        frameA.answer(.automatic) // … und sofort die Antwort von A, kein Zeichnen dazwischen
        frameA.answer(.fromStart)
        #expect(world.answered.isEmpty && world.played.isEmpty, "kein Start nach dem Schließen")
        #expect(!frameA.isOpen())
    }

    /// (e) Ein alter Schließbefehl von A, während B offen ist: B bleibt offen und antwortet genau einmal.
    @Test(arguments: Kind.allCases)
    func eAnOldCloseCommandOfAKeepsOpeningBOpenAndAnswerable(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { isOpen(probe, kind) }
        let oldCancel = try frame(probe, kind).cancel
        try frame(probe, kind).cancel()
        await settle { !isOpen(probe, kind) }
        try frame(probe, kind).tap() // Öffnung B, dasselbe Angebot
        await settle { isOpen(probe, kind) }
        oldCancel()
        oldCancel()
        await settle()
        #expect(isOpen(probe, kind), "B bleibt offen")
        try frame(probe, kind).answer(.fromStart)
        try frame(probe, kind).answer(.fromStart)
        #expect(world.answered == [.init(policy: .fromStart, held: offer(standRun: 1))], "B antwortet genau einmal")
        #expect(world.played.isEmpty)
    }

    /// Die Gegenrichtung zu (d): erst die gültige Antwort, danach der Schließbefehl derselben Öffnung — genau ein Aufruf.
    @Test(arguments: Kind.allCases)
    func answerThenCloseCallsAnswerExactlyOnce(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { isOpen(probe, kind) }
        let frameA = try frame(probe, kind)
        frameA.answer(.automatic)
        frameA.cancel() // das Schließsignal der Plattform nach der Aktion
        frameA.answer(.automatic)
        #expect(world.answered == [.init(policy: .automatic, held: offer(standRun: 1))], "genau ein Aufruf")
        #expect(!frameA.isOpen(), "die Antwort hat ihre Öffnung geschlossen")
    }

    /// Eine überholte Entwertung: Das Angebot wechselt und wechselt zurück, bevor gezeichnet wird; der Dialog bleibt offen.
    @Test(arguments: Kind.allCases)
    func anInvalidationThatHasAlreadyRevertedLeavesTheOpeningAlone(kind: Kind) async throws {
        let world = World(offer(standRun: 1))
        let probe = StartChoiceProbe()
        let window = try build(kind, world, bound: true, probe: probe)
        defer { window.isHidden = true }
        await settle { probe.latest[place(kind)] != nil }
        try frame(probe, kind).tap()
        await settle { isOpen(probe, kind) }
        world.offer = offer(standRun: 2)
        world.offer = offer(standRun: 1) // vor dem Zeichnen zurück: der Live-Stand gleicht dem Festgehaltenen
        await settle()
        #expect(isOpen(probe, kind), "der Live-Stand entscheidet, nicht der überholte Wechsel")
        try frame(probe, kind).answer(.automatic)
        #expect(world.answered.count == 1)
    }
}
#endif
