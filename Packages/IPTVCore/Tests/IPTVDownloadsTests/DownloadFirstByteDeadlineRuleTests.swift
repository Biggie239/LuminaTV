import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Erste-Byte-Frist und ihr sichtbarer Rückfall (B-676, PR A).
///
/// **Was hier bewiesen werden muss, und warum genau das:** Am Gerät ist belegt, dass der
/// Hintergrunddienst im NAT64-Mobilfunknetz eine IPv4-Literal-Adresse nie verbindet — kein Paket
/// erreicht die Gegenstelle, kein Ereignis erreicht die App, und ohne Frist steht die Zeile bis zur
/// 24-Stunden-Grenze aus B-682 auf „lädt". Die Frist macht daraus nach rund einer Minute eine
/// ehrliche Auskunft.
///
/// **Diese Suite prüft die Regel**: welche Übergänge die abgelaufene Frist auslöst, was die Marke
/// an der Zeile bedeutet und wie die Auswahl sie liest. Die Überwachung selbst — wann sie scharf
/// wird, wann sie erlischt, was ihr Ablauf tatsächlich anrichtet — steht in
/// `DownloadFirstByteDeadlineWatchTests`. Eigener Typschnitt, damit beide lesbar bleiben.
@Suite struct DownloadFirstByteDeadlineRuleTests {

    // MARK: - Die Tabellenzeile

    @Test func theExpiredDeadlineStopsATransferLikeAPreemption() {
        // **Derselbe Ausgang wie bei der Verdrängung, und das ist Absicht:** Der Abbruch ist erst
        // angefordert, die Versuchskennung bleibt bis zum terminalen Ereignis, und die Zeile kehrt
        // danach in die Warteschlange zurück statt zu scheitern. Ein eigener Zielzustand hätte eine
        // zweite Übergangsfamilie erzeugt, für die niemand alle Nachbarfälle durchdenkt.
        let attempt = UUID()
        let result = DownloadTransition.outcome(
            from: .downloading, currentAttemptID: attempt,
            event: .firstByteDeadlineExpired(attemptID: attempt, confirmsStall: true)
        )
        guard case let .accepted(expired) = result else {
            Issue.record("Ein laufender Transfer muss auf die abgelaufene Frist reagieren.")
            return
        }
        #expect(expired.nextStatus == .preempting)
        #expect(expired.attemptAction == .keep)
        #expect(expired.failureReason == nil)
    }

    @Test func theDeadlineAlsoAppliesBeforeTheStartIsRecorded() {
        // **Die Frist wird mit dem Systemauftrag scharf, der Vermerk kommt danach.** Wird die App
        // in diesem Fenster suspendiert, läuft sie beim Fortsetzen sofort ab und findet die Zeile
        // noch in `preparing`. Ohne diese Tabellenzeile prallte sie ab, die Einmal-Frist wäre
        // verbraucht, und ein Null-Byte-Transfer hinge bis zur 24-Stunden-Grenze.
        let attempt = UUID()
        let result = DownloadTransition.outcome(
            from: .preparing, currentAttemptID: attempt,
            event: .firstByteDeadlineExpired(attemptID: attempt, confirmsStall: true)
        )
        guard case let .accepted(expired) = result else {
            Issue.record("Auch ein noch nicht vermerkter Start muss auf die Frist reagieren.")
            return
        }
        #expect(expired.nextStatus == .preempting)
        #expect(expired.attemptAction == .keep)
    }

    @Test func theDeadlineAppliesToNoOtherState() {
        // Überall sonst prallt sie an der Tür ab, statt einen fremden Übergang zu erzwingen.
        let attempt = UUID()
        for status in DownloadStatus.allCases where status != .downloading && status != .preparing {
            let result = DownloadTransition.outcome(
                from: status, currentAttemptID: attempt,
                event: .firstByteDeadlineExpired(attemptID: attempt, confirmsStall: true)
            )
            #expect(result == .rejected(.notApplicable), "Zustand \(status.rawValue)")
        }
    }

