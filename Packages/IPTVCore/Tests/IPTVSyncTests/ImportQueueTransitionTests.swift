import Testing
import Foundation
@testable import IPTVSync

/// Tests für die reine Übergangslogik der sequenziellen Import-Warteschlange (B-520, Option A).
/// `ImportQueueTransition` kennt keinen echten Importer/UI — deckt nur „erste/nächste Quelle
/// ziehen" und die 1-basierte Positionsberechnung für die Kopfzeile „Quelle X von N" ab.
@Suite struct ImportQueueTransitionTests {
    private func makeSource(displayName: String) -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .m3uURL, displayName: displayName, credentialRef: nil, createdAt: .now)
    }

    @Test func startSplitsFirstFromRemaining() {
        let a = makeSource(displayName: "A")
        let b = makeSource(displayName: "B")
        let result = ImportQueueTransition.start(sources: [a, b])
        #expect(result?.current == a)
        #expect(result?.remaining == [b])
    }

    @Test func startReturnsNilForEmptyQueue() {
        #expect(ImportQueueTransition.start(sources: []) == nil)
    }

    @Test func advancePullsNextAndShrinksRemaining() {
        let b = makeSource(displayName: "B")
        let c = makeSource(displayName: "C")
        let result = ImportQueueTransition.advance(remaining: [b, c])
        #expect(result?.next == b)
        #expect(result?.remaining == [c])
    }

    @Test func advanceReturnsNilWhenQueueIsEmpty() {
        #expect(ImportQueueTransition.advance(remaining: []) == nil)
    }

    @Test func positionComputesOneBasedIndex() {
        #expect(ImportQueueTransition.position(total: 3, remainingCount: 2).index == 1)
        #expect(ImportQueueTransition.position(total: 3, remainingCount: 0).index == 3)
    }

    // MARK: - W6: Abschlussbilanz (Produktentscheidung des Users, Option A)

    @Test func summaryPhaseIsNilForASingleSourceRun() {
        // Bei nur einer Quelle bleibt das bisherige Verhalten (.finished/.failed) — keine Bilanz.
        let failure = ImportQueueFailure(displayName: "Testanbieter B x", reason: "Zeitüberschreitung")
        #expect(ImportQueueTransition.summaryPhase(total: 1, failures: [failure]) == nil)
    }

    @Test func summaryPhaseIsNilWhenEverythingSucceeded() {
        // Mehrteilige Warteschlange, aber KEIN Fehlschlag — bisheriges Verhalten bleibt.
        #expect(ImportQueueTransition.summaryPhase(total: 3, failures: []) == nil)
    }

    @Test func summaryPhaseBuildsBalanceForMultiSourceRunWithFailures() {
        let failure = ImportQueueFailure(displayName: "Testanbieter B x", reason: "Zeitüberschreitung")
        let summary = ImportQueueTransition.summaryPhase(total: 3, failures: [failure])
        #expect(summary?.succeededCount == 2)
        #expect(summary?.total == 3)
        #expect(summary?.failures == [failure])
    }

    @Test func summaryPhaseHandlesAllFailingInAMultiSourceRun() {
        let failures = [
            ImportQueueFailure(displayName: "A", reason: "Fehler A"),
            ImportQueueFailure(displayName: "B", reason: "Fehler B")
        ]
        let summary = ImportQueueTransition.summaryPhase(total: 2, failures: failures)
        #expect(summary?.succeededCount == 0)
        #expect(summary?.total == 2)
    }

    // MARK: - W7: Teilfehler als Teilerfolg (Produktentscheidung des Users, Option A)

    @Test func summaryPhaseBuildsBalanceForPartialFailuresOnly() {
        // Mehrteilige Warteschlange, KEIN harter Fehlschlag, aber ein Teilfehler — soll TROTZDEM
        // eine Bilanz zeigen (vorher: nur bei mindestens einem harten Fehlschlag).
        let partialFailure = ImportQueuePartialFailure(displayName: "Testanbieter B x", affectedAreas: "Serien")
        let summary = ImportQueueTransition.summaryPhase(total: 3, failures: [], partialFailures: [partialFailure])
        #expect(summary?.succeededCount == 3)
        #expect(summary?.total == 3)
        #expect(summary?.failures.isEmpty == true)
        #expect(summary?.partialFailures == [partialFailure])
    }

    @Test func summaryPhaseMixesHardAndPartialFailures() {
        let failure = ImportQueueFailure(displayName: "A", reason: "Zeitüberschreitung")
        let partialFailure = ImportQueuePartialFailure(displayName: "B", affectedAreas: "Filme (VOD)")
        let summary = ImportQueueTransition.summaryPhase(
            total: 3,
            failures: [failure],
            partialFailures: [partialFailure]
        )
        #expect(summary?.failures == [failure])
        #expect(summary?.partialFailures == [partialFailure])
        #expect(summary?.succeededCount == 2)
    }

    @Test func summaryPhaseIsNilWhenBothListsAreEmpty() {
        // Mehrteilige Warteschlange, ALLES sauber (keine harten Fehlschläge, keine Teilfehler) —
        // bisheriges Verhalten (.finished für die letzte Quelle) bleibt unverändert.
        #expect(ImportQueueTransition.summaryPhase(total: 3, failures: [], partialFailures: []) == nil)
    }

    @Test func summaryPhaseIsNilForASingleSourceRunEvenWithPartialFailures() {
        // Einzelquelle (total <= 1) → immer nil, egal welche Listen (der bestehende
        // `.finished`-Pfad zeigt Teilfehler bereits selbst über `partialFailureSummary`).
        let partialFailure = ImportQueuePartialFailure(displayName: "Testanbieter B x", affectedAreas: "Serien")
        #expect(ImportQueueTransition.summaryPhase(total: 1, failures: [], partialFailures: [partialFailure]) == nil)
        #expect(ImportQueueTransition.summaryPhase(total: 0, failures: [], partialFailures: [partialFailure]) == nil)
    }

    @Test func importQueueSummaryDefaultsPartialFailuresToEmpty() {
        // Init-Default hält bestehende Aufrufer/Tests grün, die partialFailures nicht angeben.
        let summary = ImportQueueSummary(succeededCount: 2, total: 3, failures: [])
        #expect(summary.partialFailures.isEmpty)
    }
}
