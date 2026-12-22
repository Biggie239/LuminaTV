import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-679 ③: die Übergangszeilen der Schreibtür — hier die reinen Funktionen, über die überhaupt
/// ein Wert in eine Zeile gelangt. Dass die Tür die Zeilen auch auslöst, belegt
/// `DownloadRegistryDoorLogTests` (B-869).
@Suite struct DownloadTransitionDiagnosticsTests {

    /// Ein Vertreter je Ereignisfall. Die Liste ist von Hand geführt, weil `DownloadEvent`
    /// Nutzdaten trägt und deshalb nicht `CaseIterable` sein kann; `diagnosticName` schaltet
    /// dafür ohne `default`, sodass ein neuer Fall den Compiler dort zwingt.
    private static let allEvents: [DownloadEvent] = [
        .userRequestedCancel, .userRequestedRemove, .userRequestedRetry,
        .claimed(attemptID: UUID()), .preempted(attemptID: UUID()),
        .preemptionRequested(attemptID: UUID()), .preemptionWithdrawn(attemptID: UUID()),
        .sourceUnavailable,
        .taskStarted(attemptID: UUID(), expectedByteCount: nil),
        .progressed(attemptID: UUID(), byteCount: 1, expectedByteCount: nil),
        .fileStaged(attemptID: UUID(), containerExtension: "mp4"),
        .transferFailed(attemptID: UUID(), reason: .timedOut),
        .taskCancelled(attemptID: UUID()),
        .stored(attemptID: UUID(), byteCount: 1),
        .storeFailed(attemptID: UUID(), reason: .storageUnavailable),
        .reconciledTaskAlive(attemptID: UUID()), .reconciledTaskMissing(attemptID: UUID()),
        .reconciledStagedFilePresent(attemptID: UUID()),
        .reconciledStagedFileMissing(attemptID: UUID()),
        .reconciledStoredFileMissing
    ]

    /// Jedes Ereignis ist im Protokoll eindeutig wiedererkennbar. Zwei Fälle mit demselben Namen
    /// wären am Gerät nicht auseinanderzuhalten.
    @Test func everyEventHasAUniqueName() {
        let names = Self.allEvents.map(\.diagnosticName)
        #expect(Set(names).count == names.count)
        for name in names {
            #expect(!name.isEmpty)
            #expect(!name.contains(" "))
            #expect(!name.contains("="))
        }
    }

