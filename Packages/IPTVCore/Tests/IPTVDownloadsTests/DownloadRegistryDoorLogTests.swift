import Foundation
import OSLog
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-869: Die Schreibtür der Registry schreibt ihre Protokollzeilen wirklich.
///
/// Seit dem einheitlichen Modell (2026-08-14) existierten `dl-transition` und `dl-writeFailed`
/// nur noch als Funktionen ohne Aufrufer. Die reinen Bausteine der Zeilen prüft
/// `DownloadTransitionDiagnosticsTests`; diese Suite liest das Protokoll des eigenen Prozesses
/// zurück und belegt für `apply`, `remove`, `removeIfIdle` und `finalizeRemoval`, dass die Zeile
/// auch ausgelöst wird — und dass angenommener Fortschritt bewusst stumm bleibt.
@Suite(.serialized) struct DownloadRegistryDoorLogTests {

    /// Alle Zeilen des Download-Kanals aus diesem Prozess, die die Zeilenkennung `id` tragen.
    private func lines(mentioning id: UUID, since start: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position = store.position(date: start)
        return try store.getEntries(at: position)
            .compactMap { $0 as? OSLogEntryLog }
            .filter { $0.subsystem == "de.lokalwerk.iptv" && $0.category == "IPTVDownloads.Downloads" }
            .map(\.composedMessage)
            .filter { $0.contains("id=\(id.uuidString)") }
    }

    private func makeQueued(_ registry: DownloadRegistry) async throws -> DownloadSnapshot {
        try await registry.enqueue(
            streamID: "movie-1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        )
    }

    /// Der Fall, um den es in B-869 geht: Ein gescheiterter Schreibvorgang hielt den
    /// Ereignisstrom an und blieb unsichtbar.
    @Test func aFailedWriteLeavesAWriteFailedLine() async throws {
        let start = Date()
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attemptID = UUID()
        await registry.failNextApplies(1)

        await #expect(throws: (any Error).self) {
            try await registry.apply(.claimed(attemptID: attemptID), to: queued.id)
        }

        let logged = try lines(mentioning: queued.id, since: start)
        #expect(logged.contains {
            $0.hasPrefix("dl-writeFailed")
                && $0.contains("attempt=\(attemptID.uuidString)")
                && $0.contains("event=claimed")
        })
        #expect(!logged.contains { $0.hasPrefix("dl-transition") })
    }

    @Test func anAcceptedEventLeavesATransitionLine() async throws {
        let start = Date()
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attemptID = UUID()

        let result = try await registry.apply(.claimed(attemptID: attemptID), to: queued.id)

        #expect(result.accepted)
        let logged = try lines(mentioning: queued.id, since: start)
        #expect(logged.contains {
            $0.hasPrefix("dl-transition")
                && $0.contains("event=claimed")
                && $0.contains("from=\(queued.status.rawValue)")
                && $0.contains("outcome=accepted:")
        })
    }

    @Test func aRemovalLeavesARemoveRowLine() async throws {
        let start = Date()
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)

        let result = try await registry.remove(id: queued.id)

        #expect(result.accepted)
        let logged = try lines(mentioning: queued.id, since: start)
        #expect(logged.contains {
            $0.hasPrefix("dl-transition")
                && $0.contains("event=removeRow")
                && $0.contains("outcome=accepted:gone")
        })
    }

    /// Ein wartender Versuch ist nicht „ruhend“: `removeIfIdle` weist ab, und auch die Abweisung
    /// hinterlässt genau eine Zeile.
    @Test func aRejectedIdleRemovalLeavesExactlyOneRemoveRowLine() async throws {
        let start = Date()
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)

        let result = try await registry.removeIfIdle(id: queued.id)

        #expect(!result.accepted)
        let removals = try lines(mentioning: queued.id, since: start)
            .filter { $0.hasPrefix("dl-transition") && $0.contains("event=removeRow") }
        #expect(removals.count == 1)
        #expect(removals.first?.contains("from=queued") == true)
        #expect(removals.first?.contains("outcome=rejected:notApplicable") == true)
    }

    /// Ein noch gebundener Versuch hält den Löschvollzug auf; auch die Abweisung ist eine Zeile.
    @Test func aRejectedFinalizeRemovalLeavesARejectedLine() async throws {
        let start = Date()
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: queued.id)

        let result = try await registry.finalizeRemoval(id: queued.id, attemptID: attemptID)

        #expect(!result.accepted)
        let finalizations = try lines(mentioning: queued.id, since: start)
            .filter { $0.hasPrefix("dl-transition") && $0.contains("event=finalizeRemoval") }
        #expect(finalizations.count == 1)
        #expect(finalizations.first?.contains("outcome=rejected:") == true)
    }

    /// Angenommener Fortschritt bleibt bewusst stumm (tausende Zeilen je Film); abgewiesener
    /// Fortschritt ist selten und wird protokolliert.
    @Test func onlyRejectedProgressLeavesALine() async throws {
        let start = Date()
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        let queued = try await makeQueued(registry)
        let attemptID = UUID()
        _ = try await registry.apply(.claimed(attemptID: attemptID), to: queued.id)
        _ = try await registry.apply(
            .taskStarted(attemptID: attemptID, expectedByteCount: 100), to: queued.id
        )

        let accepted = try await registry.apply(
            .progressed(attemptID: attemptID, byteCount: 10, expectedByteCount: 100), to: queued.id
        )
        let rejected = try await registry.apply(
            .progressed(attemptID: UUID(), byteCount: 20, expectedByteCount: 100), to: queued.id
        )

        #expect(accepted.accepted)
        #expect(!rejected.accepted)
        let progress = try lines(mentioning: queued.id, since: start)
            .filter { $0.hasPrefix("dl-transition") && $0.contains("event=progressed") }
        #expect(progress.count == 1)
        #expect(progress.first?.contains("outcome=rejected:") == true)
    }
}
