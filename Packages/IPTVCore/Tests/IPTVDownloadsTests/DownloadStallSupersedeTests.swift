import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Rücknahme einer Zurückstellung aus einer beendeten Netz-Epoche (B-686, ADR 0004).
///
/// **Warum es dieses Ereignis gibt:** `confirmsStall` beantwortet „hat diese Zeile ihren Rohversuch
/// verbraucht?" und bestimmt damit die Nutzdaten des Fristablaufs — die Antwort muss also **vor**
/// dem Schreibvorgang vorliegen. Genau dieser Schreibvorgang ist der Wartepunkt, in dem die Epoche
/// kippen kann; eine Prüfung vorher kann das grundsätzlich nicht sehen. Die Korrektur ist deshalb
/// eine Nachbedingung.
///
/// **Warum die Folge nicht harmlos ist:**
/// Eine zurückgestellte Zeile ist auf dem teuren Pfad nicht wählbar, und die Marke fällt erst mit
/// einem Start — den es dort nicht geben kann. Ohne Korrektur wartet sie bis zur nächsten
/// unbeschränkten Netzlage, auf einem dauerhaft mobil genutzten Gerät also unbegrenzt.
///
/// **Was hier NICHT geprüft werden kann:** der Auslöser selbst, also ein Epochenwechsel exakt
/// während des Registry-Schreibvorgangs. Die Harness nutzt die echte Registry, und Tore gibt es nur
/// an Resolver, Transport-`begin`, Synthesizer und Frist — keines am Schreibvorgang. Geprüft sind
/// die Tabellenzeilen samt Abweisung überall sonst, die Wirkung an der Zeile und die
/// wiederhergestellte Wählbarkeit.
@Suite struct DownloadStallSupersedeTests {

    // MARK: - Die Tabellenzeilen

    @Test func theCorrectionIsAcceptedWhileTheRowStillWaits() {
        // **Beide Zustände, weil die Korrektur mit dem terminalen Ereignis wettläuft:** Kommt sie
        // vor `taskCancelled`, steht die Zeile noch in `preempting`; kommt sie danach, bereits in
        // `queued`. Genau deshalb braucht sie keine Reihenfolge-Zusage — und genau deshalb ist sie
        // ungebunden: Eine versuchsgebundene Korrektur prallte im zweiten Fall als `staleAttempt`
        // ab, also ausgerechnet dann, wenn sie gebraucht wird.
        for (status, attempt) in [(DownloadStatus.preempting, UUID()), (.queued, nil)] {
            let result = DownloadTransition.outcome(
                from: status, currentAttemptID: attempt, event: .cellularStallSuperseded
            )
            guard case let .accepted(corrected) = result else {
                Issue.record("Die Korrektur muss aus \(status.rawValue) ankommen.")
                continue
            }
            // Selbstübergang: Sie nimmt eine Tatsache zurück, sie bewegt die Zeile nicht.
            #expect(corrected.nextStatus == status)
            // `.keep` und nicht `.clear`: In `preempting` lebt der Versuch noch und sein Abbruch ist
            // unterwegs — ihm hier die Kennung zu nehmen zerstörte das Ziel seines Terminalereignisses.
            #expect(corrected.attemptAction == .keep)
            #expect(corrected.failureReason == nil)
        }
    }

    @Test func theCorrectionIsRejectedInEveryOtherState() {
        // **Erschöpfend über alle Zustände statt einer Stichprobe** — das ist die eigentliche
        // Sicherung des Ereignisses: Sobald die Zeile das Warten verlässt, löscht die Nachbedingung
        // die Marke ohnehin selbst. Eine später eintreffende Korrektur könnte dort nur noch eine
        // frisch verdiente Zurückstellung treffen, und die Tabelle weist sie deshalb ab.
        let waiting: Set<DownloadStatus> = [.queued, .preempting]
        for status in DownloadStatus.allCases where !waiting.contains(status) {
            let result = DownloadTransition.outcome(
                from: status, currentAttemptID: UUID(), event: .cellularStallSuperseded
            )
            guard case .rejected = result else {
                Issue.record("Die Korrektur darf in \(status.rawValue) nicht ankommen.")
                continue
            }
        }
    }

