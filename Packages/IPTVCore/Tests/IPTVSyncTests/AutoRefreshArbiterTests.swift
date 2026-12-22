import Foundation
import Testing
@testable import IPTVSync

/// Der Arbiter entscheidet, ob JETZT ein automatischer Import starten darf (B-773/B-774,
/// Plan §3.2). Jeder Test baut sich eine eigene `ImportActivityRegistry`-Instanz statt des
/// prozessweiten Singletons (Muster `ImportActivityGateTests.swift:49`) und reicht eine feste Uhr
/// herein statt einer echten Wartezeit auf die Frist.
@Suite struct AutoRefreshArbiterTests {
    private let rearmInterval: TimeInterval = 3_600

    /// Die vier Verschachtelungen aus `ImportActivityGateTests.swift:95-128`, übertragen auf den
    /// Arbiter: Ein Import, der komplett zwischen Ticket und `claim` lief, darf den Start nicht
    /// durchlassen — sonst wäre die gelesene Zeit wertlos.
    @Test func aCompletedImportBetweenTicketAndClaimBlocksTheStart() {
        let registry = ImportActivityRegistry()
        let arbiter = AutoRefreshArbiter(registry: registry, rearmInterval: rearmInterval)
        let sourceID = UUID()

        let ticket = arbiter.beginEvaluation(sourceID: sourceID)
        // Ein manueller Import läuft dazwischen komplett durch.
        registry.begin(sourceID: sourceID)
        registry.end(sourceID: sourceID)

        #expect(arbiter.claim(ticket, now: Date(timeIntervalSince1970: 0)) == false)
    }

    @Test func anUndisturbedTicketMayClaimExactlyOnce() {
        let arbiter = AutoRefreshArbiter(registry: ImportActivityRegistry(), rearmInterval: rearmInterval)
        let sourceID = UUID()
        let now = Date(timeIntervalSince1970: 0)

        let firstWindow = arbiter.beginEvaluation(sourceID: sourceID)
        #expect(arbiter.claim(firstWindow, now: now) == true)

        // Zweites iPad-Fenster zieht unabhängig ein eigenes Ticket unmittelbar danach — es darf
        // nicht ebenfalls starten (Lehre `PlaylistResumeDecider.swift:42-49`).
        let secondWindow = arbiter.beginEvaluation(sourceID: sourceID)
        #expect(arbiter.claim(secondWindow, now: now) == false)
    }

    @Test func afterTheRearmIntervalTheSameSourceMayClaimAgain() {
        let arbiter = AutoRefreshArbiter(registry: ImportActivityRegistry(), rearmInterval: rearmInterval)
        let sourceID = UUID()
        let firstAttempt = Date(timeIntervalSince1970: 0)

        #expect(arbiter.claim(arbiter.beginEvaluation(sourceID: sourceID), now: firstAttempt) == true)

        let stillWithinFrist = firstAttempt.addingTimeInterval(rearmInterval - 1)
        #expect(arbiter.claim(arbiter.beginEvaluation(sourceID: sourceID), now: stillWithinFrist) == false)

        let afterFrist = firstAttempt.addingTimeInterval(rearmInterval)
        #expect(arbiter.claim(arbiter.beginEvaluation(sourceID: sourceID), now: afterFrist) == true)
    }

    /// B-985: Eine jüngere Bewertung derselben Quelle überholt die ältere. Die ältere ist nicht mehr die jüngste und darf nicht
    /// mehr starten, auch wenn sie zuerst zurückkehrt; andere Quellen bleiben unberührt. Rot: `isLatest` in `claim` weglassen.
    @Test func aNewerEvaluationSupersedesTheOlderOneOfTheSameSource() {
        let arbiter = AutoRefreshArbiter(registry: ImportActivityRegistry(), rearmInterval: rearmInterval)
        let sourceID = UUID()
        let older = arbiter.beginEvaluation(sourceID: sourceID)
        let other = arbiter.beginEvaluation(sourceID: UUID())
        let newer = arbiter.beginEvaluation(sourceID: sourceID)
        #expect(!arbiter.isLatest(older) && arbiter.isLatest(newer) && arbiter.isLatest(other))
        #expect(arbiter.claim(older, now: Date(timeIntervalSince1970: 0)) == false, "die ältere Bewertung startet nicht")
        #expect(arbiter.claim(newer, now: Date(timeIntervalSince1970: 0)) == true, "die Frist ist dabei nicht verbraucht")
    }

