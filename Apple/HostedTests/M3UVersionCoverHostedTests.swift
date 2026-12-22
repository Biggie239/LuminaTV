import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVDownloads
@testable import IPTVMetadata
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die Kennungen der vorbereiteten Download-Zeilen ohne Bild.
final class CoverRows {
    var a: UUID?
    var b: UUID?
}

/// **Cover-Nachtragen der M3U-Seite an der Sperrgrenze** (B-908 P4c-2, Grenzliste): der eigene Lauf hinter dem
/// Zieltor (`artworkBackfillTask`) und sein Rücklauf bei einem Wechsel. Ausgelagert aus `M3UVersionClassHostedTests`
/// (Dateilänge); die Helfer der Suite sind dafür nicht mehr `private`.
extension M3UVersionClassHostedTests {
    /// Eine Download-Zeile ohne Bild, aber mit Anbieteradresse: Das Nachtragen würde sie ablegen.
    private func coverRow(_ container: ModelContainer, address: String, title: String, group: String) throws -> UUID {
        let row = OfflineDownload(
            streamID: address, sourceID: sourceSnapshot.id, kind: .series, displayTitle: "Folge", episodeSeriesTitle: title,
            providerArtworkURL: "https://example.invalid/\(address).jpg", groupTitle: group
        )
        let attempt = DownloadAttempt(downloadID: row.id, status: .failed)
        container.mainContext.insert(row)
        container.mainContext.insert(attempt)
        attempt.download = row
        row.currentAttemptID = attempt.attemptID
        try container.mainContext.save()
        return row.id
    }

    private func seedCovers(_ rows: CoverRows) -> (ModelContainer) throws -> Void {
        { container in
            rows.a = try coverRow(container, address: "a-1-1", title: "Serie a", group: "DE | Serien")
            rows.b = try coverRow(container, address: "b-1-1", title: "Serie b", group: "EN | Serien b")
        }
    }

    /// Frisch gesperrtes B: Nach dem Wechsel läuft für B weder Auflösung noch Bildschreiben. Mit freiem B ist der Weg
    /// derselbe und legt das Bild von B ab (Positivbeleg).
    @Test(arguments: [true, false])
    func coverNachtragenFuerFrischGesperrtesBBleibtAus(bLocked: Bool) async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let spy = SeriesDownloadSpy()
            let rows = CoverRows()
            let hosted = try await open(
                script(), keys: ["a", "b"], spy: spy, model: model, override: override, seed: seedCovers(rows)
            )
            let rowA = try #require(rows.a), rowB = try #require(rows.b)
            await settleLong { spy.storedArtworkIDs.contains(rowA) }
            #expect(spy.storedArtworkIDs.contains(rowA), "das Nachtragen läuft auf der freien Seite von A")
            let lookupsBefore = spy.artworkLookups
            if bLocked { locked.lock("EN | Serien b") }
            try pick(hosted, "b")()
            if bLocked {
                await settleLong { locked.lockedAnswers("EN | Serien b") >= 1 }
                #expect(locked.lockedAnswers("EN | Serien b") >= 1, "das Tor hat B tatsächlich gesperrt")
                #expect(spy.artworkLookups == lookupsBefore, "keine Auflösung für B")
                #expect(!spy.storedArtworkIDs.contains(rowB), "kein Bildschreiben für B")
            } else {
                await settleLong { spy.storedArtworkIDs.contains(rowB) }
                #expect(spy.storedArtworkIDs.contains(rowB), "Positivbeleg: mit freiem B läuft das Nachtragen für B")
            }
            await hosted.close()
        }
    }

    /// Wechsel mit angehaltenem Cover-Lauf von A: Nach der Freigabe verändert der Rücklauf keine Download-Zeile — bei
    /// frisch gesperrtem B bleibt alles aus, bei freiem B schreibt nur die Seite von B ihre eigene Zeile.
    @Test(arguments: [true, false])
    func coverLaufDerErsetztenSeiteSchreibtNachDemWechselNichtInFremdeZeilen(bLocked: Bool) async throws {
        try await withDebugGate(true) {
            let model = try await lockModel()
            let (locked, override) = gate()
            let spy = SeriesDownloadSpy()
            let rows = CoverRows()
            spy.holdArtworkLookups(true)
            let hosted = try await open(
                script(), keys: ["a", "b"], spy: spy, model: model, override: override, seed: seedCovers(rows)
            )
            let rowA = try #require(rows.a), rowB = try #require(rows.b)
            await settleLong { spy.heldLookupCount >= 1 }
            #expect(spy.heldLookupCount >= 1, "der Cover-Lauf von A ist nachweislich eingetreten und hängt")
            if bLocked { locked.lock("EN | Serien b") }
            try pick(hosted, "b")()
            if bLocked {
                await settleLong { locked.lockedAnswers("EN | Serien b") >= 1 }
            } else {
                await settleLong { spy.heldLookupCount >= 2 }
                #expect(spy.heldLookupCount >= 2, "auch der Lauf von B hängt nachweislich an der Bildabfrage")
            }
            // Beide Läufe (A, mit freiem B auch B) hängen an der Bildabfrage; jeder quittiert sein Ende im Nachtragen selbst.
            let endsBefore = hosted.probe.acks(.coverRun)
            let expectedRuns = bLocked ? 1 : 2
            spy.releaseArtworkLookups()
            await settleLong { hosted.probe.acks(.coverRun) >= endsBefore + expectedRuns }
            #expect(hosted.probe.acks(.coverRun) >= endsBefore + expectedRuns, "die angehaltenen Läufe sind zu Ende")
            if bLocked {
                #expect(spy.storedArtworkIDs.isEmpty, "nach dem Wechsel auf das gesperrte B wird keine Zeile verändert")
            } else {
                await settleLong { spy.storedArtworkIDs.contains(rowB) }
                #expect(spy.storedArtworkIDs.contains(rowB), "Positivbeleg: B legt seine eigene Zeile ab")
                #expect(!spy.storedArtworkIDs.contains(rowA), "der Rücklauf der ersetzten Seite schreibt A's Zeile nicht")
            }
            await hosted.close()
        }
    }

}
#endif
