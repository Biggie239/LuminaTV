import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVProviders
@testable import IPTVSync

// Die Welt eines Laufs des Eigenschaftstests „Lesbarkeit nimmt nicht ab“ (`EPGReadabilityPropertyTests`).

// MARK: - Die Welt eines Laufs

/// Ein Gerät mit Playlist P (Bestand und Einstellung nach den Achsen) und Playlist Q.
struct ReadabilityWorld {
    let fx: AdoptionFixture
    let otherPlaylist: UUID
    let setting: EPGReadabilityPropertyTests.Setting
    let requests = EPGImportTableTests.Requests()

    static let derivableURL = "https://provider.example/get.php?username=u&password=p&type=m3u"
    static let bareURL = "https://bare.example/list.m3u"
    static let probes = ["das.de", "ohne.de", "alt.de", "ex.de"]
    /// Das Fenster deckt alle Fixtures ab: externe Feeds (2027), Bestände (2030), Importe (2099).
    static let window = Date(timeIntervalSince1970: 1_700_000_000)..<Date(timeIntervalSince1970: 4_200_000_000)

    init(state: EPGReadabilityPropertyTests.StoreState, setting: EPGReadabilityPropertyTests.Setting) async throws {
        self.setting = setting
        fx = try AdoptionFixture(
            isAppleTV: setting.isAppleTV, marker: setting.marker, address: setting.localAddress,
            playlistURL: Self.derivableURL
        )
        otherPlaylist = UUID()
        try seedSource(sourceID: otherPlaylist, in: fx.container)
        switch state {
        case .empty: break
        case .generationless: try fx.insertLegacyRow("ohne.de", "Ohne Generation", sourceID: fx.playlist.id)
        case .legacyPool: try fx.insertLegacyRow("alt.de", "Altpool", sourceID: nil)
        case .providerMarker: try await fx.seedOwnStore([("das.de", "Anbieter alt")], origin: .playlistHeader)
        case .customMarker: try await fx.seedOwnStore([("das.de", "Eigen alt")], origin: .custom)
        }
    }

    // MARK: Lesen

    /// Die lesbaren Sendungen beider Leser — einmal mit, einmal ohne Kennungsliste; beide müssen gleich sein.
    func readable(gateIsOpen: Bool) async throws -> Set<Reading> {
        var result: Set<Reading>?
        for lists in [true, false] {
            var pairs = Set<Reading>()
            for (label, playlist) in [("P", fx.playlist.id), ("Q", otherPlaylist)] {
                pairs.formUnion(try await readable(playlist, label: label, gateIsOpen: gateIsOpen, lists: lists))
            }
            if let result { #expect(result == pairs, "mit und ohne Kennungsliste verschieden") }
            result = pairs
        }
        return result ?? []
    }

    private func readable(_ playlist: UUID, label: String, gateIsOpen: Bool, lists: Bool) async throws -> Set<Reading> {
        let store = ProgrammeStore.make(modelContainer: fx.container)
        await store.setReadScopeGateForTesting(gateIsOpen)
        await store.setChannelListsEnabledForTesting(lists)
        var lookups: [String: LiveProgrammeLayout.ChannelLookup] = [:]
        for id in Self.probes {
            lookups[id] = LiveProgrammeLayout.channelLookup(tvgID: id, name: "", shiftSeconds: 0)
        }
        #expect(lookups.count == Self.probes.count, "jeder Prüfsender hat einen Lookup")
        // Die Playlist ist gelöscht: Ihre Lesung zeigt nichts mehr.
        guard try epgStoreOwnerExists(playlist, in: ModelContext(fx.container)) else { return [] }
        let read = try await store.programmes(
            lookups: Array(lookups.values), sourceID: playlist, window: Self.window, resolvingAt: Self.window.lowerBound
        )
        return Set(lookups.flatMap { id, lookup in
            (read.lanes[lookup] ?? []).map {
                Reading(reader: label, channel: id, start: $0.start, stop: $0.stop, title: $0.title)
            }
        })
    }

    // MARK: Schritte

    typealias Allowance = EPGReadabilityPropertyTests.Allowance

    func run(_ step: EPGReadabilityPropertyTests.Step) async throws -> Allowance {
        switch step {
        case .update: return .none
        case .act(let action):
            try await perform(action, on: fx)
            return Self.allowance(for: action)
        case .remote(let action):
            let remote = try AdoptionFixture(
                playlistID: fx.playlist.id, marker: setting.marker,
                address: setting.marker ? AdoptionFixture.legacyAddress : nil, playlistURL: Self.derivableURL
            )
            try await perform(action, on: remote)
            try await fx.device.receiveRows(from: remote.device)
            return Self.allowance(for: action)
        case .fetch(let result): return try await fetch(result)
        case .fullImport, .emptyPathImport, .silentRefresh: return try await importStep(step)
        case .overflow:
            let rows = (0..<5).map { index in
                epgRow(.create, UUID(), at: Double(index), name: "Fremd \(index)", flag: true, index: -10 + index)
            }
            try await fx.device.deliver(rows)
            // Erlaubt wie E17 (bekannte Folge von E4, C19): E und — für Q — der Stellvertreter P.
            return .stores([.ownP, .external])
        case .clear: return try await clear()
        case .closedGateRun: return try await closedGateRun()
        case .deletePlaylist, .reset: return try await remove(step)
        }
    }

    /// R1: Quelle gelöscht. R2: ausdrücklich aus oder sichtbarer Ersatz. Erlaubt nur, wenn die im Test
    /// nachgebaute Regel das Räumen erwartet **und** tatsächlich geräumt wurde.
    private func clear() async throws -> Allowance {
        let expected = try Self.expectedClear(fx.facts())
        let outcome = try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id)
        if case .cleared = outcome, expected { return .stores([.ownP]) }
        return .none
    }

