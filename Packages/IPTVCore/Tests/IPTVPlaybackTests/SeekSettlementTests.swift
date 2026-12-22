import Foundation
import Testing
@testable import IPTVPlayback

/// Gerätebeobachtung 2026-10-09: Nach dem Spulen sprang die Wiedergabe zurück. Die VLC-Uhr galt
/// nach festen drei Sekunden wieder, auch wenn sie noch den Stand vor dem Sprung meldete.
@Suite struct SeekSettlementTests {
    private func pending(
        target: TimeInterval, from snapshot: TimeInterval, at uptime: TimeInterval = 1_000
    ) -> PendingSeek {
        PendingSeek(target: target, vlcPositionAtIssue: snapshot, issuedAtUptime: uptime)
    }

    private func evaluate(
        _ pending: PendingSeek, vlc: TimeInterval?, after seconds: TimeInterval = 1, rate: Float = 1
    ) -> SeekSettlement {
        SeekSettlementPolicy.evaluate(
            pending, vlcPosition: vlc, nowUptime: pending.issuedAtUptime + seconds, rateFactor: rate
        )
    }

    private func isPending(_ settlement: SeekSettlement) -> Bool {
        if case .pending = settlement { return true }
        return false
    }

    /// **Der Fehlerfall selbst:** VLC meldet noch den Stand vor dem Sprung — egal wie lange.
    @Test func theValueFromBeforeTheSeekNeverCountsAsLanding() {
        let seek = pending(target: 110, from: 100)
        #expect(isPending(evaluate(seek, vlc: 100, after: 1)))
        #expect(isPending(evaluate(seek, vlc: 100, after: 30)))
        // Ein letzter Takt der alten Uhr liegt im Melde-Spielraum.
        #expect(isPending(evaluate(seek, vlc: 100.4, after: 1)))
    }

    @Test func aForwardLandingAtOrShortlyBeforeTheTargetSettles() {
        let seek = pending(target: 200, from: 100)
        #expect(evaluate(seek, vlc: 200) == .settled)
        // Schlüsselbild-Rastung: knapp vor dem Ziel.
        #expect(evaluate(seek, vlc: 193) == .settled)
        // Seit dem Sprung ist eine Sekunde abgespielt.
        #expect(evaluate(seek, vlc: 201, after: 1) == .settled)
    }

    /// Bei der kleinsten Stufe läge der alte Stand mit voller Toleranz selbst im Korridor.
    /// Deshalb zählt höchstens der halbe Weg.
    @Test func aShortSeekDoesNotAcceptValuesNearItsStartingPoint() {
        let seek = pending(target: 110, from: 100)
        #expect(isPending(evaluate(seek, vlc: 101)))
        #expect(isPending(evaluate(seek, vlc: 104)))
        #expect(evaluate(seek, vlc: 105) == .settled)
        #expect(evaluate(seek, vlc: 110) == .settled)
    }

    @Test func aBackwardSeekSettlesBelowTheOldValue() {
        let seek = pending(target: 90, from: 100)
        #expect(isPending(evaluate(seek, vlc: 101)))
        #expect(evaluate(seek, vlc: 90) == .settled)
        #expect(evaluate(seek, vlc: 88) == .settled)
        // Weiter zurück als die Toleranz ist keine Landung dieses Sprungs.
        #expect(isPending(evaluate(seek, vlc: 79)))
    }

    /// Nach einem Rückwärtssprung liegt der alte Stand ÜBER dem Ziel. Wüchse
    /// der Korridor nach oben unbegrenzt mit der Zeit, machte bloßes Warten einen eingefrorenen
    /// Altwert zur Landung.
    @Test func waitingAloneNeverTurnsAFrozenOldValueIntoALanding() {
        var seek = pending(target: 90, from: 100)
        for seconds in [1.0, 11, 60, 600] {
            guard case .pending(let next) = evaluate(seek, vlc: 100.6, after: seconds) else {
                Issue.record("eingefrorener Altwert galt nach \(seconds) s als Landung")
                return
            }
            seek = next
        }
        #expect(seek.foreignProgress == 0)
        // Dasselbe vorwärts mit einem eingefrorenen Zwischenstand oberhalb des Ziels.
        #expect(isPending(evaluate(pending(target: 200, from: 100), vlc: 215, after: 600)))
    }

