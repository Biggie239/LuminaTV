import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Naht zwischen heissem Pfad und Anzeige (B-678).
///
/// **Der Kern der Sache in einem Satz:** Die Anzeige wird fein bedient, die Datenbank grob — und
/// zwar so, dass unterhalb der groben Schwelle weder ein Aktor-Wechsel noch ein Schreibvorgang
/// passiert. Genau dieser Pfad war als Ursache des Stotterns vermessen.
@Suite struct DownloadProgressPublishTests {

    private struct AttemptNotStarted: Error {}

    private func startDownloading(
        _ harness: DownloadHarness
    ) async throws -> (row: DownloadSnapshot, attempt: UUID) {
        let row = try await harness.enqueue()
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.schedulePass()
        var attemptID: UUID?
        await waitUntil("Download startet") {
            guard let snapshot = try? await harness.snapshot(row.id),
                  snapshot.status == .downloading else { return false }
            attemptID = snapshot.currentAttemptID
            return true
        }
        guard let attempt = attemptID else { throw AttemptNotStarted() }
        return (row, attempt)
    }

    /// **Die Anzeige bekommt Stände, die die Datenbank nie sieht.** Zwanzig Megabyte in
    /// Ein-Megabyte-Schritten: Der Balken bewegt sich zwanzigmal, geschrieben wird davon nichts —
    /// die Schreibschwelle liegt bei fünfzig Megabyte.
    @Test func theBarMovesWhileTheDatabaseStaysQuiet() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (row, attempt) = try await startDownloading(harness)
        let schritt = DownloadPolicy.progressDisplayDelta

        for stufe in 1...20 {
            harness.transport.emit(.progressed(
                attemptID: attempt, byteCount: schritt * Int64(stufe), expectedByteCount: nil
            ))
        }
        await waitUntil("zwanzig Anzeige-Stände") {
            await MainActor.run { harness.progress.reports.count >= 20 }
        }

        let gemeldet = await MainActor.run { harness.progress.reports }
        #expect(gemeldet.count == 20)
        #expect(gemeldet.allSatisfy { $0.attemptID == attempt })
        #expect(gemeldet.last?.bytes == schritt * 20)

