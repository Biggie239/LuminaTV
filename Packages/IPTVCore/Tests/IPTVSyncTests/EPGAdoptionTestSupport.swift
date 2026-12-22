import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

struct AdoptionFixtureError: Error {}

/// **Gerüst der Übernahme-Tests** (B-905 PR 4): ein Gerät (eigener Container, eigene Schlüsselbund-
/// Attrappe, eigene Uhr), eine M3U-Playlist mit Marker-Altfeld und die Nutzlast dazu im
/// Zugangsspeicher dieses Geräts. Zwei Geräte teilen dieselbe Playlist-Kennung.
struct AdoptionFixture {
    static let legacyAddress = "https://epg.example.test/legacy.xml?token=geheim"
    static let playlistURL = "https://provider.example/playlist.m3u"

    let device: EPGDevice
    let cache: ChannelCacheRepository
    let credentials: InMemoryCredentialStore
    let playlist: SourceSnapshot
    let adoption: EPGLegacyAdoption
    let playlistURLText: String

    var container: ModelContainer { device.container }
    var entryID: UUID { EPGLegacyAdoption.entryID(forPlaylist: playlist.id) }

    /// - Parameters:
    ///   - marker: Ist `Source.epgOverrideSetAt` gesetzt (die synchronisierte Einstellung)?
    ///   - address: Die Altadresse in der Nutzlast dieses Geräts; `nil` = die Nutzlast fehlt hier.
    init(
        playlistID: UUID = UUID(), isAppleTV: Bool = false, marker: Bool = true,
        address: String? = AdoptionFixture.legacyAddress, playlistURL: String = AdoptionFixture.playlistURL,
        device: EPGDevice? = nil
    ) throws {
        playlistURLText = playlistURL
        self.device = try device ?? EPGDevice(isAppleTV: isAppleTV)
        cache = ChannelCacheRepository.make(modelContainer: self.device.container)
        // Übernahme, Tabelle, Räumen und Nachzug gelten nur bei offenem Freigabeschalter (Plan §5.2
        // „Rückweg"); den geschlossenen Weg prüft `EPGImportGateTests` ausdrücklich.
        cache.setSourcesGateForTesting(true)
        // „Erst Quelle laden" fragt den Adressspeicher dieses Geräts, nie den echten Schlüsselbund.
        cache.setEPGAddressStoreForTesting(self.device.store)
        credentials = InMemoryCredentialStore()
        let reference = UUID()
        if let address {
            guard let secret = M3UCredentialPayload.secretData(
                playlistURL: playlistURL, epgOverrideURL: address
            ) else { throw AdoptionFixtureError() }
            try credentials.save(credentialRef: reference, secret: secret)
        } else {
            try credentials.save(credentialRef: reference, secret: Data(playlistURL.utf8))
        }
        playlist = SourceSnapshot(
            id: playlistID, kind: .m3uURL, displayName: "Meine Playlist", credentialRef: reference,
            createdAt: epgT0, epgOverrideSetAt: marker ? epgT0 : nil
        )
        try seedSource(playlist, in: self.device.container)
        adoption = EPGLegacyAdoption(
            sources: self.device.repository, cache: cache, credentials: credentials, isAppleTV: isAppleTV
        )
    }

    // MARK: Beobachten

    func settings() async throws -> EPGSettings { try await device.repository.settings() }
    func rows() async throws -> [EPGChangeRow] { try await device.allRows() }

    /// Die Bytes der Nutzlast in diesem Zugangsspeicher.
    func payloadBytes() throws -> Data {
        guard let reference = playlist.credentialRef else { throw AdoptionFixtureError() }
        return try credentials.load(credentialRef: reference)
    }

    /// Alle Felder der `Source`-Zeile, die eine Übernahme nie anfassen darf (A13).
    func sourceFields() throws -> [String] {
        let id = playlist.id
        return try ModelContext(container).fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id }))
            .map { source in
                let marker = source.epgOverrideSetAt.map { "\($0.timeIntervalSince1970)" } ?? "-"
                return "\(source.displayName)|\(source.kind.rawValue)|\(source.credentialRef?.uuidString ?? "-")|\(marker)"
            }
    }

    /// Setzt oder löscht den Marker, wie es eine 1.4-App täte.
    func setMarker(_ date: Date?) throws {
        let context = ModelContext(container)
        let id = playlist.id
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            source.epgOverrideSetAt = date
        }
        try context.save()
    }

    /// Ersetzt die Nutzlast, wie es eine 1.4-App täte.
    func overwritePayload(address: String?) throws {
        guard let reference = playlist.credentialRef,
              let secret = M3UCredentialPayload.secretData(playlistURL: playlistURLText, epgOverrideURL: address)
        else { throw AdoptionFixtureError() }
        try credentials.save(credentialRef: reference, secret: secret)
    }

    /// Der Schnappschuss der Playlist, wie ihn der Importer nach dem Löschen des Markers durch eine
    /// 1.4-App bekäme (die Zeile in `setMarker` allein ändert den bereits gebildeten Schnappschuss nicht).
    var playlistWithoutMarker: SourceSnapshot {
        SourceSnapshot(
            id: playlist.id, kind: playlist.kind, displayName: playlist.displayName,
            credentialRef: playlist.credentialRef, createdAt: playlist.createdAt, epgOverrideSetAt: nil
        )
    }

    func removePlaylist() throws {
        let context = ModelContext(container)
        let id = playlist.id
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })) {
            context.delete(source)
        }
        try context.save()
    }

    /// Anzahl der Konten dieses Geräts, die zur Adresse einer Quelle gehören (`epg.<Quelle>.…`).
    func versionCount(of entryID: UUID) throws -> Int { try device.versions(of: entryID).count }
}

