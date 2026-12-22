import Testing
@testable import IPTVPlayer_iOS

/// B-898 R9-6 (N9): Die Entscheidung „feuert oder nicht“ der zwei Player-Ticks als reine Zustandsfolgen
/// (`PlayerHapticEngine`). Ohne Engine, Netz und Wartezeit. Jede Regel hat einen Test, der ohne sie rot wird
/// (Mutationsproben im PR).
@Suite struct PlayerHapticsHostedTests {
    private func live(
        _ id: String = "ARD", next: Bool = false, covered: Bool = false, pip: Bool = false, foreground: Bool = true
    ) -> PlayerHapticState {
        PlayerHapticState(
            streamID: id, isLive: true, nextEpisodeVisible: next,
            isCovered: covered, isPiPActive: pip, isForeground: foreground
        )
    }

    private func episode(
        _ id: String = "S1E1", next: Bool = false, covered: Bool = false, pip: Bool = false, foreground: Bool = true
    ) -> PlayerHapticState {
        PlayerHapticState(
            streamID: id, isLive: false, nextEpisodeVisible: next,
            isCovered: covered, isPiPActive: pip, isForeground: foreground
        )
    }

    /// Die Ticks je Schritt einer Zustandsfolge; der erste Zustand ist der Start (kein Vorher, also immer `nil`).
    /// `resetAfter`: Nach diesem Schritt verlässt der Player die Szene.
    private func ticks(_ states: [PlayerHapticState], resetAfter: Int? = nil) -> [PlayerHapticKind?] {
        var engine = PlayerHapticEngine()
        var result: [PlayerHapticKind?] = [nil]
        for index in states.indices.dropFirst() {
            result.append(engine.advance(from: states[index - 1], to: states[index]))
            if resetAfter == index { engine.reset() }
        }
        return result
    }

    // MARK: Senderwechsel, einfache Fälle

    /// Wechsel aus der Liste und per Geste laufen beide über denselben bestätigten Wechsel `live → live`.
    @Test func zapToOtherLiveChannelTicks() {
        #expect(ticks([live("ARD"), live("ZDF")]) == [nil, .zap])
    }

    @Test func zapOntoSameChannelDoesNotTick() {
        #expect(ticks([live("ARD"), live("ARD")]) == [nil, nil])
    }

    /// Engine-Neuaufbau und Wiedergabebeginn ändern die Kennung nicht: kein Tick.
    @Test func engineRebuildDoesNotTick() {
        #expect(ticks([live("ARD"), live("ARD", next: false)]) == [nil, nil])
    }

    /// Automatischer Folgenwechsel: `currentItem` wechselt, ist aber keine Live-Zeile.
    @Test func episodeSwitchDoesNotZapTick() {
        #expect(ticks([episode("S1E1"), episode("S1E2")]) == [nil, nil])
        #expect(ticks([episode("S1E1"), live("ARD")]) == [nil, nil])
        #expect(ticks([live("ARD"), episode("S1E1")]) == [nil, nil])
    }

    /// Erster Start: Es gibt kein Vorher; die Folge beginnt mit dem Startzustand.
    @Test func firstStateNeverTicks() {
        #expect(ticks([live("ARD")]) == [nil])
        #expect(ticks([episode(next: true)]) == [nil])
    }

    @Test func zapInPictureInPictureOrBackgroundDoesNotTick() {
        #expect(ticks([live("ARD"), live("ZDF", pip: true)]) == [nil, nil])
        #expect(ticks([live("ARD"), live("ZDF", foreground: false)]) == [nil, nil])
    }

    // MARK: Senderwechsel und Jugendschutz-Tor (Klasse: Das Ziel wird gemerkt, bis es ticken darf)

    /// Der Weg des Befunds: A frei → B verdeckt (Tor prüft) → B erlaubt. Genau ein Tick, bei der Freigabe.
    @Test func allowedZapUnderTheGateTicksOnceWhenReleased() {
        #expect(ticks([live("A"), live("B", covered: true), live("B")]) == [nil, nil, .zap])
    }

