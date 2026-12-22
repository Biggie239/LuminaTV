import SwiftUI
import Testing
import UIKit
@testable import IPTVPlayer_iOS

/// B-898 R9-6: Verdrahtungstest. Rendert den **echten Modifier** (`playerHaptics`, wie er an `PlayerScreenContent`
/// hängt) samt der Meldung `PlayerControlsMetricsKey` in einem Fenster, ändert die Eingänge nacheinander und liest über
/// die DEBUG-Messnaht (`PlayerHapticsProbe`) alle Entscheidungen des Modifiers. Kein Feedback-Mock.
///
/// **Je Schritt wird die vollständige Entscheidungsfolge geprüft** (genau eine je Zustandsänderung, mit ihrem Tick oder
/// `nil`), und der Start gehört dazu: Das erste Rendern entscheidet nichts. Weil jeder Schritt eine beobachtete
/// Entscheidung erwartet, kann ein negativer Fall nicht bestehen, ohne dass die Aktualisierung wirklich lief.
///
/// **Was das belegt:** Die Werte der Wurzel (`hapticInput`) erreichen im gerenderten Modifier die Entscheidung, samt
/// Szenenphase und gemeldeter Abdeckung. **Was nicht:** dass `PlayerScreen.swift` die Zeile trägt und die Sitzung
/// `currentItem` bei einem Zap wirklich schreibt; `PlayerScreenContent` ist ohne Sitzungs-, Engine- und Umgebungsaufbau
/// nicht renderbar (siehe PR).
@MainActor
@Suite(.serialized) struct PlayerHapticsWiringHostedTests {
    struct Step {
        var input: PlayerHapticInput
        /// Die Meldung dieses Durchlaufs (`PlayerControlsMetrics.coversVideo`); `input.storedCovers` ist der Nachlauf.
        var reportedCovers = false
        var phase: ScenePhase = .active
    }

    @MainActor @Observable final class Box {
        var input: PlayerHapticInput
        var reportedCovers: Bool
        var phase: ScenePhase
        init(_ step: Step) { input = step.input; reportedCovers = step.reportedCovers; phase = step.phase }
        func apply(_ step: Step) { input = step.input; reportedCovers = step.reportedCovers; phase = step.phase }
    }

    private struct Host: View {
        let box: Box
        var body: some View {
            Color.clear
                .preference(key: PlayerControlsMetricsKey.self, value: PlayerControlsMetrics(clusterTop: nil, coversVideo: box.reportedCovers))
                .playerHaptics(box.input)
                // Ein Fenster ohne Szene meldet keine aktive Szenenphase; die App hat im Vordergrund `.active`.
                .environment(\.scenePhase, box.phase)
        }
    }

    private func live(_ id: String = "ARD", covered: Bool = false, pip: Bool = false) -> PlayerHapticInput {
        PlayerHapticInput(
            streamID: id, isLive: true, capsulePresent: false, capsuleOffersNextEpisode: false, countdownStands: false,
            storedCovers: false, isCovered: covered, isPiPActive: pip
        )
    }

    private func episode(
        id: String = "S1E1", capsule: Bool = false, next: Bool = true, countdown: Bool = false, stored: Bool = false
    ) -> PlayerHapticInput {
        PlayerHapticInput(
            streamID: id, isLive: false, capsulePresent: capsule, capsuleOffersNextEpisode: next, countdownStands: countdown,
            storedCovers: stored, isCovered: false, isPiPActive: false
        )
    }

