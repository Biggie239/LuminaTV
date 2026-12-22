import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
@testable import IPTVSync

/// Eine Sendung der Lesereihenfolge-Tests, Zeiten in Minuten relativ zu `EPGReadOrderFixture.t0`.
struct ReadOrderShow {
    let id: String
    let title: String
    let from: Double
    let to: Double
    var desc: String?

    init(_ id: String, _ title: String, from: Double, to: Double, desc: String? = nil) {
        self.id = id
        self.title = title
        self.from = from
        self.to = to
        self.desc = desc
    }

    var dto: CachedProgrammeDTO {
        CachedProgrammeDTO(
            channelTvgID: id, title: title, desc: desc,
            start: EPGReadOrderFixture.at(from), stop: EPGReadOrderFixture.at(to)
        )
    }
}

/// **Gerüst der Lesereihenfolge-Tests** (B-905 PR 3): ein Gerät mit lokalem Store, eine aktive
/// Playlist A und Werkzeuge, um Bestände, Marker, Herkunft und Änderungszeilen herzustellen. Alle
/// Zeiten fest (keine Wanduhr).
struct EPGReadOrderFixture {
    static let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    static func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    let device: EPGDevice
    let cache: ChannelCacheRepository
    /// Die aktive Playlist A.
    let playlist: UUID

    var container: ModelContainer { device.container }

    /// `container`: ein eigener Container, etwa ein dateigestützter (B-905 Stufe 2); sonst In-Memory.
    init(playlistHasLegacyField: Bool = false, container: ModelContainer? = nil) throws {
        device = try EPGDevice(container: container)
        cache = ChannelCacheRepository.make(modelContainer: device.container)
        playlist = UUID()
        try addPlaylist(playlist, legacyField: playlistHasLegacyField)
    }

    // MARK: Playlists und Quellen

    /// Eine Playlist; `legacyField` setzt den synchronisierten Marker `epgOverrideSetAt`.
    @discardableResult
    func addPlaylist(_ id: UUID = UUID(), legacyField: Bool = false) throws -> UUID {
        let context = ModelContext(container)
        let source = Source(kind: .m3uURL, displayName: "Playlist")
        source.id = id
        if legacyField { source.epgOverrideSetAt = Self.t0 }
        context.insert(source)
        try context.save()
        return id
    }

    /// Eine externe Quelle über eine `create`-Zeile. Eine Adresse braucht das Lesen nicht.
    @discardableResult
    func addSource(sortIndex: Int, enabled: Bool = true) async throws -> UUID {
        let id = UUID()
        try await device.deliver([EPGChangeRow(
            kind: .create, entryID: id, counter: 0, createdAt: Self.t0,
            displayName: "Quelle \(sortIndex)", flag: enabled, sortIndex: sortIndex
        )])
        return id
    }

    /// Eine Quelle, die das Altfeld von `playlist` übernommen hat (`adopt`-Zeile, Ausgangswerte).
    @discardableResult
    func adopt(_ playlist: UUID, sortIndex: Int) async throws -> UUID {
        let id = UUID()
        try await device.deliver([EPGChangeRow(
            kind: .adopt, entryID: id, counter: 0, createdAt: Self.t0, displayName: "Übernommen",
            flag: true, sortIndex: sortIndex, legacyPlaylistSourceID: playlist
        )])
        return id
    }

    func setEnabled(_ entryID: UUID, _ enabled: Bool) async throws {
        try await device.repository.setEnabled(entryID: entryID, enabled: enabled)
    }

    func reorder(_ entryIDs: [UUID]) async throws {
        try await device.repository.reorder(entryIDs: entryIDs)
    }

    func setProvider(_ playlist: UUID, enabled: Bool) async throws {
        try await device.repository.setProviderEnabled(playlist: playlist, enabled: enabled)
    }

    // MARK: Bestände

    /// Schwenkt `storeID` auf eine neue Generation mit genau diesen Sendungen um und setzt die
    /// Herkunft (`nil` räumt sie). Der Altpool bleibt (Räumwege und externe Bestände, C13/C14).
    func swap(_ storeID: UUID, _ shows: [ReadOrderShow], origin: M3UEPGAddressResolution.Origin? = nil) async throws {
        try await cache.replaceProgrammes(
            sourceID: storeID, shows.map(\.dto), epgOrigin: .set(origin?.storageRaw), legacyPool: .keep
        )
    }

    /// Schwenkt `storeID` mit einem XMLTV-Feed um — schreibt auch Sendernamen und Logos.
    func swap(_ storeID: UUID, feed xml: String, origin: M3UEPGAddressResolution.Origin? = nil) async throws {
        let url = URL.temporaryDirectory.appending(path: "b905-read-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await cache.replaceProgrammes(
            sourceID: storeID, streamingFromFeeds: [url], epgOrigin: .set(origin?.storageRaw)
        )
    }

    /// Eine Zeile ohne Generation: mit `sourceID` generationsloser Bestand, ohne Altpool.
    func insertWithoutGeneration(_ show: ReadOrderShow, sourceID: UUID?) throws {
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: show.id, title: show.title, desc: show.desc,
            start: Self.at(show.from), stop: Self.at(show.to), sourceID: sourceID, generation: nil
        ))
        try context.save()
    }

    func marker(of storeID: UUID) throws -> UUID? {
        try ProgrammeFetch.activeGeneration(sourceID: storeID, in: ModelContext(container))
    }

    // MARK: Lesen

    func store(gateOpen: Bool) async -> ProgrammeStore {
        let store = ProgrammeStore.make(modelContainer: container)
        await store.setReadScopeGateForTesting(gateOpen)
        return store
    }

    func lookup(_ id: String?, name: String = "", shift: Int = 0) throws -> LiveProgrammeLayout.ChannelLookup {
        guard let lookup = LiveProgrammeLayout.channelLookup(tvgID: id, name: name, shiftSeconds: shift) else {
            throw EPGIconTestError.missing
        }
        return lookup
    }

    /// Jetzt/Gleich der aktiven Playlist bei `t0`.
    func nowTitle(_ store: ProgrammeStore, _ id: String) async throws -> String? {
        try await store.nowNext(lookup: lookup(id), sourceID: playlist, at: Self.t0).now?.title
    }

    // MARK: Feeds

    /// Ein XMLTV-Feed: Sender mit Namen und optionalem Logo, Sendungen relativ zu `t0`.
    static func feed(channels: [EPGIconChannel], shows: [ReadOrderShow] = []) -> String {
        let sender = channels.map { channel in
            let namen = channel.names.map { "<display-name>\($0)</display-name>" }.joined()
            let icon = channel.icon.map { "<icon src=\"\($0)\"/>" } ?? ""
            return "<channel id=\"\(channel.id)\">\(namen)\(icon)</channel>"
        }.joined()
        let sendungen = shows.map { show in
            let start = EPGExternalFixtures.xmltvDate(at(show.from))
            let stop = EPGExternalFixtures.xmltvDate(at(show.to))
            return "<programme channel=\"\(show.id)\" start=\"\(start)\" stop=\"\(stop)\"><title>\(show.title)</title></programme>"
        }.joined()
        return "<tv>\(sender)\(sendungen)</tv>"
    }
}