    // MARK: - Die Einordnung des Ereignisses

    @Test func theCorrectionObservesTheEpochAndNotAnAttempt() {
        // Ungebunden, und das ist keine Bequemlichkeit: Die Aussage „diese Zurückstellung gehört
        // einem Netz, in dem das Gerät nicht mehr ist" gilt der Zeile als Ganzes. Sie kann auch
        // nicht veralten — Epochen sind Einmalkennungen, „ist nicht mehr dieselbe" wird nie wieder
        // falsch.
        #expect(DownloadEvent.cellularStallSuperseded.attemptID == nil)
        // Sie behauptet keine Datei — sie nimmt nur eine Marke zurück.
        #expect(DownloadEvent.cellularStallSuperseded.assertedArtifacts.isEmpty)
    }

    // MARK: - Die Wirkung an der Zeile

    @Test func theCorrectionTakesTheMarkOffAndLeavesTheRowWhereItIs() async throws {
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        try await harness.stallOnCellular(row.id)

        let corrected = try await harness.registry.apply(.cellularStallSuperseded, to: row.id)
        #expect(corrected.accepted)
        let snapshot = try #require(corrected.snapshot)
        #expect(snapshot.cellularStalled == false)
        // Sie nimmt die Marke zurück und sonst nichts: kein Zustandswechsel, kein Fehlergrund.
        #expect(snapshot.status == .queued)
        #expect(snapshot.failureReason == nil)
    }

    @Test func theCorrectedRowIsSelectableOnTheExpensivePathAgain() async throws {
        // **Der eigentliche Punkt des ganzen Eintrags.** Ohne die Korrektur ist die Zeile auf dem
        // teuren Pfad nicht wählbar (s. `aStalledRowIsSkippedOnTheExpensivePathAndRunsAgainOnWiFi`),
        // und weil die Marke erst mit einem Start fällt, wartet sie dort unbegrenzt. Nach der
        // Korrektur läuft sie **roh** an — die frische Epoche hat für sie noch nichts bezahlt.
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        try await harness.stallOnCellular(row.id)

        let blocked = try await harness.registry.claimNextRunnable(networkClass: .expensive)
        guard case .idle = blocked else {
            Issue.record("Vorbedingung verfehlt: Die zurückgestellte Zeile darf zunächst nicht laufen.")
            return
        }

        _ = try await harness.registry.apply(.cellularStallSuperseded, to: row.id)

        let afterCorrection = try await harness.registry.claimNextRunnable(networkClass: .expensive)
        guard case let .claimed(claimed) = afterCorrection else {
            Issue.record("Nach der Korrektur muss dieselbe Zeile auf dem teuren Pfad starten dürfen.")
            return
        }
        #expect(claimed.id == row.id)
        #expect(claimed.status == .preparing)
        #expect(claimed.cellularStalled == false)
    }

    // MARK: - Die Nachbedingung prüft nur, was gelandet IST

    @Test func aRejectedWriteNeverTakesTheMarkOffALegitimatelyStalledRow() async throws {
        // **Die Bedingung `accepted` ist die halbe Regel**: `DownloadRegistry.apply`
        // füllt `snapshot` auch im `rejected`-Zweig mit der aktuellen Zeile. Ohne diese Bedingung
        // genügte irgendein verspätetes, abprallendes Ereignis, um eine **legitim**
        // zurückgestellte Zeile freizugeben — aus der Nachbedingung würde der Rundumschlag beim
        // Epochenwechsel, den ADR 0004 begründet verwirft.
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        try await harness.stallOnCellular(row.id)
        let stalled = try #require(try await harness.snapshot(row.id))
        #expect(stalled.cellularStalled)

        // Die frische Epoche des Koordinators würde dieser Zeile einen Versuch zugestehen — die
        // zweite Hälfte der Bedingung ist also erfüllt und allein `accepted` entscheidet.
        let rejected = DownloadApplyResult(
            accepted: false, rejection: .notApplicable,
            snapshot: stalled, fromStatus: stalled.status
        )
        await harness.coordinator.settleAndDropStallFromEndedEpoch(rejected, to: row.id)

        let untouched = try #require(try await harness.snapshot(row.id))
        #expect(untouched.cellularStalled)
    }