        // Der erste Fortschritt eines Versuchs wird immer geschrieben (dauerhafter Beleg „Bytes
        // fliessen"). Danach nichts mehr — sonst stünde hier der zwanzigste Wert.
        let gespeichert = try await harness.snapshot(row.id)?.byteCount
        #expect(gespeichert == schritt)
    }

    /// **Unterhalb der Anzeige-Schwelle passiert gar nichts.** Sonst wäre der heisse Pfad wieder
    /// so teuer wie vorher, nur an anderer Stelle.
    @Test func reportsBelowTheDisplayDeltaAreDropped() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness)
        let schritt = DownloadPolicy.progressDisplayDelta

        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: schritt, expectedByteCount: nil
        ))
        await waitUntil("erster Stand") {
            await MainActor.run { harness.progress.reports.count >= 1 }
        }
        // Zwei Meldungen knapp unterhalb der Schwelle, dann eine darüber. Käme die mittlere durch,
        // wäre der Bezugspunkt verschoben und die letzte löste nicht mehr aus — der Endwert ist
        // damit der Beweis, nicht nur eine Momentaufnahme.
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: schritt + 1, expectedByteCount: nil
        ))
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: schritt * 2 - 1, expectedByteCount: nil
        ))
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: schritt * 2, expectedByteCount: nil
        ))
        await waitUntil("zweiter Stand") {
            await MainActor.run { harness.progress.reports.count >= 2 }
        }
        let gemeldet = await MainActor.run { harness.progress.reports.map(\.bytes) }
        #expect(gemeldet == [schritt, schritt * 2])
    }

    /// **Der Anzeige-Stand wird geräumt, wenn der Versuch endet** — an derselben Stelle wie die
    /// Fortschrittsbilanz. Ohne das bliebe nach jedem Download ein Eintrag liegen.
    @Test func theDisplayEntryIsClearedWhenTheAttemptEnds() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness)
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: DownloadPolicy.progressDisplayDelta,
            expectedByteCount: nil
        ))
        await waitUntil("Stand gemeldet") {
            await MainActor.run { harness.progress.reports.count >= 1 }
        }

        try harness.stage(attempt)
        harness.transport.emit(.fileStaged(attemptID: attempt, containerExtension: "mp4"))
        await waitUntil("Stand geräumt") {
            await MainActor.run { harness.progress.cleared.contains(attempt) }
        }
        let geraeumt = await MainActor.run { harness.progress.cleared }
        #expect(geraeumt.contains(attempt))
    }

    /// **Das Abschliessen der Bilanz räumt den Anzeige-Stand NICHT**.
    ///
    /// Beide hingen ursprünglich an derselben Stelle. Das war falsch, weil sie verschiedene
    /// Zeitpunkte brauchen: Die Bilanz muss VOR der Behandlung des terminalen Ereignisses
    /// abschliessen (sonst zählt sie in einen Nachfolger hinein), der Anzeige-Stand erst DANACH —
    /// dazwischen schreibt der Abschluss die exakte Endgrösse. Wer vorher räumt, lässt den Balken
    /// für diesen Augenblick auf den groben Datenbankstand zurückfallen; bei fünfzig Megabyte
    /// Schreibschwelle ist das ein sichtbarer Rücksprung, und VoiceOver läse dieselbe falsche Zahl.
    ///
    /// Die Verschränkung der beiden Isolationsbereiche selbst ist nicht verlässlich prüfbar —
    /// diese Trennung dagegen schon, und sie ist die Ursache.
    @Test func closingTheBalanceDoesNotClearTheDisplay() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness)
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: DownloadPolicy.progressDisplayDelta,
            expectedByteCount: nil
        ))
        await waitUntil("Stand gemeldet") {
            await MainActor.run { harness.progress.reports.count >= 1 }
        }

        await harness.coordinator.flushProgressCounters(attemptID: attempt)
        // Der Anzeige-Stand muss den Abschluss der Bilanz überleben.
        let geraeumt = await MainActor.run { harness.progress.cleared }
        #expect(geraeumt.isEmpty, "Die Bilanz hat den Anzeige-Stand mitgerissen.")

        // Und der ausdrückliche Räumweg tut, was er soll.
        await harness.coordinator.clearPublishedProgress(attemptID: attempt)
        await waitUntil("Stand geräumt") {
            await MainActor.run { harness.progress.cleared.contains(attempt) }
        }
    }

    /// **Ein fremder Versuch erreicht die Anzeige gar nicht erst**.
    ///
    /// Beim Kaltstart können gepufferte Meldungen längst toter Systemaufträge eintreffen. Sie in
    /// den Anzeige-Speicher zu lassen und ihn dann sortieren zu lassen, welcher Eintrag der
    /// wichtige ist, war der Denkfehler hinter drei Fassungen — der Speicher weiß nicht, welcher
    /// Versuch gerade an einer Zeile hängt. Der Aktor weiß es.
    @Test func reportsOfAForeignAttemptNeverReachTheDisplay() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness)
        let schritt = DownloadPolicy.progressDisplayDelta
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: schritt, expectedByteCount: nil
        ))
        await waitUntil("eigener Stand gemeldet") {
            await MainActor.run { harness.progress.reports.count >= 1 }
        }

        // Eine Handvoll Meldungen eines Versuchs, den dieser Aktor nicht führt.
        let fremd = UUID()
        for stufe in 1...5 {
            harness.transport.emit(.progressed(
                attemptID: fremd, byteCount: schritt * Int64(stufe), expectedByteCount: nil
            ))
        }
        // Danach eine eigene, damit der Test auf ein beobachtbares Ereignis warten kann statt auf
        // das Ausbleiben eines Ereignisses.
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: schritt * 2, expectedByteCount: nil
        ))
        await waitUntil("zweiter eigener Stand") {
            await MainActor.run { harness.progress.reports.count >= 2 }
        }

        let gemeldet = await MainActor.run { harness.progress.reports }
        #expect(
            gemeldet.allSatisfy { $0.attemptID == attempt },
            "Ein fremder Versuch ist in der Anzeige gelandet."
        )
    }

    /// Auch ein abgebrochener Versuch räumt seinen Stand — der Weg über das terminale Ereignis ist
    /// derselbe, und es wäre die naheliegende Lücke.
    @Test func aFailedAttemptClearsItsDisplayEntryToo() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let (_, attempt) = try await startDownloading(harness)
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: DownloadPolicy.progressDisplayDelta,
            expectedByteCount: nil
        ))
        await waitUntil("Stand gemeldet") {
            await MainActor.run { harness.progress.reports.count >= 1 }
        }

        harness.transport.emit(.transferFailed(attemptID: attempt, reason: .transferFailed))
        await waitUntil("Stand geräumt") {
            await MainActor.run { harness.progress.cleared.contains(attempt) }
        }
        let geraeumt = await MainActor.run { harness.progress.cleared }
        #expect(geraeumt.contains(attempt))
    }
}
