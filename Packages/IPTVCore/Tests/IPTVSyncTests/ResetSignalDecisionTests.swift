import Foundation
import Testing
@testable import IPTVSync

/// Die Entscheidungstafel aus §6 des B-743-Plans.
///
/// **Warum das eine reine Funktion ist:** Die Entscheidung „führt dieses Gerät jetzt einen
/// ferngesteuerten Reset aus?" hängt an vier Eingaben — Cursor, sichtbare Signale, eigener
/// Marker, Basislinie. Sie in der Ansicht zu treffen hieße, sie nur am Gerät prüfen zu können.
/// Hier ist sie über Werten prüfbar, ohne Container, Uhr oder Dateisystem.
@Suite struct ResetSignalDecisionTests {
    private let basis = Date(timeIntervalSince1970: 1_000_000)

    private func cursor(_ nummer: Int, basis: Date? = nil) -> ResetSignalCursor {
        ResetSignalCursor(executedNumber: nummer, baselineDate: basis ?? self.basis)
    }

    private func signal(
        _ nummer: Int, voll: Bool = false, versatz: TimeInterval = 60
    ) -> ResetSignalSighting {
        ResetSignalSighting(
            number: nummer, wipesDeviceState: voll, createdAt: basis.addingTimeInterval(versatz)
        )
    }

    // --- Regel 1: der eigene Marker hat Vorrang ---

    /// Ein laufender oder steckengebliebener eigener Lauf wird zuerst zu Ende gebracht. Sonst
    /// überschrieben sich zwei Läufe im selben Marker.
    @Test func ownMarkerAlwaysWins() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(1), signals: [signal(5, voll: true)], ownMarkerIsBusy: true
        )
        #expect(entscheidung == .nichts)
    }

    // --- Regel 2: kein Cursor heißt frisches Gerät ---

    /// **Der konstruktiv umgekippte Fehlermodus.** Ein verlorener Cursor führt zu „tut nichts",
    /// nicht zu „setzt sich immer wieder zurück". Das ist die tragende Zusage aus §4 des Plans.
    @Test func missingCursorAdoptsInsteadOfExecuting() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: nil, signals: [signal(3, voll: true), signal(7, voll: true)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .adoptieren(number: 7))
    }

    /// Frisches Gerät, noch gar keine Signale: nichts zu adoptieren, nichts zu tun.
    @Test func missingCursorWithoutSignalsDoesNothing() {
        #expect(
            ResetSignalDecider.decide(cursor: nil, signals: [], ownMarkerIsBusy: false) == .nichts
        )
    }

    // --- Regel 3: erledigt ist erledigt ---

    @Test func signalsAtOrBelowTheCursorAreDone() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(5), signals: [signal(3), signal(5)], ownMarkerIsBusy: false
        )
        #expect(entscheidung == .nichts)
    }

    /// Das eigene Signal darf nie das eigene Gerät auslösen: Der Broadcast schreibt den Cursor
    /// **vor** der Zeile, die Nummern sind also gleich.
    @Test func aDeviceNeverReactsToItsOwnSignal() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(9), signals: [signal(9, voll: true)], ownMarkerIsBusy: false
        )
        #expect(entscheidung == .nichts)
    }

    // --- Regel 4: älter als die Basislinie wird adoptiert ---

    /// Der Wettlauf aus §5.4: Das Signal ist älter als diese Installation, wird aber erst nach
    /// dem Onboarding importiert. Es wird adoptiert, nie ausgeführt.
    @Test func signalsOlderThanTheBaselineAreAdopted() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(2), signals: [signal(4, voll: true, versatz: -60)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .adoptieren(number: 4))
    }

    /// Genau auf der Basislinie zählt als „danach" — sonst fiele ein Signal, das in derselben
    /// Sekunde entstand, stillschweigend unter den Tisch.
    @Test func signalExactlyAtTheBaselineExecutes() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(2), signals: [signal(4, versatz: 0)], ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteCleanup(number: 4)))
    }

    // --- Regeln 5 und 6: voll gewinnt, Cursor springt auf die höchste ---

    @Test func cleanupSignalYieldsCleanupScope() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(1), signals: [signal(2)], ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteCleanup(number: 2)))
    }

    /// „Voll gewinnt" — auch wenn das volle Signal die **kleinere** Nummer trägt. Die stärkste
    /// Wirkung ist Obermenge jeder schwächeren, also genügt ein Lauf.
    @Test func fullWinsEvenWithTheLowerNumber() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(1), signals: [signal(2, voll: true), signal(5, voll: false)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteFull(number: 5)))
    }

    /// Ein Signal unterhalb des Cursors darf die Stärke nicht mitbestimmen — es ist erledigt.
    @Test func alreadyHandledSignalsDoNotRaiseTheStrength() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(3), signals: [signal(2, voll: true), signal(4, voll: false)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteCleanup(number: 4)))
    }

    /// Ein adoptiertes (zu altes) Signal darf ebenfalls nicht zur vollen Wirkung führen —
    /// sonst risse ein Reset, der dieses Gerät nie betroffen hat, seine Downloads mit.
    @Test func adoptedSignalsDoNotRaiseTheStrength() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(1),
            signals: [signal(2, voll: true, versatz: -600), signal(3, voll: false, versatz: 10)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteCleanup(number: 3)))
    }

    /// Übersprungene Nummern gelten als mitabgehandelt: Der Cursor springt auf die höchste
    /// gesichtete, nicht auf die des ausgeführten Signals.
    @Test func theCursorJumpsToTheHighestSeenNumber() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(1),
            signals: [signal(2, voll: true), signal(3), signal(9)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteFull(number: 9)))
    }

    // --- Nummernvergabe ---

    @Test func nextNumberIsOneAboveEverythingKnown() {
        #expect(ResetSignalDecider.nextNumber(cursor: nil, signals: []) == 1)
        #expect(ResetSignalDecider.nextNumber(cursor: cursor(4), signals: []) == 5)
        #expect(ResetSignalDecider.nextNumber(cursor: nil, signals: [signal(6)]) == 7)
        #expect(ResetSignalDecider.nextNumber(cursor: cursor(9), signals: [signal(6)]) == 10)
    }

    /// **Kollision, analysiert statt verhindert:** Setzen zwei Geräte gleichzeitig zurück,
    /// vergeben beide dieselbe Nummer. Jedes hat danach diesen Cursor und ignoriert das fremde
    /// Signal — korrekt, denn beide sind ohnehin frisch.
    @Test func collidingNumbersDoNotTriggerEachOther() {
        let nummer = ResetSignalDecider.nextNumber(cursor: cursor(3), signals: [])
        let fremdesSignal = signal(nummer, voll: true)

        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(nummer), signals: [fremdesSignal], ownMarkerIsBusy: false
        )
        #expect(entscheidung == .nichts)
    }

    /// Ein Drittgerät sieht zwei Zeilen derselben Nummer und führt genau **einen** Lauf aus.
    @Test func aThirdDeviceRunsOnceForCollidingSignals() {
        let entscheidung = ResetSignalDecider.decide(
            cursor: cursor(3), signals: [signal(4, voll: false), signal(4, voll: true)],
            ownMarkerIsBusy: false
        )
        #expect(entscheidung == .ausfuehren(scope: .remoteFull(number: 4)))
    }
}