    @Test func aLateStartRecordDoesNotUnseatARevivedTransfer() {
        // Der Nachbarfall der beiden Zeilen oben: Nimmt die Frist ihre Zurückstellung im Fenster
        // zurück, steht die Zeile schon auf `downloading`, wenn der Vermerk endlich eintrifft. Ihn
        // abzuweisen hieße, ihn als „die Zeile ist weitergezogen" zu lesen — und der Aufrufer
        // bräche daraufhin einen gesunden Transfer ab.
        let attempt = UUID()
        let result = DownloadTransition.outcome(
            from: .downloading, currentAttemptID: attempt,
            event: .taskStarted(attemptID: attempt, expectedByteCount: nil)
        )
        guard case let .accepted(recorded) = result else {
            Issue.record("Der nachgereichte Startvermerk muss idempotent durchgehen.")
            return
        }
        #expect(recorded.nextStatus == .downloading)
        #expect(recorded.attemptAction == .keep)
    }

    // MARK: - Die Übergänge an der einen Tür

    @Test func theExpiredDeadlineMarksTheRowAndTheCancellationMakesItWaitVisibly() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        let attemptID = UUID()
        _ = try await harness.registry.apply(.claimed(attemptID: attemptID), to: row.id)
        _ = try await harness.registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: nil), to: row.id
        )

        let expired = try await harness.registry.apply(
            .firstByteDeadlineExpired(attemptID: attemptID, confirmsStall: true), to: row.id
        )
        #expect(expired.accepted)
        // Der Abbruch ist erst angefordert — die Versuchskennung bleibt, bis der Transport ihn
        // beendet meldet. Dieselbe Ordnung wie bei der Verdrängung.
        #expect(expired.snapshot?.status == .preempting)
        #expect(expired.snapshot?.cellularStalled == true)

        let cancelled = try await harness.registry.apply(
            .taskCancelled(attemptID: attemptID), to: row.id
        )
        let waiting = try #require(cancelled.snapshot)
        #expect(waiting.status == .queued)
        #expect(waiting.currentAttemptID != nil)
        // **Die Marke überlebt den Weg zurück in die Warteschlange** — sonst wäre die Zeile sofort
        // wieder startbar, und aus dem sichtbaren Rückfall würde eine Schleife aus
        // 60-Sekunden-Versuchen.
        #expect(waiting.cellularStalled)
        #expect(waiting.failureReason == nil)
    }

    @Test func aFreshClaimClearsTheStallMarker() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        try await harness.stallOnCellular(row.id)

        // Ein neuer Anlauf ist eine neue Aussage über diese Zeile: Die Marke gehörte zum vorigen
        // Versuch und darf ihn nicht überleben.
        let claim = try await harness.registry.apply(.claimed(attemptID: UUID()), to: row.id)
        #expect(claim.snapshot?.status == .preparing)
        #expect(claim.snapshot?.cellularStalled == false)
    }

    // MARK: - Die Auswahl übergeht die zurückgestellte Zeile nur auf dem teuren Pfad

    @Test func aStalledRowIsSkippedOnTheExpensivePathAndRunsAgainOnWiFi() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        try await harness.stallOnCellular(row.id)

        let onCellular = try await harness.registry.claimNextRunnable(networkClass: .expensive)
        guard case let .idle(reason, shape) = onCellular else {
            Issue.record("Die zurückgestellte Zeile wurde auf dem teuren Pfad erneut beansprucht.")
            return
        }
        #expect(reason == .noneRunnable)
        #expect(shape.queued == 1)
        #expect(shape.runnable == 0)

        let onWiFi = try await harness.registry.claimNextRunnable(networkClass: .unrestricted)
        guard case let .claimed(claimed) = onWiFi else {
            Issue.record("Im WLAN muss dieselbe Zeile sofort wieder starten dürfen.")
            return
        }
        #expect(claimed.status == .preparing)
        #expect(claimed.cellularStalled == false)
    }
}
