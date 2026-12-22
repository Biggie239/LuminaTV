import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Die Reihenfolgen eines App-Resets gegen den Datei-Actor. R = Ruhigstellung
/// (`invalidateTickets` kehrt zurück), L = Löschen des Ordners, F = Freigabe der Reset-Sperre.
@Suite("CatalogHeroFileStore · Tickets")
struct CatalogHeroFileStoreTicketTests {
    private func makeStore() -> (store: CatalogHeroFileStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "catalog-hero-ticket-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (CatalogHeroFileStore(directoryURL: directory), directory)
    }

    private var slides: [CatalogHeroSlideModel] { [CatalogHeroTestSupport.slide("a")] }

    /// Fall A: Ein Schreiben ist entweder VOR der Rückkehr von R fertig (und wird von L
    /// gelöscht) oder wird abgelehnt. Gemessen wird die Invariante, nicht die Reihenfolge der
    /// Ankunft: Nach R und L entsteht nichts mehr.
    @Test func einLaufendesSchreibenIstFertigBevorRZurueckkehrt() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let keys = (0..<20).map { _ in CatalogHeroTestSupport.key() }
        let content = slides

        let writes = Task {
            for key in keys {
                _ = try? await store.write(slides: content, key: key, ticket: ticket)
            }
        }
        await store.invalidateTickets()                       // R
        try? FileManager.default.removeItem(at: directory)    // L
        await writes.value                                    // Nachzügler mit altem Ticket

        // Was vor R fertig wurde, hat L gelöscht; alles danach wurde abgelehnt.
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// B-980: Das Entfernen trifft genau die eine Datei und achtet dasselbe Ticket wie das Schreiben.
    @Test func entfernenTrifftNurDieEineDateiUndNurMitGueltigemTicket() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let alt = await store.currentTicket()
        let a = UUID()
        let b = UUID()
        for id in [a, b] {
            try await store.write(slides: slides, key: CatalogHeroTestSupport.key(sourceID: id), ticket: alt)
        }
        await store.remove(sourceID: a, kind: .vod, ticket: alt)
        #expect(await store.stored(sourceID: a, kind: .vod) == nil)
        #expect(await store.stored(sourceID: b, kind: .vod) != nil)

        await store.invalidateTickets()
        await store.remove(sourceID: b, kind: .vod, ticket: alt)
        #expect(await store.stored(sourceID: b, kind: .vod) != nil)
    }

    /// Mehrere Schlüssel teilen sich eine Datei: Nur der zuletzt begonnene Auftrag verändert sie. Hat er
    /// (noch) nichts verändert, zählt der ältere weiter; andere Dateien bleiben unberührt.
    @Test func einUeberholterAuftragSchreibtUndEntferntNicht() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let alt = await store.currentTicket()
        let neu = await store.currentTicket()
        let alterSchluessel = CatalogHeroTestSupport.key(sourceID: id, startGroups: "alt")
        let neuerSchluessel = CatalogHeroTestSupport.key(sourceID: id, startGroups: "neu")

        try await store.write(slides: slides, key: alterSchluessel, ticket: alt)
        try await store.write(slides: slides, key: neuerSchluessel, ticket: neu)
        await #expect(throws: CatalogHeroSuperseded()) {
            try await store.write(slides: slides, key: alterSchluessel, ticket: alt)
        }
        await store.remove(sourceID: id, kind: .vod, ticket: alt)
        #expect(await store.stored(sourceID: id, kind: .vod)?.key == neuerSchluessel)

        try await store.write(slides: slides, key: CatalogHeroTestSupport.key(), ticket: alt)
        await store.remove(sourceID: id, kind: .vod, ticket: neu)
        await #expect(throws: CatalogHeroSuperseded()) {
            try await store.write(slides: slides, key: alterSchluessel, ticket: alt)
        }
    }

    /// Nach einem Reset beginnt die Reihenfolge neu: Das erste neue Ticket darf wieder schreiben.
    @Test func einResetLeertDieAuftragsliste() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key()
        let early = await store.currentTicket()
        let late = await store.currentTicket()
        try await store.write(slides: slides, key: key, ticket: late)
        await store.invalidateTickets()

        #expect(await store.trackedFileCount == 0)

        let fresh = await store.currentTicket()
        try await store.write(slides: slides, key: key, ticket: fresh)
        await #expect(throws: CatalogHeroTicketRevoked()) {
            try await store.write(slides: slides, key: key, ticket: early)
        }
        await store.reconcile(removing: [], invalidateTickets: false)
        #expect(await store.trackedFileCount == 1)
        await store.reconcile(removing: [], invalidateTickets: true)
        #expect(await store.trackedFileCount == 0)
    }

    /// Fall B: Auftrag mit altem Ticket erreicht den Actor nach R, vor F (Sperre noch zu).
    @Test func altesTicketNachRVorFWirdAbgelehnt() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let gate = ActivityQuiesce()

        await store.invalidateTickets()
        gate.engage(.resetInProgress)
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: CatalogHeroTicketRevoked.self) {
                try await store.write(slides: slides, key: CatalogHeroTestSupport.key(), ticket: ticket)
            }
        }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// Fall C: Auftrag mit altem Ticket erreicht den Actor nach F — die Sperre ist wieder offen,
    /// das Ticket allein trägt die Ablehnung.
    @Test func altesTicketNachFWirdAbgelehnt() async {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ticket = await store.currentTicket()
        let gate = ActivityQuiesce()

        gate.engage(.resetInProgress)
        await store.invalidateTickets()
        gate.release()
        await ActivityQuiesce.$current.withValue(gate) {
            await #expect(throws: CatalogHeroTicketRevoked.self) {
                try await store.write(slides: slides, key: CatalogHeroTestSupport.key(generation: nil), ticket: ticket)
            }
        }

        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    /// Fall F2: Ein nach F geholtes Ticket schreibt normal.
    @Test func neuesTicketNachFSchreibtNormal() async throws {
        let (store, directory) = makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let key = CatalogHeroTestSupport.key(generation: nil)

        await store.invalidateTickets()
        try await store.write(slides: slides, key: key, ticket: await store.currentTicket())

        #expect(await store.read(key: key) != nil)
    }
}