// MARK: - Bestände, Lesen, Abruf der übernommenen Quelle

extension AdoptionFixture {
    /// Das Jetzt der Lese-Tests: mitten in `programme(…)`.
    static let now = EPGReadOrderFixture.t0

    /// Eine laufende Sendung für Sender `id`.
    static func programme(_ id: String, _ title: String) -> CachedProgrammeDTO {
        CachedProgrammeDTO(
            channelTvgID: id, title: title, start: EPGReadOrderFixture.at(-10), stop: EPGReadOrderFixture.at(50)
        )
    }

    /// Schreibt den eigenen Bestand der Playlist über den echten Umschwenk (Marker, Herkunft, Liste).
    func seedOwnStore(
        _ titles: [(id: String, title: String)], origin: M3UEPGAddressResolution.Origin? = .playlistHeader
    ) async throws {
        try await cache.replaceProgrammes(
            sourceID: playlist.id, titles.map { Self.programme($0.id, $0.title) },
            epgOrigin: .set(origin?.storageRaw), legacyPool: .keep
        )
    }

    /// Eine Sendung ohne Generation: unter der Kennung der Playlist (generationsloser eigener Bestand)
    /// oder ohne Quelle (Altpool).
    func insertLegacyRow(_ id: String, _ title: String, sourceID: UUID?) throws {
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: id, title: title, start: EPGReadOrderFixture.at(-10), stop: EPGReadOrderFixture.at(50),
            sourceID: sourceID, generation: nil
        ))
        try context.save()
    }

    /// Alle Sendungszeilen unter dieser Kennung — auch unsichtbare. Frischer Kontext.
    func rowCount(sourceID: UUID?) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    func meta(_ storeID: UUID) throws -> CachedSourceMeta? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: storeID, in: ModelContext(container))
    }

    /// Jetzt-Titel eines Senders der Playlist — über den Leser mit **offenem** Freigabeschalter.
    func readNow(_ id: String) async throws -> String? {
        let store = ProgrammeStore.make(modelContainer: container)
        await store.setReadScopeGateForTesting(true)
        guard let lookup = LiveProgrammeLayout.channelLookup(tvgID: id, name: "", shiftSeconds: 0) else {
            throw AdoptionFixtureError()
        }
        return try await store.nowNext(lookup: lookup, sourceID: playlist.id, at: Self.now).now?.title
    }

    /// Die Werte der Tabelle aus §4.4 für die Playlist — aus Zustand und Markern dieses Geräts.
    func facts() throws -> EPGStorePolicy.Facts {
        let context = ModelContext(container)
        return try EPGOrderState.read(in: context).facts(playlist: playlist.id, in: context)
    }

    /// Ein Abruf der übernommenen Quelle über den echten Weg (Adresse aus dem Schlüsselbund dieses
    /// Geräts); `fail` lässt den Download scheitern.
    func refreshSource(
        feed: String = EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"), fail: Bool = false
    ) async throws -> EPGRefreshOutcome {
        let repository = device.repository
        let refresher = EPGSourceRefresher(
            cache: cache,
            loadAddress: { try await repository.address(entryID: $0) },
            download: { _, _ in
                if fail { throw TransportFailure() }
                return try EPGExternalFixtures.downloaded(feed)
            },
            orderGuard: cache.orderCheck,
            clock: { EPGExternalFixtures.now }
        )
        return try await refresher.refreshEPGSource(entryID: entryID)
    }
}

extension AdoptionFixture {
    /// Die Playlist mit Marker-Altfeld, einem Bestand mit Marker und der Herkunft, einer Sendung im
    /// Altpool und einem Sender (Katalog) — alles, was ein Räumen nicht anfassen darf.
    static func withStore(
        origin: M3UEPGAddressResolution.Origin? = .playlistHeader, playlistID: UUID = UUID(), isAppleTV: Bool = false
    ) async throws -> AdoptionFixture {
        let fx = try AdoptionFixture(playlistID: playlistID, isAppleTV: isAppleTV)
        try await fx.seedOwnStore([("das.de", "Programm")], origin: origin)
        try fx.insertLegacyRow("alt", "Altpool", sourceID: nil)
        let context = ModelContext(fx.container)
        context.insert(CachedChannel(
            streamID: "l1", name: "Das Erste", groupTitle: "DE", kind: .live, sourceID: fx.playlist.id
        ))
        try context.save()
        return fx
    }

    func channelCount() throws -> Int {
        let id = playlist.id
        return try ModelContext(container).fetchCount(
            FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == id })
        )
    }
}