    /// **Löschauftrag und Löschvollzug sind zwei verschiedene Vorgänge und heißen auch so.**
    ///
    /// Beim Bauen hatte ich beide unter `userRequestedRemove` protokolliert — `finalizeRemoval`
    /// ist aber der Vollzug einer bereits gespeicherten Absicht, keine Nutzeranforderung. Genau
    /// diese Sorte Verwechslung hat an PR 1 acht Fehler gekostet.
    @Test func removalRequestAndCompletionAreNamedApart() {
        #expect(DownloadDoorOperation.removeRow.name == "removeRow")
        #expect(DownloadDoorOperation.finalizeRemoval.name == "finalizeRemoval")
        #expect(DownloadDoorOperation.removeRow.name != DownloadDoorOperation.finalizeRemoval.name)
        #expect(
            DownloadDoorOperation.event(.userRequestedRemove).name != DownloadDoorOperation.removeRow.name
        )
    }

    /// Die beiden Löschwege betreffen die Zeile als Ganzes und behaupten deshalb keine
    /// Versuchskennung. Die Kennung, gegen die `finalizeRemoval` prüft, ist ihre Bedingung, nicht
    /// ihr Träger.
    @Test func removalOperationsCarryNoAttempt() {
        #expect(DownloadDoorOperation.removeRow.attemptID == nil)
        #expect(DownloadDoorOperation.finalizeRemoval.attemptID == nil)
        let attemptID = UUID()
        #expect(DownloadDoorOperation.event(.taskCancelled(attemptID: attemptID)).attemptID == attemptID)
    }

    /// **Die Beanspruchung trägt ihre frisch geprägte Kennung, obwohl das Ereignis „ungebunden"
    /// ist**.
    ///
    /// `DownloadEvent.attemptID` liefert für `claimed` zu Recht `nil` — es gibt noch keinen
    /// Versuch, gegen den die Tür prüfen könnte. Die Protokollzeile fragt aber, welchen Versuch
    /// der Vorgang **betrifft**, und das ist genau die geprägte Kennung. Ohne sie gäbe es keine
    /// Verbindung zwischen dieser Zeile und `dl-begun`, `dl-noStart` oder `dl-preempt`, die sich
    /// ausschließlich darüber ausweisen.
    @Test func claimingCarriesItsMintedAttemptEvenThoughTheEventIsUnbound() {
        let attemptID = UUID()
        #expect(DownloadEvent.claimed(attemptID: attemptID).attemptID == nil)
        #expect(DownloadDoorOperation.event(.claimed(attemptID: attemptID)).attemptID == attemptID)
    }

    /// Nur der Fortschritt gilt als Fortschritt — an dieser Erkennung hängt, dass die Zeile im
    /// heißen Pfad ausbleibt.
    @Test func onlyProgressCountsAsProgress() {
        #expect(DownloadDoorOperation.event(
            .progressed(attemptID: UUID(), byteCount: 1, expectedByteCount: nil)
        ).isProgress)
        #expect(!DownloadDoorOperation.removeRow.isProgress)
        #expect(!DownloadDoorOperation.finalizeRemoval.isProgress)
        for event in Self.allEvents where event.diagnosticName != "progressed" {
            #expect(!DownloadDoorOperation.event(event).isProgress)
        }
    }

    /// Ein vollzogener Übergang nennt seinen Zielzustand; ein Löschvollzug hat keinen und sagt
    /// das auch — `gone` statt eines erfundenen Zustands.
    @Test func acceptedOutcomeNamesItsTargetOrSaysGone() {
        #expect(DownloadDoorOutcome.accepted(to: .downloading).token == "accepted:downloading")
        #expect(DownloadDoorOutcome.accepted(to: nil).token == "accepted:gone")
        for status in DownloadStatus.allCases {
            #expect(DownloadDoorOutcome.accepted(to: status).token == "accepted:" + status.rawValue)
        }
    }

    /// Eine Abweisung nennt ihre Art. Fehlt sie im Ergebnis, wird keine erfunden.
    @Test func rejectedOutcomeNamesItsKindOrNone() {
        #expect(DownloadDoorOutcome.rejected(.staleAttempt).token == "rejected:staleAttempt")
        #expect(DownloadDoorOutcome.rejected(.notApplicable).token == "rejected:notApplicable")
        #expect(DownloadDoorOutcome.rejected(nil).token == "rejected:none")
    }

    /// Angenommen und abgewiesen sind im Protokoll nie zu verwechseln.
    @Test func acceptedAndRejectedTokensNeverCollide() {
        let accepted = Set(DownloadStatus.allCases.map { DownloadDoorOutcome.accepted(to: $0).token })
            .union([DownloadDoorOutcome.accepted(to: nil).token])
        let rejected: Set<String> = [
            DownloadDoorOutcome.rejected(.staleAttempt).token,
            DownloadDoorOutcome.rejected(.notApplicable).token,
            DownloadDoorOutcome.rejected(nil).token
        ]
        #expect(accepted.isDisjoint(with: rejected))
    }

    /// **Eine abgewiesene Vollzugsanfrage meldet den vorgefundenen Zustand, nicht „fort"**.
    ///
    /// `fromStatus == nil` heißt laut eigener Doku „die Zeile gibt es gar nicht mehr". Der
    /// zusammengefasste Guard meldete das auch dann, wenn die Zeile sehr wohl vorlag und nur
    /// Zustand oder Versuch nicht passten — ausgerechnet in dem Rennen, für das dieser Weg
    /// existiert: Mehrere Vollzugsstellen greifen dieselbe Löschung, eine verliert. Die
    /// Protokollzeile hätte dann eine Löschung gemeldet, die gar nicht stattgefunden hat.
    @Test func rejectedFinalizationReportsTheObservedStateInsteadOfGone() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let row = try await registry.enqueue(
            streamID: "movie-1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )

        // Die Zeile steht auf `queued`, nicht auf `removing` — der Vollzug muss abweisen.
        let result = try await registry.finalizeRemoval(id: row.id, attemptID: nil)

        #expect(!result.accepted)
        #expect(result.fromStatus == .queued)
        #expect(result.snapshot?.status == .queued)
    }

    /// Die echte Abwesenheit bleibt davon unberührt: Eine Zeile, die es nicht gibt, meldet weiter
    /// `nil` — sonst wäre die Unterscheidung nur verschoben statt gewonnen.
    @Test func finalizationOfAVanishedRowStillReportsNothing() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())

        let result = try await registry.finalizeRemoval(id: UUID(), attemptID: nil)

        #expect(!result.accepted)
        #expect(result.fromStatus == nil)
        #expect(result.snapshot == nil)
    }
}