    /// Playlist gelöscht oder Reset: erlaubt per Definition (§9.3).
    private func remove(_ step: EPGReadabilityPropertyTests.Step) async throws -> Allowance {
        if case .reset = step {
            try reset()
        } else {
            try fx.removePlaylist()
            _ = try await fx.cache.removeAll(sourceID: fx.playlist.id)
        }
        return .everyone
    }

    /// Reset: lokaler Store leer (Playlists, Änderungszeilen, Bestände, Meta, Katalog), Adressen gelöscht.
    private func reset() throws {
        let context = ModelContext(fx.container)
        try context.delete(model: Source.self)
        try context.delete(model: EPGSourceChange.self)
        try context.delete(model: CachedProgramme.self)
        try context.delete(model: CachedSourceMeta.self)
        try context.delete(model: CachedChannel.self)
        try context.save()
        try fx.device.store.deleteAll(entryID: fx.entryID)
    }

    // MARK: Erwartete Regeln (im Test nachgebaut, Plan §4.4)

    /// Darf ein Import den eigenen Bestand von P schreiben? Tabelle §4.4 samt „Erst Quelle laden".
    func expectedOwnImportWrites() async throws -> Bool {
        let facts = try fx.facts()
        switch facts.provider {
        case .explicitOff: return false
        case .unset:
            switch facts.adoption {
            case .notAdopted, .deleted: return true
            case .disabled, .enabled: return false
            }
        case .explicitOn:
            if facts.adoption == .notAdopted { return true }
            let proxy = facts.adoption == .enabled(effective: true, hasOwnMarker: false)
                && facts.ownStoreHasMarker && facts.ownDataIsCustom
            let addressHere = try await fx.device.repository.address(entryID: fx.entryID) != nil
            return !(proxy && addressHere)
        }
    }

    /// Soll geräumt werden? R1: E gelöscht, Daten `custom`. R2: Anbieter wirksam aus, P kein Stellvertreter,
    /// und ausdrücklich aus oder Ersatz sichtbar.
    static func expectedClear(_ facts: EPGStorePolicy.Facts) -> Bool {
        if facts.adoption == .deleted && facts.ownDataIsCustom { return true }
        let effectivelyOff: Bool
        switch facts.provider {
        case .explicitOn: effectivelyOff = false
        case .explicitOff: effectivelyOff = true
        case .unset: effectivelyOff = facts.adoption != .notAdopted && facts.adoption != .deleted
        }
        let proxy = facts.adoption == .enabled(effective: true, hasOwnMarker: false)
            && facts.ownStoreHasMarker && facts.ownDataIsCustom
        let visible = facts.adoption == .enabled(effective: true, hasOwnMarker: true)
        return effectivelyOff && !proxy && (facts.provider == .explicitOff || visible)
    }

    /// Der Marker des eigenen Bestands von P — hat ein Umschwenk stattgefunden?
    private func ownMarker() throws -> UUID? { try fx.meta(fx.playlist.id)?.activeProgrammeGeneration }

    private static func allowance(for action: EPGAdoptionAction) -> Allowance {
        switch action {
        // Quelle gelöscht oder ausgeschaltet: E und ihr Stellvertreter; P liest den eigenen Bestand ggf. nicht mehr.
        case .delete, .setEnabled(false): .stores([.ownP, .external])
        // Anbieter ausdrücklich aus: nur der eigene Bestand von P.
        case .setProviderEnabled(false): .stores([.ownP])
        default: .none
        }
    }