    @Test func anAcceptedWriteWithAStaleMarkIsCorrected() async throws {
        // Die Gegenprobe, ohne die der Test darüber zu viel verspräche: Dieselbe Zeile, dieselbe
        // Epoche, nur ein **angenommener** Schreibvorgang — und die Marke fällt.
        let harness = try DownloadHarness()
        let row = try await harness.enqueue(allowsCellular: true)
        try await harness.stallOnCellular(row.id)
        let stalled = try #require(try await harness.snapshot(row.id))

        let accepted = DownloadApplyResult(
            accepted: true, rejection: nil,
            snapshot: stalled, fromStatus: stalled.status
        )
        await harness.coordinator.settleAndDropStallFromEndedEpoch(accepted, to: row.id)

        let corrected = try #require(try await harness.snapshot(row.id))
        #expect(corrected.cellularStalled == false)
        #expect(corrected.status == .queued)
    }

    // MARK: - Der echte Korrekturpfad, deterministisch

    @Test func aSynthesizedFailureFromAnEndedEpochDoesNotStallTheRow() async throws {
        // **Der einzige Weg dieser Klasse, der sich ohne Naht im Kern erzwingen lässt** — und
        // deshalb der wichtigste Test hier: Bei `handleTransferFailed` stammt die Veraltung nicht
        // aus dem Millisekunden-Fenster des Schreibvorgangs, sondern aus dem minutenalten Versuch.
        // Der Netzwechsel dazwischen ist gewöhnlicher Ablauf, kein Rennen.
        //
        // Ohne die Nachbedingung an den Schreibtüren setzt `handleTransferFailed` hier die Marke
        // (`stallsInsteadOfFailing` entscheidet allein aus `cellularSynthesized`, ohne die Epoche
        // je zu fragen) — und die Zeile wartet in einem Netz auf WLAN, das ihr gerade einen
        // frischen Rohversuch schuldet.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift schon am ERSTEN Start — kein roher Vorlauf mehr nötig.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: "http://203.0.113.7:15001/stream/1.mkv")
        ])
        await harness.synthesizer.setResult("64:ff9b::cb00:7107")

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Der Heilversuch läuft") {
            (try? await harness.snapshot(row.id))?.cellularSynthesized == true
        }
        let healed = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        // **Die Epoche wechselt, während der synthetisierte Versuch läuft.** Der Umweg über
        // `.offline` ist Absicht: `teuer → frei → teuer` würde zusätzlich die Pflicht-Neustart-Regel
        // auslösen und damit eine zweite Ursache in den Test tragen.
        await harness.coordinator.networkClassChanged(.offline)
        await harness.coordinator.networkClassChanged(.expensive)

        harness.transport.emit(.transferFailed(attemptID: healed, reason: .transferFailed))

        await waitUntil("Die Zeile ist zurück in der Warteschlange") {
            (try? await harness.snapshot(row.id))?.status == .queued
        }
        let afterFailure = try #require(try await harness.snapshot(row.id))
        // **Der Kern des Eintrags:** Das Scheitern gehörte einem Netz, das es nicht mehr gibt. Die
        // frische Epoche hat für diese Zeile nichts bezahlt, ihr Rohversuch steht ihr noch zu.
        #expect(afterFailure.cellularStalled == false)
        #expect(afterFailure.failureReason == nil)
    }
}