    /// Zwischen zwei Proben lag eine tote Uhr. Der erste Wert danach ist eine
    /// neue Ausgangslage, kein Abspielen über die ganze Lücke hinweg.
    @Test func aGapInTheClockRestartsTheEvidenceOfPlayback() {
        var seek = pending(target: 200, from: 100)
        for (seconds, value) in [(1.0, 150.0), (2.0, nil), (20.0, .nan), (21.0, 160.0)] as [(Double, Double?)] {
            guard case .pending(let next) = evaluate(seek, vlc: value, after: seconds) else {
                Issue.record("Positionssatz nach toter Uhr galt als Abspielen")
                return
            }
            seek = next
        }
        #expect(seek.foreignProgress == 0)
        // Erst echtes Abspielen ab der neuen Ausgangslage zählt wieder.
        var result = SeekSettlement.pending(seek)
        for (seconds, value) in [(22.0, 161.0), (23.0, 162.0), (24.0, 163.0)] {
            result = evaluate(seek, vlc: value, after: seconds)
            if case .pending(let next) = result { seek = next }
        }
        #expect(result == .settled)
    }

    /// Schnelle Tastenfolge: VLC arbeitet die Sprünge einzeln ab und meldet Zwischenstände.
    /// Keiner davon ist die Wahrheit, und ein Satz zwischen ihnen ist kein Abspielen.
    @Test func intermediateLandingsOfASeekSeriesStayPending() {
        var seek = pending(target: 200, from: 100)
        for (seconds, value) in [(1.0, 110.0), (2.0, 140.0), (3.0, 140.0)] {
            guard case .pending(let next) = evaluate(seek, vlc: value, after: seconds) else {
                Issue.record("Zwischenstand \(value) galt als Landung")
                return
            }
            seek = next
        }
        #expect(seek.foreignProgress == 0)
        #expect(evaluate(seek, vlc: 196, after: 4) == .settled)
    }

    /// Die Obergrenze wächst mit dem Tempo: Bei doppelter Geschwindigkeit sind nach fünf
    /// Sekunden zehn Sekunden Film vergangen.
    @Test func theCorridorGrowsWithThePlaybackRate() {
        let seek = pending(target: 200, from: 100)
        #expect(evaluate(seek, vlc: 209, after: 5, rate: 2) == .settled)
        #expect(isPending(evaluate(seek, vlc: 209, after: 5, rate: 1)))
    }

    /// B-509: Meldet VLC gar nichts Brauchbares, bleibt die Ersatzuhr zuständig.
    @Test func aDeadClockStaysPendingWithoutCountingProgress() {
        let seek = pending(target: 200, from: 0)
        guard case .pending(let next) = evaluate(seek, vlc: nil, after: 60) else {
            Issue.record("tote Uhr galt als Landung")
            return
        }
        #expect(next == seek)
    }

    /// Der Ausweg ohne Frist: VLC spielt nachweislich woanders weiter — der Sprung wurde
    /// abgelehnt oder landete außerhalb der Toleranz. Dann ist dessen Uhr die Wahrheit.
    @Test func playbackOutsideTheCorridorEventuallySettles() {
        var seek = pending(target: 200, from: 100)
        var result = SeekSettlement.pending(seek)
        for (seconds, value) in [(1.0, 150.0), (2.0, 151.0), (3.0, 152.0), (4.0, 153.0)] {
            result = evaluate(seek, vlc: value, after: seconds)
            if case .pending(let next) = result { seek = next }
        }
        #expect(result == .settled)
    }

    /// Ein eingefrorener Wert außerhalb des Korridors ist kein Abspielen.
    @Test func aFrozenValueOutsideTheCorridorNeverSettles() {
        var seek = pending(target: 200, from: 100)
        for seconds in stride(from: 1.0, through: 20, by: 1) {
            guard case .pending(let next) = evaluate(seek, vlc: 150, after: seconds) else {
                Issue.record("eingefrorener Wert galt als Landung")
                return
            }
            seek = next
        }
        #expect(seek.foreignProgress == 0)
    }

    @Test func aSeekToTheEndSettlesJustBeforeTheDuration() {
        let seek = pending(target: 5_400, from: 5_000)
        #expect(evaluate(seek, vlc: 5_399.7) == .settled)
    }

    /// „Neu starten": Ziel null. Solange VLC nichts Brauchbares meldet, zählt die Ersatzuhr ab
    /// null; der erste echte Wert nahe dem Anfang ist die Landung.
    @Test func aRestartSettlesOnTheFirstRealValueNearZero() {
        let seek = pending(target: 0, from: 500)
        #expect(isPending(evaluate(seek, vlc: nil)))
        #expect(evaluate(seek, vlc: 0.8, after: 1) == .settled)
    }