    /// Die Handlung über den echten Weg. Ohne Altfeld gibt es keine Übernahme: Der Anbieter-Schalter
    /// wird dann direkt gesetzt (wie bei jeder Playlist), alle anderen Handlungen sind nicht möglich.
    /// Eine gesperrte Handlung (Adresse fehlt, Apple TV) ändert nichts.
    private func perform(_ action: EPGAdoptionAction, on device: AdoptionFixture) async throws {
        do {
            try await device.adoption.adopt(playlist: device.playlist, action: action)
        } catch EPGAdoptionError.noLegacyField {
            if case .setProviderEnabled(let enabled) = action {
                try await device.device.repository.setProviderEnabled(playlist: device.playlist.id, enabled: enabled)
            }
        } catch is EPGAdoptionError {
            // gesperrt: keine Änderung
        } catch is EPGSourceError {
            // Handlung an einer Quelle, die es so nicht gibt: keine Änderung
        }
    }

    private func fetch(_ result: EPGReadabilityPropertyTests.FetchResult) async throws -> Allowance {
        let repository = fx.device.repository
        let refresher = EPGSourceRefresher(
            cache: fx.cache,
            loadAddress: { try await repository.address(entryID: $0) },
            download: { _, _ in
                switch result {
                case .success: return try EPGExternalFixtures.downloaded(EPGExternalFixtures.xmltv(count: 2, titlePrefix: "Extern"))
                case .failure: throw TransportFailure()
                case .cancel: throw CancellationError()
                }
            },
            orderGuard: fx.cache.orderCheck,
            clock: { EPGExternalFixtures.now }
        )
        do {
            let outcome = try await refresher.refreshEPGSource(entryID: fx.entryID)
            // Nur ein gelungener Umschwenk der Ersatzquelle darf etwas wegnehmen.
            if case .updated = outcome { return .stores([.ownP, .external]) }
        } catch is CancellationError {
            // Abbruch: der alte Stand bleibt.
        }
        return .none
    }

    private func importStep(_ step: EPGReadabilityPropertyTests.Step) async throws -> Allowance {
        let writes = try await expectedOwnImportWrites()
        let markerBefore = try ownMarker()
        let importer = SourceImporter(transport: transport(), store: fx.credentials, cache: fx.cache)
        switch step {
        case .emptyPathImport:
            // Der Anbieter nennt keine Adresse mehr (kein Kopf, keine Ableitung); die Altnutzlast bleibt.
            guard let reference = fx.playlist.credentialRef,
                  let secret = M3UCredentialPayload.secretData(
                      playlistURL: Self.bareURL, epgOverrideURL: setting.localAddress
                  )
            else { throw AdoptionFixtureError() }
            try fx.credentials.save(credentialRef: reference, secret: secret)
            _ = try await importer.import(fx.playlist)
        case .silentRefresh: _ = try await importer.refreshProgrammes(fx.playlist)
        default: _ = try await importer.import(fx.playlist)
        }
        // Erwartet **und** beobachtet: Die Tabelle erlaubt das Schreiben, und der Umschwenk fand statt.
        let swapped = try ownMarker() != markerBefore
        return writes && swapped ? .ownImport : .none
    }

    private func closedGateRun() async throws -> Allowance {
        let markerBefore = try ownMarker()
        fx.cache.setSourcesGateForTesting(false)
        defer { fx.cache.setSourcesGateForTesting(true) }
        let importer = SourceImporter(transport: transport(), store: fx.credentials, cache: fx.cache)
        _ = try await importer.import(fx.playlist)
        _ = try await importer.refreshProgrammes(fx.playlist)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try await fx.adoption.catchUpLocalAddresses(playlists: [fx.playlist]) == 0)
        // Der Altweg ist ein eigener Import wie heute — erlaubt, wenn er tatsächlich umgeschwenkt hat.
        let swapped = try ownMarker() != markerBefore
        return swapped ? .ownImport : .none
    }

    private func transport() -> HTTPTransport {
        let requests = requests
        let bare = "#EXTM3U\n#EXTINF:-1 tvg-id=\"das.de\",Das Erste\nhttp://host/stream/1.ts"
        return HTTPTransport { url in
            requests.note(url)
            switch url.host {
            case EPGImportTableTests.customHost, "neu.example.test":
                return Data(EPGImportTableTests.xmltv("Eigen neu").utf8)
            case EPGImportTableTests.headerHost: return Data(EPGImportTableTests.xmltv("Anbieter neu").utf8)
            case "bare.example": return Data(bare.utf8)
            default:
                if url.path.hasSuffix("xmltv.php") { return Data(EPGImportTableTests.xmltv("Abgeleitet").utf8) }
                return Data(EPGImportTableTests.m3u.utf8)
            }
        }
    }
}
