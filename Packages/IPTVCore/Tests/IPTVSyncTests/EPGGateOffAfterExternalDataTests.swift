import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 5c, Plan §23.5 A-26 (Abschalttest) und §23.11 „Basismessungen“: Nach einem **offenen** Import externer
/// Daten verhält sich ein Build mit **geschlossenem** Schalter wie ein Zwilling ohne B-905-Daten.
///
/// **Diese Suite nutzt nur API, die es auch auf `407b8b9c3` gibt** (Fixture und Schalter-Nähte stammen aus PR 4, kein
/// Koordinator, kein Abgleich). Ihre Erwartungen wurden einmal in einem eigenen temporären Arbeitsbaum auf dieser Basis
/// gemessen (identische Eingaben, identische beobachtbare Ausgaben) und gelten unverändert auf dem Zweig.
@Suite struct EPGGateOffAfterExternalDataTests {
    private static let feed = "<tv><programme start=\"20990701120000 +0200\" stop=\"20990701130000 +0200\" "
        + "channel=\"das.de\"><title>Neue Sendung</title></programme></tv>"

    private final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        var paths: [String] { lock.withLock { stored } }
        func add(_ path: String) { lock.withLock { stored.append(path) } }
    }

    private func worldWithExternalData() async throws -> (fx: AdoptionFixture, external: UUID) {
        let fx = try AdoptionFixture()
        let external = try await fx.device.repository.create(name: "Extern", address: "https://epg.example.test/x.xml")
        try await fx.cache.replaceProgrammes(
            sourceID: external, [AdoptionFixture.programme("das.de", "Extern")], epgOrigin: .set(nil), legacyPool: .keep
        )
        return (fx, external)
    }

    @Test func theGateOffReadsLikeATwinWithoutAnyB905Data() async throws {
        let (fx, _) = try await worldWithExternalData()
        let twin = try AdoptionFixture(playlistID: fx.playlist.id)
        // Offen liest die Playlist ohne eigenen Bestand die externe Quelle.
        #expect(try await fx.readNow("das.de") == "Extern")

        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "das.de", name: "", shiftSeconds: 0))
        var closed: [NowNext] = []
        for (fixture, id) in [(fx, fx.playlist.id), (twin, twin.playlist.id)] {
            fixture.cache.setSourcesGateForTesting(false)
            let store = ProgrammeStore.make(modelContainer: fixture.container)
            await store.setReadScopeGateForTesting(false)
            closed.append(try await store.nowNext(lookup: lookup, sourceID: id, at: AdoptionFixture.now))
        }

        #expect(closed[0].now?.title == closed[1].now?.title)
        #expect(closed[0].now == nil, "die externe Quelle bleibt unsichtbar")
    }

    @Test func theGateOffImportRunsTheLegacyPathEvenWithExternalDataPresent() async throws {
        let (fx, external) = try await worldWithExternalData()
        let externalMarker = try fx.meta(external)?.activeProgrammeGeneration
        let attemptOfExternal = try fx.meta(external)?.lastProgrammeAttemptID
        fx.cache.setSourcesGateForTesting(false)
        let requests = RequestLog()
        let transport = HTTPTransport { url in
            requests.add(url.path)
            return Data(Self.feed.utf8)
        }
        let importer = SourceImporter(transport: transport, store: fx.credentials, cache: fx.cache)

        let outcome = try await importer.refreshProgrammes(fx.playlist)

        #expect(outcome == .refreshed(programmeCount: 1), "der Altweg lädt die Altadresse der Playlist")
        #expect(requests.paths == ["/legacy.xml"])
        #expect(try fx.meta(external)?.activeProgrammeGeneration == externalMarker, "der Bestand der externen Quelle bleibt")
        #expect(try fx.meta(external)?.lastProgrammeAttemptID == attemptOfExternal)
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1)
    }
}
