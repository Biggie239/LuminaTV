import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Ein Schalter, den ein Test zwischen Auslösen und Schreiben umlegt (Jugendschutz fällt zu).
final class ActionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isOn: Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

/// Gerüst der Fassaden-Tests (B-905 PR 6b): die Übernahme-Ausstattung plus die Fassade mit offenem Schalter.
struct ActionsFixture {
    let fx: AdoptionFixture
    let actions: EPGSourceActions
    static let allow: SourceWriteProceed = { true }
    static let localisedName = "Lokalisierter Name"

    var repository: EPGSourceRepository { fx.device.repository }

    init(
        marker: Bool = true, address: String? = AdoptionFixture.legacyAddress,
        credentials: (any CredentialStoring)? = nil, isOffered: Bool = true, playlistID: UUID = UUID()
    ) throws {
        fx = try AdoptionFixture(playlistID: playlistID, marker: marker, address: address)
        actions = EPGSourceActions(
            sources: fx.device.repository, credentials: credentials ?? fx.credentials, isAppleTV: false,
            isOffered: { isOffered }
        )
    }

    func rows() async throws -> [EPGChangeRow] { try await fx.rows() }

    /// Eine eigene Quelle über den gewöhnlichen Weg (so entsteht sie auch in der App).
    @discardableResult
    func addOwn(_ name: String, host: String = "epg.example.test") async throws -> UUID {
        try await repository.create(name: name, address: "https://\(host)/\(name).xml")
    }

