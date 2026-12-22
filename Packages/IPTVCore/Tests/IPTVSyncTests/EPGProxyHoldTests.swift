import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 4, Nutzerentscheid „Erst Quelle laden": Ist der eigene Bestand von P Stellvertreter einer
/// übernommenen Quelle E ohne eigenen Marker (`servesAsProxy`) und liegt die geltende Adresse von E auf
/// diesem Gerät, schreibt der Import bei „ausdrücklich an" nichts in den Bestand von P — Vollimport,
/// stille Erneuerung und Leerpfad. Kein Teilfehler-Hinweis. Fehlt die Adresse lokal oder hat E einen
/// eigenen Marker, läuft der Import wie bisher. Das Laden von E selbst stößt erst PR 5 an.
extension EPGImportTableTests {
    /// Die Lage: P mit `custom`-Bestand, übernommen durch „Anbieter ausdrücklich an".
    private func proxyPlaylist(playlistURL: String = AdoptionFixture.playlistURL) async throws -> AdoptionFixture {
        let fx = try await prepare(.explicitOnAdopted, withList: true, playlistURL: playlistURL)
        let facts = try fx.facts()
        #expect(facts.provider == .explicitOn)
        #expect(EPGStorePolicy.servesAsProxy(facts), "Ausgangslage: P ist Stellvertreter von E")
        #expect(try await fx.device.repository.address(entryID: fx.entryID) != nil, "die Adresse von E liegt hier")
        return fx
    }

    /// Die Fassungen von E auf diesem Gerät entfernen: „Adresse fehlt auf dem Gerät".
    private func dropLocalAddress(_ fx: AdoptionFixture) throws {
        try fx.device.store.deleteAll(entryID: fx.entryID)
    }

    enum HoldPath: String, CaseIterable, Sendable { case fullImport, silentRefresh, emptyPath }

    @Test(arguments: HoldPath.allCases)
    func theImportHoldsWhileTheStoreIsAProxyAndTheSourceCouldLoadHere(_ path: HoldPath) async throws {
        let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
        let fx = try await proxyPlaylist(playlistURL: path == .silentRefresh ? derivable : AdoptionFixture.playlistURL)
        let before = try await state(fx)
        let requests = Requests()
        let bare = "#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
        let importer = SourceImporter(
            transport: transport(requests, playlist: path == .emptyPath ? bare : Self.m3u),
            store: fx.credentials, cache: fx.cache
        )

        switch path {
        case .fullImport, .emptyPath:
            let summary = try await importer.import(fx.playlist)
            #expect(summary.partialFailures.isEmpty, "wie „nichts schreiben“: kein Teilfehler-Hinweis")
            #expect(!summary.epgSkipped)
        case .silentRefresh:
            #expect(try await importer.refreshProgrammes(fx.playlist) == .nothingToWrite, "PR 5b (E-7): „nichts“")
        }

        #expect(try await state(fx) == before, "der Stellvertreter-Bestand bleibt")
        #expect(requests.count(host: Self.headerHost) == 0, "kein Anbieter-Download")
        #expect(!requests.all.contains { $0.path.hasSuffix("xmltv.php") })
    }

    @Test func withoutTheAddressOnThisDeviceTheImportRunsAsBefore() async throws {
        let fx = try await proxyPlaylist()
        try dropLocalAddress(fx)
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        let summary = try await importer.import(fx.playlist)

        #expect(summary.partialFailures.isEmpty)
        #expect(requests.count(host: Self.headerHost) == 1)
        #expect(try await state(fx).titles == ["Anbieter"])
    }

    @Test func onceTheSourceHasItsOwnMarkerTheHoldEnds() async throws {
        let fx = try await proxyPlaylist()
        #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        #expect(!EPGStorePolicy.servesAsProxy(try fx.facts()), "E hat einen eigenen Marker")
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        let summary = try await importer.import(fx.playlist)

        #expect(summary.partialFailures.isEmpty)
        #expect(requests.count(host: Self.headerHost) == 1)
        #expect(try await state(fx).titles == ["Anbieter"])
    }

    /// Die Adresse von E kommt während des Downloads an (etwa durch den Nachzug oder den Schlüsselbund):
    /// Der Import hatte sich für die Anbieter-Feeds entschieden, die Prüfung vor dem Marker verneint jetzt.
    @Test func anAddressArrivingDuringTheDownloadStopsTheSwap() async throws {
        let fx = try await proxyPlaylist()
        let version = try #require(try await fx.settings().entry(fx.entryID)?.addressVersionID)
        try dropLocalAddress(fx)
        let before = try await state(fx)
        let store = fx.device.store
        let entryID = fx.entryID
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                if url.host == Self.headerHost {
                    _ = try store.save(entryID: entryID, address: "https://\(Self.customHost)/guide.xml", version: version)
                    return Data(Self.xmltv("Anbieter").utf8)
                }
                return Data(Self.m3u.utf8)
            },
            store: fx.credentials, cache: fx.cache
        )

        let summary = try await importer.import(fx.playlist)

        let after = try await state(fx)
        #expect(after.titles == before.titles, "der Stellvertreter-Bestand bleibt")
        #expect(after.marker == before.marker)
        #expect(summary.partialFailures == [.epg], "ein überholter Auftrag, wie bei jeder Lageänderung im Download")
    }
}
