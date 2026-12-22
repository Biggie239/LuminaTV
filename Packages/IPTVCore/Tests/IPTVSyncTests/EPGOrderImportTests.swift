import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 2, Plan §7.2, §4.4 und R3-4: Vollimport, stille Erneuerung und Leerpfad laufen über
/// dieselbe Auftragsprüfung. Ohne Änderungszeilen bleibt alles wie heute; die einzige gewollte
/// Änderung ist, dass ein überholter, paralleler Lauf derselben Playlist keinen Marker mehr setzt.
@Suite struct EPGOrderImportTests {
    private let oldProgramme = CachedProgrammeDTO(
        channelTvgID: "das.de", title: "Alte Sendung",
        start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
    )

    private static func xmltv(_ title: String) -> String {
        """
        <tv>
          <programme start="20990701120000 +0200" stop="20990701130000 +0200" channel="das.de">
            <title>\(title)</title>
          </programme>
        </tv>
        """
    }

    private struct Playlist {
        let container: ModelContainer
        let cache: ChannelCacheRepository
        let store: InMemoryCredentialStore
        let source: SourceSnapshot

        func titles() async throws -> [String] { try await cache.programmes(sourceID: source.id).map(\.title) }

        func meta() throws -> CachedSourceMeta? {
            let id = source.id
            return try ModelContext(container).fetch(
                FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == id })
            ).first
        }

        /// Eine Änderungszeile, wie sie aus iCloud ankommt (eigener Kontext, kein Abgleich).
        func arrive(_ row: EPGChangeRow) throws {
            let context = ModelContext(container)
            context.insert(row.makeModel())
            try context.save()
        }

        func providerSwitch(_ enabled: Bool, counter: Int = 1) throws {
            try arrive(EPGChangeRow(
                kind: .providerEnabled, entryID: source.id, counter: counter,
                createdAt: epgT0.addingTimeInterval(Double(counter)), flag: enabled
            ))
        }
    }

    private func playlist(kind: SourceKind, secret: Data, origin: EPGOriginUpdate = .unchanged) async throws -> Playlist {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        // Diese Tests prüfen die Tabelle aus Plan §4.4 — sie gilt nur bei offenem Freigabeschalter.
        cache.setSourcesGateForTesting(true)
        let store = InMemoryCredentialStore()
        let source = SourceSnapshot(id: UUID(), kind: kind, displayName: "P", credentialRef: UUID(), createdAt: Date())
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: secret)
        try await cache.replaceProgrammes(sourceID: source.id, [oldProgramme], epgOrigin: origin)
        return Playlist(container: container, cache: cache, store: store, source: source)
    }

    private func xtreamPlaylist() async throws -> Playlist {
        try await playlist(kind: .xtream, secret: try XtreamCredentialPayload(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false
        ).encoded())
    }

    // MARK: - Ohne Zeilen: wie heute

    @Test func withoutRowsTheSilentRefreshWritesAsBefore() async throws {
        let p = try await xtreamPlaylist()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(Self.xmltv("Neu").utf8) }, store: p.store, cache: p.cache
        )

        #expect(try await importer.refreshProgrammes(p.source) == .refreshed(programmeCount: 1))
        #expect(try await p.titles() == ["Neu"])
        #expect(try p.meta()?.lastProgrammeAttemptID != nil, "der Lauf hat sich angemeldet")
    }

    @Test func withoutRowsTheFullImportWritesAsBefore() async throws {
        let p = try await playlist(kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8))
        let m3u = "#EXTM3U url-tvg=\"https://guide.example/xmltv.xml\"\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                Data((url.host == "guide.example" ? Self.xmltv("Neu") : m3u).utf8)
            },
            store: p.store, cache: p.cache
        )

        let summary = try await importer.import(p.source)

        #expect(summary.programmeCount == 1)
        #expect(summary.partialFailures.isEmpty)
        #expect(try await p.titles() == ["Neu"])
    }

    // MARK: - B4: Anbieter ausdrücklich aus

    @Test func b4TheFullImportWritesNoProviderEPGAfterAnExplicitSwitchOff() async throws {
        let p = try await playlist(kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8))
        try p.providerSwitch(false)
        let guideRequests = EPGCallCounter()
        let m3u = "#EXTM3U url-tvg=\"https://guide.example/xmltv.xml\"\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                guard url.host == "guide.example" else { return Data(m3u.utf8) }
                guideRequests.bump()
                return Data(Self.xmltv("Neu").utf8)
            },
            store: p.store, cache: p.cache
        )

        let summary = try await importer.import(p.source)

        #expect(summary.channelCount == 1, "der Katalog läuft weiter")
        #expect(summary.programmeCount == 0)
        #expect(guideRequests.value == 0, "nicht zugelassen: kein Download")
        #expect(try await p.titles() == ["Alte Sendung"], "nichts geschrieben, nichts geräumt (C8)")
    }

    @Test func b4TheSilentRefreshWritesNoProviderEPGAfterAnExplicitSwitchOff() async throws {
        let p = try await xtreamPlaylist()
        try p.providerSwitch(false)
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(Self.xmltv("Neu").utf8) }, store: p.store, cache: p.cache
        )

        #expect(try await importer.refreshProgrammes(p.source) == .nothingToWrite)
        #expect(try await p.titles() == ["Alte Sendung"], "C9")
    }

    /// Zurückgehaltener Abgleich: Der Schalter kommt während des Downloads aus iCloud an.
    @Test func b4ASwitchOffArrivingDuringTheDownloadStopsTheSwap() async throws {
        let p = try await xtreamPlaylist()
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                try p.providerSwitch(false)
                return Data(Self.xmltv("Neu").utf8)
            },
            store: p.store, cache: p.cache
        )

        #expect(try await importer.refreshProgrammes(p.source) == .superseded, "PR 5b (E-7): überholt, kein Fehler")
        #expect(try await p.titles() == ["Alte Sendung"])
    }

    // MARK: - Die eine gewollte Änderung: überholter paralleler Lauf

    @Test func anOvertakenParallelRunOfTheSamePlaylistSetsNoMarker() async throws {
        let p = try await xtreamPlaylist()
        let started = EPGSignal()
        let resume = EPGSignal()
        let slow = SourceImporter(
            transport: HTTPTransport { _ in
                started.fire()
                await resume.wait()
                return Data(Self.xmltv("Alt-Lauf").utf8)
            },
            store: p.store, cache: p.cache
        )
        let fast = SourceImporter(
            transport: HTTPTransport { _ in Data(Self.xmltv("Neu-Lauf").utf8) }, store: p.store, cache: p.cache
        )

        let older = Task { try await slow.refreshProgrammes(p.source) }
        await started.wait()
        #expect(try await fast.refreshProgrammes(p.source) == .refreshed(programmeCount: 1))
        let markerAfterNewer = try p.meta()?.activeProgrammeGeneration
        resume.fire()

        #expect(try await older.value == .superseded, "PR 5b (E-7): überholt, kein Fehler")
        #expect(try await p.titles() == ["Neu-Lauf"])
        #expect(try p.meta()?.activeProgrammeGeneration == markerAfterNewer)
    }

    // MARK: - Leerpfad mit Auftrag

    @Test func theImportEmptyPathStillClearsWithoutRows() async throws {
        let p = try await playlist(kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8))
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data("#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/1.ts".utf8) },
            store: p.store, cache: p.cache
        )

        let summary = try await importer.import(p.source)

        #expect(summary.epgSkipped)
        #expect(summary.partialFailures.isEmpty)
        #expect(try await p.titles().isEmpty, "Playlist nennt keine Adresse mehr: geräumt wie heute")
    }

    @Test func theImportEmptyPathIsRefusedAfterAnExplicitSwitchOff() async throws {
        let p = try await playlist(kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8))
        try p.providerSwitch(false)
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data("#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/1.ts".utf8) },
            store: p.store, cache: p.cache
        )

        _ = try await importer.import(p.source)

        #expect(try await p.titles() == ["Alte Sendung"], "„nichts schreiben\" gilt auch für den Leerpfad")
    }

    // MARK: - R3-4: Räumaufträge

    @Test func r34ClearingSucceedsWhenTheProviderIsExplicitlyOff() async throws {
        let p = try await xtreamPlaylist()
        try p.providerSwitch(false)
        let order = try #require(try await p.cache.beginProgrammeAttempt(
            storeID: p.source.id, purpose: .clear(.r2), at: epgT0, orderGuard: p.cache.orderCheck
        ))

        try await p.cache.clearProgrammes(order: order, epgOrigin: .unchanged, orderGuard: p.cache.orderCheck)

        #expect(try await p.titles().isEmpty)
        #expect(try p.meta()?.activeProgrammeGeneration != nil, "geräumt über einen Umschwenk, nie removeAll")
    }

    @Test func r34AnOvertakenClearingOrderFailsOnceTheSwitchIsBackOn() async throws {
        let p = try await xtreamPlaylist()
        try p.providerSwitch(false)
        let order = try #require(try await p.cache.beginProgrammeAttempt(
            storeID: p.source.id, purpose: .clear(.r2), at: epgT0, orderGuard: p.cache.orderCheck
        ))
        let markerBefore = try p.meta()?.activeProgrammeGeneration
        try p.providerSwitch(true, counter: 2)

        await #expect(throws: EPGOrderSuperseded.self) {
            try await p.cache.clearProgrammes(order: order, epgOrigin: .unchanged, orderGuard: p.cache.orderCheck)
        }
        #expect(try await p.titles() == ["Alte Sendung"])
        #expect(try p.meta()?.activeProgrammeGeneration == markerBefore)
    }

    @Test func r34AClearingOrderIsNotAdmittedWhileNoRuleApplies() async throws {
        let p = try await xtreamPlaylist()
        let r2 = try await p.cache.beginProgrammeAttempt(
            storeID: p.source.id, purpose: .clear(.r2), at: epgT0, orderGuard: p.cache.orderCheck
        )
        let r1 = try await p.cache.beginProgrammeAttempt(
            storeID: p.source.id, purpose: .clear(.r1), at: epgT0, orderGuard: p.cache.orderCheck
        )
        #expect(r2 == nil)
        #expect(r1 == nil)
    }

    @Test func r34R1ClearsTheCustomDataOfADeletedAdoption() async throws {
        let p = try await playlist(
            kind: .m3uURL, secret: Data("https://provider.example/playlist.m3u".utf8),
            origin: .set(M3UEPGAddressResolution.Origin.custom.storageRaw)
        )
        let adopted = UUID()
        try p.arrive(EPGChangeRow(
            kind: .adopt, entryID: adopted, counter: 0, createdAt: epgT0, displayName: "Übernommen",
            addressVersionID: UUID(), flag: true, sortIndex: 0, legacyPlaylistSourceID: p.source.id
        ))
        try p.arrive(EPGChangeRow(kind: .delete, entryID: adopted, counter: 1, createdAt: epgT0.addingTimeInterval(1)))
        let order = try #require(try await p.cache.beginProgrammeAttempt(
            storeID: p.source.id, purpose: .clear(.r1), at: epgT0, orderGuard: p.cache.orderCheck
        ))

        try await p.cache.clearProgrammes(order: order, epgOrigin: .unchanged, orderGuard: p.cache.orderCheck)

        #expect(try await p.titles().isEmpty)
    }

    @Test func anImportOrderCannotTakeTheClearingPathAndViceVersa() async throws {
        let p = try await xtreamPlaylist()
        let importOrder = try #require(try await p.cache.beginProgrammeAttempt(
            storeID: p.source.id, purpose: .import, at: epgT0, orderGuard: p.cache.orderCheck
        ))
        await #expect(throws: EPGOrderSuperseded.self) {
            try await p.cache.clearProgrammes(order: importOrder, epgOrigin: .unchanged, orderGuard: p.cache.orderCheck)
        }
        let clearOrder = EPGOrder(
            storeID: p.source.id, attemptID: importOrder.attemptID, purpose: .clear(.r2), addressVersionID: nil,
            sourcesGateIsOpen: true
        )
        await #expect(throws: EPGOrderSuperseded.self) {
            try await p.cache.replaceProgrammes(order: clearOrder, [], epgOrigin: .unchanged, orderGuard: p.cache.orderCheck)
        }
        #expect(try await p.titles() == ["Alte Sendung"])
    }
}