    /// Ein Sprung auf (fast) die aktuelle Stelle löst sich, sobald die Wiedergabe weiterläuft.
    @Test func aSeekOntoTheCurrentPositionSettlesOncePlaybackMovesOn() {
        let seek = pending(target: 100, from: 100)
        #expect(isPending(evaluate(seek, vlc: 100.2, after: 0.2)))
        #expect(evaluate(seek, vlc: 101, after: 1) == .settled)
    }

    /// Unsinnige Eingaben dürfen keine Landung vortäuschen — sie landete sonst im
    /// Weiterschauen-Speicher.
    @Test func nonsenseInputsLeaveTheSeekPendingAndUnchanged() {
        let seek = pending(target: 200, from: 100)
        #expect(evaluate(seek, vlc: .nan) == .pending(seek))
        #expect(evaluate(seek, vlc: .infinity) == .pending(seek))
        #expect(evaluate(seek, vlc: 200, rate: 0) == .pending(seek))
        #expect(evaluate(seek, vlc: 200, rate: .nan) == .pending(seek))
        #expect(
            SeekSettlementPolicy.evaluate(seek, vlcPosition: 200, nowUptime: .nan, rateFactor: 1)
                == .pending(seek)
        )
        #expect(isPending(evaluate(pending(target: .nan, from: 100), vlc: 200)))
    }

    /// Nutzerentscheid 2026-10-10: Während eines anhängigen Sprungs wird kein Fortschritt
    /// gespeichert. Das Ziel ist ein Wunsch (kurz vors Ende gespult hieße sonst „gesehen"), und
    /// die Engine-Uhr steht noch auf dem Wert davor (beim Fortsetzen: am Anfang).
    @Test func anUnconfirmedSeekYieldsNoProgressEvidence() {
        let displayed = PlaybackTime(position: 990, duration: 1_000)
        #expect(SeekSettlementPolicy.progressEvidence(
            displayed: displayed, clockEverUsable: true, seekPending: true
        ) == nil)
        // Ohne anhängigen Sprung zählt die Anzeige.
        #expect(SeekSettlementPolicy.progressEvidence(
            displayed: displayed, clockEverUsable: true, seekPending: false
        ) == displayed)
        // B-509: War die Uhr für dieses Medium NIE brauchbar, endet ein Sprung nie durch
        // Bestätigung — dort bleibt die Ersatzuhr der Beleg. Eine vorübergehende Lücke nach
        // brauchbarer Uhr ist der Fall darüber (`clockEverUsable: true`), nicht dieser.
        #expect(SeekSettlementPolicy.progressEvidence(
            displayed: displayed, clockEverUsable: false, seekPending: true
        ) == displayed)
        #expect(SeekSettlementPolicy.progressEvidence(
            displayed: nil, clockEverUsable: false, seekPending: false
        ) == nil)
    }

    /// Sprung auf 990 von 1000 anhängig, die Uhr funktionierte schon,
    /// meldet gerade nichts, und eine frühere glaubwürdige Position gibt es nicht. Das Ende-Gate
    /// allein nähme die fehlende Probe als Erlaubnis.
    @Test func aMissingSampleDuringAnUnconfirmedSeekDoesNotCountAsTheEnd() {
        #expect(PlaybackEndedGate.acceptsEnded(nil))
        #expect(!SeekSettlementPolicy.acceptsEnded(sample: nil, seekPending: true, clockEverUsable: true))
        // Mit einer alten Position weit vor dem Ende lehnt schon das Gate ab …
        let early = PlaybackTime(position: 100, duration: 1_000)
        #expect(!SeekSettlementPolicy.acceptsEnded(sample: early, seekPending: true, clockEverUsable: true))
        // … und eine echte Enduhr zählt weiterhin, auch bei anhängigem Sprung.
        let atEnd = PlaybackTime(position: 999, duration: 1_000)
        #expect(SeekSettlementPolicy.acceptsEnded(sample: atEnd, seekPending: true, clockEverUsable: true))
        // Ohne anhängigen Sprung und bei nie brauchbarer Uhr (B-509) gilt das Gate unverändert.
        #expect(SeekSettlementPolicy.acceptsEnded(sample: nil, seekPending: false, clockEverUsable: true))
        #expect(SeekSettlementPolicy.acceptsEnded(sample: nil, seekPending: true, clockEverUsable: false))
    }

    /// Ein neuer Sprung ersetzt den anhängigen und erbt dessen Zählung nicht.
    @Test func aFreshSeekStartsWithoutForeignProgress() {
        let seek = pending(target: 200, from: 100)
        #expect(seek.foreignProgress == 0)
        #expect(seek.lastForeignPosition == nil)
    }
}
