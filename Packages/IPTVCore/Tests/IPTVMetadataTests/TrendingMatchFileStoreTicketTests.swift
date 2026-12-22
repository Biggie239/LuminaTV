import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// Die Reihenfolgen eines App-Resets gegen den Datei-Actor (Muster `CatalogHeroFileStoreTicketTests`).
/// R = Ruhigstellung (`invalidateTickets` kehrt zurück), L = Löschen des Ordners, F = Freigabe der
/// Reset-Sperre.
@Suite("TrendingMatchFileStore · Tickets")
struct TrendingMatchFileStoreTicketTests {
    private func makeStore() -> (store: TrendingMatchFileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "trending-match-ticket-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (TrendingMatchFileStore(directoryURL: directory), directory)
    }

    private var record: TrendingMatchRecord { TrendingMatchTestSupport.record() }

    @Test func einLaufendesSchreibenIstFertigBevorRZurueckkehrt() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let keys = (0..<20).map { _ in TrendingMatchTestSupport.key() }
        let content = record

        let writes = Task {
            for key in keys {
                _ = try? await store.write(record: content, key: key, ticket: ticket)
            }
        }
        await store.invalidateTickets()                       // R
        try? FileManager.default.removeItem(at: directory)    // L
        await writes.value                                    // Nachzügler mit altem Ticket

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func altesTicketNachRVorFWirdAbgelehnt() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let gate = ActivityQuiesce()

        await store.invalidateTickets()
        gate.engage(.resetInProgress)
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: TrendingMatchTicketRevoked.self) {
                try await store.write(record: record, key: TrendingMatchTestSupport.key(), ticket: ticket)
            }
        }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func altesTicketNachFWirdAbgelehnt() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let gate = ActivityQuiesce()

        gate.engage(.resetInProgress)
        await store.invalidateTickets()
        gate.release()
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: TrendingMatchTicketRevoked.self) {
                try await store.write(record: record, key: TrendingMatchTestSupport.key(), ticket: ticket)
            }
        }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// Das aktuelle Ticket allein trägt nicht: Ist die Reset-Sperre zu, schreibt auch ein gültiges
    /// Ticket nichts (`ResetGate`).
    @Test func eineGeschlosseneResetSperreLehntAuchEinGueltigesTicketAb() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let gate = ActivityQuiesce()

        gate.engage(.resetInProgress)
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: ActivityQuiesced.self) {
                try await store.write(record: record, key: TrendingMatchTestSupport.key(), ticket: ticket)
            }
        }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func neuesTicketNachFSchreibtNormal() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = TrendingMatchTestSupport.key()

        await store.invalidateTickets()
        try await store.write(record: record, key: key, ticket: await store.currentTicket())

        #expect(await store.read(key: key) != nil)
    }
}