    /// Dieselbe Folge mit Sperre: Das Tor gibt B nie frei; der Player bleibt verdeckt und verlässt die Szene.
    @Test func lockedTargetNeverTicks() {
        #expect(ticks([live("A"), live("B", covered: true), live("B", covered: true)], resetAfter: 2) == [nil, nil, nil])
        var engine = PlayerHapticEngine()
        _ = engine.advance(from: live("A"), to: live("B", covered: true))
        #expect(engine.pendingZapTarget == "B")
        engine.reset()
        #expect(engine.pendingZapTarget == nil)
    }

    /// Verlassen der Szene verwirft das Ziel: Eine spätere Freigabe derselben Kennung tickt nicht.
    @Test func leavingThePlayerDiscardsThePendingTarget() {
        #expect(ticks([live("A"), live("B", covered: true), live("B")], resetAfter: 1) == [nil, nil, nil])
    }

    /// Wechsel kommt unabgedeckt an: sofort ein Tick; eine spätere Abdeckung samt Freigabe tickt nicht noch einmal.
    @Test func zapArrivingUncoveredTicksOnceAndNotAgainAfterTheGate() {
        #expect(ticks([live("A"), live("B"), live("B", covered: true), live("B")]) == [nil, .zap, nil, nil])
    }

    /// Abdeckung ohne Zielwechsel (Rückkehr aus dem Hintergrund, erneute Prüfung): kein Tick.
    @Test func coverWithoutTargetChangeDoesNotTick() {
        #expect(ticks([live("A"), live("A", covered: true), live("A")]) == [nil, nil, nil])
    }

    /// Schnelle Zaps A → B → C unter Abdeckung: genau ein Tick, für das letzte Ziel.
    @Test func fastZapsUnderTheGateTickOnceForTheLastTarget() {
        #expect(ticks([live("A"), live("B", covered: true), live("C", covered: true), live("C")]) == [nil, nil, nil, .zap])
    }

    /// Ersatz durch einen anderen Inhalt: Das Ziel B wird nie getickt, auch wenn der Inhalt später frei wird.
    @Test func replacedTargetByEpisodeDoesNotTick() {
        #expect(ticks([live("A"), live("B", covered: true), episode("E"), episode("E")]) == [nil, nil, nil, nil])
    }

    /// Zurück auf den Ausgangssender unter Abdeckung: ein Tick für das neue Ziel.
    @Test func zapBackAndForthUnderTheGateTicksOnce() {
        #expect(ticks([live("A"), live("B", covered: true), live("A", covered: true), live("A")]) == [nil, nil, nil, .zap])
    }