    /// Rendert `start` und führt die Schritte aus. Liefert die Entscheidungen des Starts und je Schritt die vollständige Folge.
    private func run(_ start: Step, then steps: [Step]) async -> (start: [PlayerHapticKind?], steps: [[PlayerHapticKind?]]) {
        let box = Box(start)
        var decisions: [PlayerHapticKind?] = []
        var evaluations = 0
        PlayerHapticsProbe.onDecision = { _, kind in decisions.append(kind) }
        PlayerHapticsProbe.onEvaluate = { _ in evaluations += 1 }
        defer { PlayerHapticsProbe.onDecision = nil; PlayerHapticsProbe.onEvaluate = nil }

        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            Issue.record("Der Host liefert keine Fensterszene.")
            return ([], [])
        }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(box: box))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        // Der Start: auf die erste Auswertung warten (sie muss stattfinden), dann nachlaufen lassen.
        await settle(until: { evaluations > 0 }, grace: 60)
        #expect(evaluations > 0, "Der Start wurde nicht ausgewertet.")
        let startDecisions = decisions

        var result: [[PlayerHapticKind?]] = []
        for step in steps {
            decisions.removeAll()
            let before = evaluations
            box.apply(step)
            // Auf die beobachtete Auswertung warten (auch ohne Zustandsänderung), dann kurz nachlaufen lassen, damit
            // auch eine Entscheidung oder ein zweiter Tick danach auffiele.
            await settle(until: { evaluations > before }, grace: 60)
            #expect(evaluations > before, "Die Aktualisierung wurde nicht beobachtet.")
            result.append(decisions)
        }
        return (startDecisions, result)
    }

    /// Gibt den Hauptakteur frei, bis die Bedingung gilt (höchstens zwei Sekunden), und lässt dann `grace` Millisekunden nachlaufen.
    private func settle(until condition: () -> Bool, grace: Int) async {
        var waited = 0
        while !condition() && waited < 2000 {
            try? await Task.sleep(for: .milliseconds(10))
            waited += 10
        }
        try? await Task.sleep(for: .milliseconds(grace))
    }

    // MARK: Senderwechsel

    @Test func liveChannelChangeReachesTheZapTick() async {
        let out = await run(Step(input: live("ARD")), then: [Step(input: live("ZDF")), Step(input: live("RTL"))])
        #expect(out.start.isEmpty)
        #expect(out.steps == [[.zap], [.zap]])
    }

    @Test func backgroundSceneSilencesTheTick() async {
        let out = await run(Step(input: live("ARD")), then: [Step(input: live("ZDF"), phase: .background)])
        #expect(out.start.isEmpty)
        #expect(out.steps == [[nil]])
    }

    @Test func episodeChangeIsNoZap() async {
        let out = await run(Step(input: episode(id: "S1E1")), then: [Step(input: episode(id: "S1E2"))])
        #expect(out.start.isEmpty)
        #expect(out.steps == [[nil]])
    }

    /// Der Befund: A frei → B verdeckt (Tor prüft) → B erlaubt. Ein Tick, bei der Freigabe. Danach ein neuer Zap, ein Tick.
    @Test func allowedZapUnderTheGateTicksOnRelease() async {
        let out = await run(
            Step(input: live("A")),
            then: [Step(input: live("B", covered: true)), Step(input: live("B")), Step(input: live("C"))]
        )
        #expect(out.start.isEmpty)
        #expect(out.steps == [[nil], [.zap], [.zap]])
    }

    @Test func fastZapsUnderTheGateTickOnceForTheLastTarget() async {
        let out = await run(
            Step(input: live("A")),
            then: [Step(input: live("B", covered: true)), Step(input: live("C", covered: true)), Step(input: live("C"))]
        )
        #expect(out.steps == [[nil], [nil], [.zap]])
    }

    // MARK: Nächste Folge, mit der echten Sichtbarkeitsregel und der gemeldeten Abdeckung

    @Test func capsuleAppearingTicksOnceAndCountdownHandoverDoesNot() async {
        let out = await run(
            Step(input: episode()),
            then: [
                Step(input: episode(capsule: true)),
                Step(input: episode(capsule: false, countdown: true)),
            ]
        )
        #expect(out.start.isEmpty)
        // Kapsel → Countdown: Der Zustand „sichtbar“ bleibt, es gibt keine Entscheidung und keinen Tick.
        #expect(out.steps == [[.nextEpisode], []])
    }

    /// Das Blatt öffnet (Meldung `coversVideo`, gespeicherter Wert läuft noch nach) und das Angebot erscheint in
    /// derselben Aktualisierung: kein Tick, obwohl der gespeicherte Wert noch „frei“ sagt. Schließt das Blatt, genau ein Tick.
    @Test func sheetOpeningWithTheOfferTicksOnlyWhenTheSheetCloses() async {
        let out = await run(
            Step(input: episode()),
            then: [
                Step(input: episode(capsule: true, stored: false), reportedCovers: true),
                Step(input: episode(capsule: true, stored: false), reportedCovers: false),
            ]
        )
        #expect(out.start.isEmpty)
        // Schritt 1: Blatt offen, Angebot da, Zustand „nicht sichtbar“ unverändert (keine Entscheidung, kein Tick).
        #expect(out.steps == [[], [.nextEpisode]])
    }

    @Test func countdownBehindAnOpenSheetDoesNotTick() async {
        let out = await run(
            Step(input: episode()),
            then: [Step(input: episode(countdown: true), reportedCovers: true), Step(input: episode(countdown: true), reportedCovers: false)]
        )
        // Schritt 1: Blatt offen, Angebot da, Zustand „nicht sichtbar“ unverändert (keine Entscheidung, kein Tick).
        #expect(out.steps == [[], [.nextEpisode]])
    }
}