    /// B-985: Die Verdrängung gilt nur im selben Zusammenhang (Fenster). Eine Bewertung eines anderen Fensters
    /// oder des Wechsel-Auslösers (`nil`) verdrängt sie nicht. Rot: den Zusammenhang aus dem Schlüssel nehmen.
    @Test func evaluationsOfOtherContextsDoNotSupersedeEachOther() {
        let arbiter = AutoRefreshArbiter(registry: ImportActivityRegistry(), rearmInterval: rearmInterval)
        let sourceID = UUID()
        let windowA = UUID()
        let switchTrigger = arbiter.beginEvaluation(sourceID: sourceID)
        let inWindowA = arbiter.beginEvaluation(sourceID: sourceID, context: windowA)
        let inWindowB = arbiter.beginEvaluation(sourceID: sourceID, context: UUID())
        #expect(arbiter.isLatest(switchTrigger) && arbiter.isLatest(inWindowA) && arbiter.isLatest(inWindowB))
        let newerInWindowA = arbiter.beginEvaluation(sourceID: sourceID, context: windowA)
        #expect(!arbiter.isLatest(inWindowA) && arbiter.isLatest(newerInWindowA) && arbiter.isLatest(switchTrigger))
    }

    /// B-985: Wurde die Frage für eine Quelle gezeigt, nachdem eine Bewertung begann, sieht diese das, auch aus
    /// einem anderen Zusammenhang; eine danach begonnene Bewertung nicht. Rot: `noteOfferPresented` nicht zählen.
    @Test func anOfferShownAfterAnEvaluationBeganIsVisibleToIt() {
        let arbiter = AutoRefreshArbiter(registry: ImportActivityRegistry(), rearmInterval: rearmInterval)
        let sourceID = UUID()
        let switchTrigger = arbiter.beginEvaluation(sourceID: sourceID)
        #expect(!arbiter.hasOfferSince(switchTrigger))
        arbiter.noteOfferPresented(sourceID: sourceID) // die Fensterprüfung hat die Frage gezeigt
        #expect(arbiter.hasOfferSince(switchTrigger), "der verspätete Wechsel-Rücklauf zeigt sie nicht noch einmal")
        #expect(!arbiter.hasOfferSince(arbiter.beginEvaluation(sourceID: sourceID, context: UUID())))
        #expect(!arbiter.hasOfferSince(arbiter.beginEvaluation(sourceID: UUID())), "andere Quellen unberührt")
    }

    @Test func rearmIntervalAppliesPerSourceIndependently() {
        let arbiter = AutoRefreshArbiter(registry: ImportActivityRegistry(), rearmInterval: rearmInterval)
        let first = UUID()
        let second = UUID()
        let now = Date(timeIntervalSince1970: 0)

        #expect(arbiter.claim(arbiter.beginEvaluation(sourceID: first), now: now) == true)
        // Die Frist von `first` verbraucht die von `second` nicht mit.
        #expect(arbiter.claim(arbiter.beginEvaluation(sourceID: second), now: now) == true)
    }

    /// Ein Import einer ANDEREN Quelle, der zwischen Ticket und `claim` läuft, darf den Start
    /// dieser Quelle nicht blockieren — der Scan-Token ist je Quelle gekeyt (`ImportActivityRegistry`).
    @Test func anUnrelatedSourcesImportDoesNotBlockThisTicket() {
        let registry = ImportActivityRegistry()
        let arbiter = AutoRefreshArbiter(registry: registry, rearmInterval: rearmInterval)
        let watchedSource = UUID()
        let unrelatedSource = UUID()

        let ticket = arbiter.beginEvaluation(sourceID: watchedSource)
        registry.begin(sourceID: unrelatedSource)
        registry.end(sourceID: unrelatedSource)

        #expect(arbiter.claim(ticket, now: Date(timeIntervalSince1970: 0)) == true)
    }
}
