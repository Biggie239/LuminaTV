import Foundation
import Testing
@testable import IPTVSync

@Suite struct PINAttemptPolicyTests {
    private let last = Date(timeIntervalSinceReferenceDate: 1_000_000)

    /// Fehlversuche 1…12 → Wartezeit nach dem jeweils letzten Fehlversuch.
    static let penalties: [(attempts: Int, penalty: TimeInterval)] = [
        (1, 0), (2, 0), (3, 0), (4, 0),
        (5, 60), (6, 300), (7, 900), (8, 3_600), (9, 3_600), (10, 3_600), (11, 3_600), (12, 3_600)
    ]

    @Test(arguments: penalties)
    func penaltyTable(attempts: Int, penalty: TimeInterval) {
        #expect(PINAttemptPolicy.penalty(failedAttempts: attempts) == penalty)
    }

    @Test(arguments: penalties)
    func decisionAtEveryMomentOfTheWait(attempts: Int, penalty: TimeInterval) {
        let decide = { (offset: TimeInterval) in
            PINAttemptPolicy.decision(
                failedAttempts: attempts, lastFailure: last, now: last.addingTimeInterval(offset)
            )
        }
        guard penalty > 0 else {
            for offset in [-100, 0, 1, 10_000] as [TimeInterval] { #expect(decide(offset) == .allowed) }
            return
        }
        #expect(decide(0) == .wait(penalty))
        #expect(decide(1) == .wait(penalty - 1))
        #expect(decide(penalty - 1) == .wait(1))
        #expect(decide(penalty) == .allowed)
        #expect(decide(penalty + 1) == .allowed)
        // Uhr zurückgestellt: Die Wartezeit beginnt von vorn, egal wie weit zurück.
        // Neustart ab „jetzt" (nicht ab dem alten Zeitpunkt).
        for back in [-1, -100_000] as [TimeInterval] {
            #expect(decide(back) == .restartWait(from: last.addingTimeInterval(back), duration: penalty))
        }
    }

    @Test(arguments: [-5, 0])
    func noFailuresNeverWait(attempts: Int) {
        #expect(PINAttemptPolicy.decision(failedAttempts: attempts, lastFailure: last, now: last) == .allowed)
        #expect(PINAttemptPolicy.penalty(failedAttempts: attempts) == 0)
    }

    @Test(arguments: [1, 4])
    func missingTimestampWithoutPenaltyIsAllowed(attempts: Int) {
        #expect(PINAttemptPolicy.decision(failedAttempts: attempts, lastFailure: nil, now: last) == .allowed)
    }

    /// Zähler 5 und 8 ohne Zeitpunkt: Neustart, dann normaler Ablauf mit dem gespeicherten
    /// Startpunkt — auch nach einem simulierten Prozessneustart (Startpunkt neu geladen).
    @Test(arguments: [(5, 60.0), (6, 300.0), (8, 3_600.0), (12, 3_600.0)])
    func missingTimestampRestartsOnceThenCountsDown(attempts: Int, penalty: TimeInterval) throws {
        let first = PINAttemptPolicy.decision(failedAttempts: attempts, lastFailure: nil, now: last)
        #expect(first == .restartWait(from: last, duration: penalty))
        guard case .restartWait(let start, _) = first else { return }
        let persisted = start
        for offset in [1, 30, penalty - 1] as [TimeInterval] {
            // Wiederholtes Lesen und ein „Neustart" (neu geladener Wert) starten nie erneut.
            #expect(PINAttemptPolicy.decision(
                failedAttempts: attempts, lastFailure: persisted, now: last.addingTimeInterval(offset)
            ) == .wait(penalty - offset))
        }
        #expect(PINAttemptPolicy.decision(
            failedAttempts: attempts, lastFailure: persisted, now: last.addingTimeInterval(penalty)
        ) == .allowed)
    }

    /// 5. Fehlversuch um 12:00, Uhr auf 11:00 zurück: Neustart ab 11:00, nach dem Speichern um
    /// 11:01 erlaubt (nicht erst 12:01).
    @Test func clockRollbackRestartsFromNowAndIsPersisted() {
        let noon = last
        let eleven = noon.addingTimeInterval(-3_600)
        let restart = PINAttemptPolicy.decision(failedAttempts: 5, lastFailure: noon, now: eleven)
        #expect(restart == .restartWait(from: eleven, duration: 60))
        // Ohne Speichern würde jeder Aufruf erneut neu starten; nach dem Speichern nicht mehr.
        let persisted = eleven
        for offset in [0, 10, 59] as [TimeInterval] {
            #expect(PINAttemptPolicy.decision(
                failedAttempts: 5, lastFailure: persisted, now: eleven.addingTimeInterval(offset)
            ) == .wait(60 - offset))
        }
        #expect(PINAttemptPolicy.decision(
            failedAttempts: 5, lastFailure: persisted, now: eleven.addingTimeInterval(60)
        ) == .allowed)
        // Eine weitere Rückstellung nach dem Speichern startet wieder neu, ab dem neuen „jetzt".
        let earlier = eleven.addingTimeInterval(-10)
        #expect(PINAttemptPolicy.decision(failedAttempts: 5, lastFailure: persisted, now: earlier)
            == .restartWait(from: earlier, duration: 60))
    }

    @Test func hugeCountsStayAtTheCap() {
        #expect(PINAttemptPolicy.penalty(failedAttempts: Int.max) == 3_600)
    }
}