    /// Weitere M3U-Playlists mit Marker-Altfeld und gültiger Adresse in der Nutzlast.
    func addLegacyPlaylists(count: Int) throws -> [UUID] {
        try (0..<count).map { index in
            let id = UUID()
            let ref = UUID()
            let secret = try #require(M3UCredentialPayload.secretData(
                playlistURL: "https://p\(index).example/list.m3u", epgOverrideURL: "https://epg\(index).example/x.xml"
            ))
            try fx.credentials.save(credentialRef: ref, secret: secret)
            try seedSource(
                SourceSnapshot(
                    id: id, kind: .m3uURL, displayName: "Playlist \(index)", credentialRef: ref, createdAt: epgT0,
                    epgOverrideSetAt: epgT0
                ),
                in: fx.container
            )
            return id
        }
    }

    /// Wartet (gedeckelt), bis ein Aufrufer auf die Nutzerdaten-Sperre dieser Playlist wartet — der Beleg, dass seine
    /// Handlung ausgelöst und ihre Prüfung erfasst ist, bevor der Test etwas ändert.
    func waitForWaiter(_ playlist: UUID) async -> Bool {
        for _ in 0..<1000 {
            if await SourceWriteGate.syncedUserData.state(sourceID: playlist).waiting > 0 { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    func guardRow(_ kind: EPGChangeKind) async throws -> [EPGChangeRow] { try await rows().filter { $0.kind == kind } }
}

/// B-905 PR 6b, Plan §24.5 W-01 bis W-13, W-20, W-21 und §24.15 A-1, A-4, A-5: die Fassade der Listen-Handlungen.
@Suite struct EPGSourceActionsTests {
    // MARK: - W-01 bis W-03: eigene Quellen

    @Test func togglingInsertsOneRowAndSetsNoLocalState() async throws {
        let ctx = try ActionsFixture()
        let id = try await ctx.addOwn("Eins")
        let before = try await ctx.rows().count

        try await ctx.actions.setEnabled(
            entryID: id, enabled: false, legacyPlaylist: nil, adoptionName: ActionsFixture.localisedName,
            proceed: ActionsFixture.allow
        )

        let rows = try await ctx.rows()
        #expect(rows.count == before + 1, "genau eine Zeile")
        let toggle = try #require(rows.first { $0.kind == .enabled })
        #expect(toggle.entryID == id)
        #expect(toggle.flag == false)
        #expect(try await ctx.repository.settings().entry(id)?.isEnabled == false)
    }

    @Test func enablingASixthSourceIsRefusedAtTheWriteSite() async throws {
        let ctx = try ActionsFixture()
        var ids: [UUID] = []
        for index in 0..<5 { ids.append(try await ctx.addOwn("Q\(index)")) }
        try await ctx.repository.setEnabled(entryID: ids[4], enabled: false)
        let sixth = try await ctx.addOwn("Sechste")
        try await ctx.repository.setEnabled(entryID: sixth, enabled: false)
        // Veralteter Stand der Oberfläche: Sie zeigt noch Platz, in Wahrheit sind inzwischen fünf eingeschaltet.
        try await ctx.repository.setEnabled(entryID: ids[4], enabled: true)
        let before = try await ctx.rows().count

        await #expect(throws: EPGSourceError.limitReached) {
            try await ctx.actions.setEnabled(
                entryID: sixth, enabled: true, legacyPlaylist: nil, adoptionName: "", proceed: ActionsFixture.allow
            )
        }
        #expect(try await ctx.rows().count == before)
    }

    @Test func aWriteOnADeletedSourceReportsAndChangesNothing() async throws {
        let ctx = try ActionsFixture()
        let id = try await ctx.addOwn("Weg")
        try await ctx.repository.delete(entryID: id)
        let before = try await ctx.rows().count

        await #expect(throws: EPGSourceError.unknownSource) {
            try await ctx.actions.setEnabled(
                entryID: id, enabled: false, legacyPlaylist: nil, adoptionName: "", proceed: ActionsFixture.allow
            )
        }
        #expect(try await ctx.rows().count == before)
    }

    // MARK: - W-04 bis W-09: Altfeld und Anbieter

    @Test func togglingALegacyRowAdoptsWithTheLocalisedName() async throws {
        let ctx = try ActionsFixture()
        let entryID = ctx.fx.entryID

        try await ctx.actions.setEnabled(
            entryID: entryID, enabled: false, legacyPlaylist: ctx.fx.playlist.id,
            adoptionName: ActionsFixture.localisedName, proceed: ActionsFixture.allow
        )

        let rows = try await ctx.rows()
        let adopt = try #require(rows.first { $0.kind == .adopt })
        #expect(adopt.displayName == ActionsFixture.localisedName, "nie der deutsche Vorgabename aus dem Paket (B-4)")
        #expect(rows.filter { $0.kind == .enabled }.count == 1)
        #expect(rows.count == 2)
        #expect(try await ctx.repository.settings().entry(entryID)?.isEnabled == false)
    }

    @Test func aStaleLegacyRowActsOnTheAdoptedSource() async throws {
        let ctx = try ActionsFixture()
        // Ein anderes Fenster (oder Gerät) hat das Altfeld inzwischen übernommen.
        try await ctx.fx.adoption.adopt(playlist: ctx.fx.playlist, action: .rename("Anderswo"))

        try await ctx.actions.setEnabled(
            entryID: ctx.fx.entryID, enabled: false, legacyPlaylist: ctx.fx.playlist.id,
            adoptionName: ActionsFixture.localisedName, proceed: ActionsFixture.allow
        )

        let rows = try await ctx.rows()
        #expect(rows.filter { $0.kind == .adopt }.count == 1, "keine zweite Übernahme")
        #expect(rows.filter { $0.kind == .enabled }.count == 1)
        #expect(try await ctx.repository.settings().entry(ctx.fx.entryID)?.name == "Anderswo")
    }

    @Test func aLegacyRowWithoutAddressRefusesTheSwitch() async throws {
        let ctx = try ActionsFixture(address: nil)

        await #expect(throws: EPGAdoptionError.addressMissingOnDevice) {
            try await ctx.actions.setEnabled(
                entryID: ctx.fx.entryID, enabled: false, legacyPlaylist: ctx.fx.playlist.id,
                adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        await #expect(throws: EPGAdoptionError.addressMissingOnDevice) {
            try await ctx.actions.setProviderEnabled(
                playlist: ctx.fx.playlist.id, enabled: false, adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        #expect(try await ctx.rows().isEmpty)
        #expect(try ctx.fx.versionCount(of: ctx.fx.entryID) == 0)
    }

    @Test func anUnreadableSecretIsNeverTreatedAsMissing() async throws {
        let base = try ActionsFixture()
        let unreadable = ActionUnavailableCredentials()
        let ctx = EPGSourceActions(
            sources: base.repository, credentials: unreadable, isAppleTV: false, isOffered: { true }
        )

        await #expect(throws: EPGAdoptionError.credentialUnavailable) {
            try await ctx.setEnabled(
                entryID: base.fx.entryID, enabled: false, legacyPlaylist: base.fx.playlist.id,
                adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        #expect(try await base.rows().isEmpty)
    }

    @Test func providerToggleAdoptsOnlyWhenALegacyFieldExists() async throws {
        let withField = try ActionsFixture(marker: true)
        try await withField.actions.setProviderEnabled(
            playlist: withField.fx.playlist.id, enabled: false, adoptionName: ActionsFixture.localisedName,
            proceed: ActionsFixture.allow
        )
        let adopted = try await withField.rows()
        #expect(adopted.filter { $0.kind == .adopt }.count == 1)
        #expect(adopted.filter { $0.kind == .providerEnabled }.count == 1)

        let without = try ActionsFixture(marker: false)
        try await without.actions.setProviderEnabled(
            playlist: without.fx.playlist.id, enabled: false, adoptionName: ActionsFixture.localisedName,
            proceed: ActionsFixture.allow
        )
        let ordinary = try await without.rows()
        #expect(ordinary.filter { $0.kind == .adopt }.isEmpty, "ohne Altfeld gibt es nichts zu übernehmen")
        #expect(ordinary.map(\.kind) == [.providerEnabled])
        #expect(ordinary.first?.flag == false)
        #expect(try without.fx.versionCount(of: without.fx.entryID) == 0)
    }

    @Test func aProviderWriteForADeletedPlaylistWritesNothing() async throws {
        let ctx = try ActionsFixture(marker: false)
        try ctx.fx.removePlaylist()

        await #expect(throws: EPGAdoptionError.unknownPlaylist) {
            try await ctx.actions.setProviderEnabled(
                playlist: ctx.fx.playlist.id, enabled: false, adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        #expect(try await ctx.rows().isEmpty)
    }

    // MARK: - W-12, A-5: Umsortieren

    @Test func movingALegacyRowAdoptsAtThePosition() async throws {
        let ctx = try ActionsFixture()
        let first = try await ctx.addOwn("A")
        let second = try await ctx.addOwn("B")

        let outcome = try await ctx.actions.reorder(
            .adoptLegacy(playlist: ctx.fx.playlist.id, position: 1), adoptionName: ActionsFixture.localisedName,
            proceed: ActionsFixture.allow
        )

        #expect(outcome == .changed)
        let order = try await ctx.repository.settings().liveEntries.map(\.entryID)
        #expect(order == [first, ctx.fx.entryID, second])
        #expect(try await ctx.guardRow(.adopt).first?.displayName == ActionsFixture.localisedName)
    }

    @Test func aReorderWithoutChangeEndsThePendingOrder() async throws {
        let ctx = try ActionsFixture()
        let first = try await ctx.addOwn("A")
        let second = try await ctx.addOwn("B")
        let before = try await ctx.rows().count

        let same = try await ctx.actions.reorder(
            .reorder(entryIDs: [first, second]), adoptionName: "", proceed: ActionsFixture.allow
        )
        let unknown = try await ctx.actions.reorder(
            .reorder(entryIDs: [UUID(), first]), adoptionName: "", proceed: ActionsFixture.allow
        )
        let none = try await ctx.actions.reorder(.none, adoptionName: "", proceed: ActionsFixture.allow)
        let real = try await ctx.actions.reorder(
            .reorder(entryIDs: [second, first]), adoptionName: "", proceed: ActionsFixture.allow
        )

        #expect(same == .unchanged)
        #expect(unknown == .unchanged, "eine unbekannte Kennung ändert nichts")
        #expect(none == .unchanged)
        #expect(real == .changed)
        #expect(try await ctx.rows().count > before)
    }

    @Test func aMarkerChangeBeforeTheProviderWriteIsDecidedUnderTheLock() async throws {
        // Die Playlist trägt beim Auslösen noch kein Altfeld; während die Handlung auf die Sperre wartet, setzt
        // eine 1.4-App den Marker. Die Entscheidung fällt erst unter der Sperre: übernommen, nicht nur gewöhnlich.
        let ctx = try ActionsFixture(marker: false)
        let playlist = ctx.fx.playlist.id
        let write = try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .syncedUserData) {
            let write = Task {
                try await ctx.actions.setProviderEnabled(
                    playlist: playlist, enabled: false, adoptionName: ActionsFixture.localisedName,
                    proceed: ActionsFixture.allow
                )
            }
            #expect(await ctx.waitForWaiter(playlist), "die Handlung wartet auf die Sperre, ohne Marker ausgelöst")
            try ctx.fx.setMarker(epgT0)
            return write
        }
        try await write.value

        let rows = try await ctx.rows()
        #expect(rows.filter { $0.kind == .adopt }.count == 1, "mit dem Marker unter der Sperre wird übernommen")
        #expect(rows.filter { $0.kind == .providerEnabled }.count == 1)
    }

    // MARK: - W-21: Schalter zu

    @Test func closedGateActionsWriteNothing() async throws {
        let ctx = try ActionsFixture(isOffered: false)

        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.setEnabled(
                entryID: ctx.fx.entryID, enabled: false, legacyPlaylist: ctx.fx.playlist.id,
                adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.setProviderEnabled(
                playlist: ctx.fx.playlist.id, enabled: false, adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        await #expect(throws: EPGSourceActionError.notOffered) {
            try await ctx.actions.reorder(
                .adoptLegacy(playlist: ctx.fx.playlist.id, position: 0), adoptionName: "X", proceed: ActionsFixture.allow
            )
        }
        #expect(try await ctx.rows().isEmpty)
        #expect(try ctx.fx.versionCount(of: ctx.fx.entryID) == 0)
        #expect(ctx.fx.device.backend.count == 0)
    }
}

/// Ein Zugangsspeicher, der vorübergehend nicht lesbar ist (gesperrtes Gerät).
private final class ActionUnavailableCredentials: CredentialStoring, @unchecked Sendable {
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data { throw KeychainCredentialStoreError.unavailable(-25308) }
    func delete(credentialRef: UUID) {}
    func remove(credentialRef: UUID) -> Bool { true }
    func removeReporting(credentialRef: UUID) -> CredentialRemoval { .removed }
}