    /// Bild-in-Bild verwirft das Ziel; die Rückkehr tickt nicht.
    @Test func pictureInPictureDiscardsThePendingTarget() {
        #expect(ticks([
            live("A"), live("B", covered: true), live("B", covered: true, pip: true), live("B", pip: true), live("B"),
        ]) == [nil, nil, nil, nil, nil])
    }

    /// Hintergrund verwirft das Ziel; die Rückkehr mit freigegebenem Tor tickt nicht, ein neuer Zap danach genau einmal.
    @Test func backgroundDiscardsThePendingTargetAndTheNextZapTicksOnce() {
        #expect(ticks([
            live("A"), live("B", covered: true), live("B", covered: true, foreground: false), live("B"), live("C"),
        ]) == [nil, nil, nil, nil, .zap])
    }

    /// Wechsel im Hintergrund oder in Bild-in-Bild und Freigabe danach: nie ein Tick.
    @Test func commitDuringPictureInPictureNeverTicks() {
        #expect(ticks([live("A"), live("B", pip: true), live("B")]) == [nil, nil, nil])
    }

    // MARK: Nächste Folge

    /// Kapsel im Abspann oder Countdown am Ende: beide gehen als „sichtbar“ in dasselbe Feld ein.
    @Test func nextEpisodeAppearingTicks() {
        #expect(ticks([episode(), episode(next: true)]) == [nil, .nextEpisode])
    }

    /// Kapsel wird vom Countdown abgelöst: Der Zustand bleibt „sichtbar“, kein zweiter Tick.
    @Test func capsuleHandingOverToCountdownDoesNotTickTwice() {
        #expect(ticks([episode(), episode(next: true), episode(next: true)]) == [nil, .nextEpisode, nil])
    }

    /// Offenes Blatt über dem Angebot: Das Angebot gilt als nicht sichtbar, es tickt erst beim Freiwerden.
    @Test func offerBehindOpenSheetStaysSilentUntilFree() {
        #expect(ticks([episode(), episode(next: false), episode(next: true)]) == [nil, nil, .nextEpisode])
    }

    @Test func nextEpisodeDisappearingDoesNotTick() {
        #expect(ticks([episode(next: true), episode()]) == [nil, nil])
    }

    /// Der Wechsel des Inhalts selbst löst nie aus, auch wenn das neue Angebot schon steht.
    @Test func changeOfContentDoesNotTickNextEpisode() {
        #expect(ticks([episode("S1E1"), episode("S1E2", next: true)]) == [nil, nil])
    }

    @Test func nextEpisodeUnderCoverPictureInPictureOrBackgroundDoesNotTick() {
        #expect(ticks([episode(), episode(next: true, covered: true)]) == [nil, nil])
        #expect(ticks([episode(), episode(next: true, pip: true)]) == [nil, nil])
        #expect(ticks([episode(), episode(next: true, foreground: false)]) == [nil, nil])
    }

    /// Rückkehr aus Bild-in-Bild, Hintergrund oder Abdeckung mit stehendem Angebot: kein zweiter Tick.
    @Test func returnWithAStandingOfferDoesNotTick() {
        #expect(ticks([episode(next: true), episode(next: true, pip: true), episode(next: true)]) == [nil, nil, nil])
        #expect(ticks([episode(next: true), episode(next: true, foreground: false), episode(next: true)]) == [nil, nil, nil])
    }

    /// Ein Senderwechsel löst nie den Folgen-Tick aus und umgekehrt: genau zwei getrennte Stellen.
    @Test func ticksAreIndependent() {
        #expect(ticks([live("ARD"), live("ZDF")]) == [nil, .zap])
        #expect(ticks([episode(), episode(next: true)]) == [nil, .nextEpisode])
    }

    // MARK: Sichtbarkeit von „Nächste Folge“ aus derselben Abdeckungsauflösung wie die Kapsel

    private func visible(
        capsule: Bool = false, next: Bool = true, countdown: Bool = false, reported: Bool = false, stored: Bool = false
    ) -> Bool {
        PlayerHapticDecision.nextEpisodeVisible(
            capsulePresent: capsule, capsuleOffersNextEpisode: next, countdownStands: countdown,
            reportedCovers: reported, storedCovers: stored
        )
    }

    @Test func nextEpisodeVisibleTruthTable() {
        #expect(visible(capsule: true))
        #expect(!visible(capsule: true, next: false))
        #expect(!visible())
        #expect(visible(countdown: true))
    }

    /// Die frisch gemeldete Abdeckung zählt sofort, auch wenn der gespeicherte Wert noch nachläuft.
    @Test func reportedCoverageCountsImmediately() {
        #expect(!visible(capsule: true, reported: true, stored: false))
        #expect(!visible(countdown: true, reported: true, stored: false))
        #expect(!visible(capsule: true, reported: false, stored: true))
        #expect(!visible(countdown: true, reported: false, stored: true))
        #expect(visible(capsule: true, reported: false, stored: false))
        #expect(visible(countdown: true, reported: false, stored: false))
    }
}
