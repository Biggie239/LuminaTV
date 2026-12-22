import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 4, Plan §4.4: Der volle Import und die stille Erneuerung schreiben den eigenen Bestand nur
/// noch so, wie die Tabelle es erlaubt — Altweg, Anbieter-Feeds oder nichts. Jede Tabellenzeile läuft
/// einmal mit und einmal ohne Kennungsliste am Ausgangsbestand. „Nichts" heißt: kein Download, kein
/// Leerpfad, der Bestand bleibt (C8, C9), und kein Teilfehler-Hinweis.
@Suite struct EPGImportTableTests {
    /// Eine Zeile der Tabelle (die Spalte „Zustand von E" und der Anbieter-Schalter zusammen).
    enum Row: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case defaultNotAdopted
        case defaultAdoptionDeleted
        case defaultAdoptionDisabled
        case defaultEnabledReplacementNotVisible
        case defaultEnabledReplacementVisible
        case explicitOnNotAdopted
        case explicitOnAdopted
        case explicitOffNotAdopted
        case explicitOffAdopted

        var testDescription: String { rawValue }

        var expected: EPGStorePolicy.ImportWrite {
            switch self {
            case .defaultNotAdopted, .explicitOnNotAdopted: .legacyPath
            case .defaultAdoptionDeleted: .providerFeeds
            // „Erst Quelle laden": Der Ausgangsbestand trägt `custom`, E ist wirksam ohne eigenen Marker und
            // ihre Adresse liegt hier — P ist Stellvertreter, der Import wartet (`EPGProxyHoldTests`).
            case .explicitOnAdopted: .nothing
            case .defaultAdoptionDisabled, .defaultEnabledReplacementNotVisible, .defaultEnabledReplacementVisible,
                 .explicitOffNotAdopted, .explicitOffAdopted: .nothing
            }
        }
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let row: Row
        /// Der Ausgangsbestand trägt eine gültige Kennungsliste (Marke gleich Marker).
        let withList: Bool
        var testDescription: String { "\(row.rawValue) \(withList ? "mit" : "ohne") Liste" }
    }

    static let cases: [Case] = Row.allCases.flatMap { row in [true, false].map { Case(row: row, withList: $0) } }

    static let customHost = "epg.example.test"
    static let headerHost = "guide.example"

    static func xmltv(_ title: String) -> String {
        """
        <tv>
          <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
            <title>\(title)</title>
          </programme>
        </tv>
        """
    }

    static let m3u = """
    #EXTM3U url-tvg="https://guide.example/header.xml"
    #EXTINF:-1 tvg-id="das.de",Das Erste
    http://host/stream/1.ts
    """

    /// Ein Abrufprotokoll: Welche Adressen hat der Import angefragt?
    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func note(_ url: URL) { lock.withLock { urls.append(url) } }
        func count(host: String) -> Int { lock.withLock { urls.filter { $0.host == host }.count } }
        var all: [URL] { lock.withLock { urls } }
    }

    func transport(_ requests: Requests, playlist: String = EPGImportTableTests.m3u) -> HTTPTransport {
        HTTPTransport { url in
            requests.note(url)
            switch url.host {
            case Self.customHost: return Data(Self.xmltv("Eigen").utf8)
            case Self.headerHost: return Data(Self.xmltv("Anbieter").utf8)
            default:
                if url.path.hasSuffix("xmltv.php") { return Data(Self.xmltv("Abgeleitet").utf8) }
                return Data(playlist.utf8)
            }
        }
    }

    /// Eine Playlist mit Marker-Altfeld, einem Ausgangsbestand mit Herkunft `custom` und dem Zustand der
    /// gewünschten Zeile.
    func prepare(_ row: Row, withList: Bool, playlistURL: String = AdoptionFixture.playlistURL) async throws -> AdoptionFixture {
        let fx = try AdoptionFixture(address: "https://\(Self.customHost)/guide.xml", playlistURL: playlistURL)
        try await fx.seedOwnStore([("das.de", "Alt")], origin: .custom)
        if !withList { try ChannelListStoreEdits.setMark(nil, of: fx.playlist.id, in: fx.container) }
        switch row {
        case .defaultNotAdopted: break
        case .defaultAdoptionDeleted: try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        case .defaultAdoptionDisabled: try await fx.adoption.adopt(playlist: fx.playlist, action: .setEnabled(false))
        case .defaultEnabledReplacementNotVisible: try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Q"))
        case .defaultEnabledReplacementVisible:
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Q"))
            #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        case .explicitOnNotAdopted: try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: true)
        case .explicitOnAdopted: try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(true))
        case .explicitOffNotAdopted: try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        case .explicitOffAdopted: try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(false))
        }
        return fx
    }

    /// Was der Bestand der Playlist vor und nach dem Lauf zeigt.
    struct StoreState: Equatable {
        let marker: UUID?
        let listMark: UUID?
        let attemptID: UUID?
        let origin: String?
        let titles: [String]
    }

    func state(_ fx: AdoptionFixture) async throws -> StoreState {
        let meta = try fx.meta(fx.playlist.id)
        return StoreState(
            marker: meta?.activeProgrammeGeneration, listMark: meta?.programmeChannelListGeneration,
            attemptID: meta?.lastProgrammeAttemptID, origin: meta?.epgOriginRaw,
            titles: try await fx.cache.programmes(sourceID: fx.playlist.id).map(\.title).sorted()
        )
    }

    // MARK: - Voller Import: jede Tabellenzeile

    @Test(arguments: cases)
    func theFullImportWritesOnlyWhatTheTableAllows(_ item: Case) async throws {
        let fx = try await prepare(item.row, withList: item.withList)
        let before = try await state(fx)
        #expect((before.listMark != nil) == item.withList, "Ausgangslage: Liste \(item.withList ? "gültig" : "ungültig")")
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        let summary = try await importer.import(fx.playlist)

        let after = try await state(fx)
        #expect(summary.channelCount == 1, "der Katalog läuft immer weiter")
        switch item.row.expected {
        case .legacyPath:
            #expect(requests.count(host: Self.customHost) == 1, "Altweg: die eigene Adresse")
            #expect(requests.count(host: Self.headerHost) == 0)
            #expect(after.titles == ["Eigen"])
            #expect(after.origin == "custom")
            #expect(summary.partialFailures.isEmpty)
            #expect(after.marker != before.marker)
            #expect(after.listMark == after.marker, "die Kennungsliste entsteht mit dem Umschwenk")
        case .providerFeeds:
            #expect(requests.count(host: Self.headerHost) == 1, "Anbieter-Feeds: der Kopf der Playlist")
            #expect(requests.count(host: Self.customHost) == 0, "das Altfeld wird nach der Übernahme nie gelesen")
            #expect(after.titles == ["Anbieter"])
            #expect(after.origin == "header")
            #expect(summary.partialFailures.isEmpty)
            #expect(after.marker != before.marker)
            #expect(after.listMark == after.marker)
        case .nothing:
            #expect(requests.count(host: Self.headerHost) == 0, "kein Download")
            #expect(requests.count(host: Self.customHost) == 0, "kein Download")
            #expect(after == before, "Bestand, Marker, Liste und Herkunft bleiben, kein Auftrag wird angemeldet")
            #expect(summary.partialFailures.isEmpty, "kein Teilfehler-Hinweis")
            #expect(!summary.epgSkipped)
            #expect(summary.programmeCount == 0)
        }
    }

    /// Dieselbe Lage, Playlist ohne Adresse im Kopf und ohne Ableitung: Der Leerpfad räumt nur dort, wo die
    /// Tabelle schreiben erlaubt. Wo sie „nichts" sagt, bleibt der Bestand.
    @Test(arguments: cases)
    func theEmptyPathClearsOnlyWhereTheTableAllowsWriting(_ item: Case) async throws {
        let fx = try await prepare(item.row, withList: item.withList)
        let before = try await state(fx)
        // Kein Altfeld mehr in der Nutzlast greifbar: Der Kopf nennt nichts, es gibt keine Ableitung.
        try fx.overwritePayload(address: nil)
        try fx.setMarker(nil)
        let bare = "#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
        let requests = Requests()
        let importer = SourceImporter(
            transport: transport(requests, playlist: bare), store: fx.credentials, cache: fx.cache
        )

        let summary = try await importer.import(fx.playlistWithoutMarker)

        let after = try await state(fx)
        if item.row.expected == .nothing {
            #expect(after == before, "C8: kein Leerpfad, der Bestand bleibt")
            #expect(summary.partialFailures.isEmpty)
            #expect(!summary.epgSkipped)
        } else {
            #expect(after.titles.isEmpty, "wie heute: Die Playlist nennt keine Adresse mehr")
            #expect(summary.epgSkipped)
            #expect(summary.partialFailures.isEmpty)
            #expect(after.listMark == after.marker, "auch der leere Bestand trägt seine (leere) Liste")
        }
    }

    // MARK: - Stille Erneuerung

    @Test(arguments: Row.allCases)
    func theSilentRefreshWritesOnlyWhatTheTableAllows(_ row: Row) async throws {
        let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
        let fx = try await prepare(row, withList: true, playlistURL: derivable)
        let before = try await state(fx)
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        let outcome = try await importer.refreshProgrammes(fx.playlist)

        let after = try await state(fx)
        switch row.expected {
        case .legacyPath:
            #expect(outcome == .refreshed(programmeCount: 1))
            #expect(requests.count(host: Self.customHost) == 1)
            #expect(after.titles == ["Eigen"])
        case .providerFeeds:
            #expect(outcome == .refreshed(programmeCount: 1))
            #expect(requests.count(host: Self.customHost) == 0, "das Altfeld wird nach der Übernahme nie gelesen")
            #expect(requests.all.contains { $0.path.hasSuffix("xmltv.php") }, "die Ableitung der Playlist")
            #expect(after.titles == ["Abgeleitet"])
        case .nothing:
            #expect(outcome == .nothingToWrite, "PR 5b (E-7): ein eigener Ausgang statt „failed“")
            #expect(requests.all.isEmpty, "C9: weder Download noch Räumen")
            #expect(after == before)
        }
    }

    // MARK: - A28: 1.4 ändert das Altfeld nach der Übernahme

    @Test func anImportAfterTheAdoptionNeverReadsWhatOnePointFourWroteIntoTheField() async throws {
        let fx = try await prepare(.defaultAdoptionDeleted, withList: true)
        try fx.overwritePayload(address: "https://vierzehn.example.test/neu.xml")
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        _ = try await importer.import(fx.playlist)

        #expect(requests.count(host: "vierzehn.example.test") == 0)
        #expect(requests.count(host: Self.customHost) == 0)
        #expect(requests.count(host: Self.headerHost) == 1)
    }

    @Test func anImportNeverAdopts() async throws {
        let fx = try await prepare(.defaultNotAdopted, withList: true)
        let importer = SourceImporter(transport: transport(Requests()), store: fx.credentials, cache: fx.cache)

        _ = try await importer.import(fx.playlist)
        _ = try await importer.refreshProgrammes(fx.playlist)

        #expect(try await fx.rows().isEmpty, "A14: Kein Schreiber ohne Nutzerhandlung")
    }

    // MARK: - Überholter Lauf (Auftrag verlangt den entschiedenen Weg)

    @Test func anAdoptionDuringTheDownloadStopsTheLegacyImport() async throws {
        let fx = try await prepare(.defaultNotAdopted, withList: true)
        let before = try await state(fx)
        let adoption = fx.adoption
        let playlist = fx.playlist
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                if url.host == Self.customHost { try await adoption.adopt(playlist: playlist, action: .delete) }
                return Data((url.host == Self.customHost ? Self.xmltv("Eigen") : Self.m3u).utf8)
            },
            store: fx.credentials, cache: fx.cache
        )

        let summary = try await importer.import(fx.playlist)

        // Das Altfeld ist übernommen und gelöscht worden, während der Lauf es noch las: Sein Umschwenk
        // wäre ein Schreiben auf dem Altweg nach der Übernahme gewesen.
        let after = try await state(fx)
        #expect(after.titles == before.titles)
        #expect(after.marker == before.marker)
        #expect(summary.partialFailures == [.epg])
    }
}
