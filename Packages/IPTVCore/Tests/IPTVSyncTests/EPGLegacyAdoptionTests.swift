import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 4, Plan §5.2: `EPGLegacyAdoption.adopt` — einmalig, idempotent, ein Speichervorgang, nur
/// auf Nutzerhandlung. Die Sonderfälle: Löschen ohne Adresse, Adresse fehlt, Apple TV.
@Suite struct EPGLegacyAdoptionTests {
    // MARK: - Abgeleitete Kennung

    @Test func theDerivedEntryIDIsDeterministicAndPinned() {
        let one = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let two = UUID(uuidString: "A1B2C3D4-0000-4000-8000-000000000002")!
        // Fester Wert: Alle Geräte müssen dieselbe Kennung ableiten; das Format darf sich nie ändern.
        #expect(EPGLegacyAdoption.entryID(forPlaylist: one).uuidString == "8270BE9B-7995-5B36-A3E3-A73A93018083")
        #expect(EPGLegacyAdoption.entryID(forPlaylist: two).uuidString == "D52C6681-B273-5484-B863-AC29C597CA02")
        #expect(EPGLegacyAdoption.entryID(forPlaylist: one) == EPGLegacyAdoption.entryID(forPlaylist: one))
        #expect(EPGLegacyAdoption.entryID(forPlaylist: one) != EPGLegacyAdoption.entryID(forPlaylist: two))
    }

    // MARK: - Ein Speichervorgang

    @Test func theFirstActionInsertsTheAdoptionAndItsOwnRowTogether() async throws {
        let fx = try AdoptionFixture()

        let result = try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Mein Guide"))

        #expect(result == .adopted(entryID: fx.entryID))
        let rows = try await fx.rows()
        let adopt = try #require(rows.first { $0.kind == .adopt })
        let name = try #require(rows.first { $0.kind == .name })
        #expect(rows.count == 2)
        #expect(adopt.entryID == fx.entryID)
        #expect(adopt.counter == 0, "Ausgangswerte tragen Zähler 0")
        #expect(adopt.legacyPlaylistSourceID == fx.playlist.id)
        #expect(adopt.flag == true)
        #expect(adopt.sortIndex == 0)
        #expect(adopt.addressVersionID != nil)
        #expect(adopt.displayName == "XMLTV-Adresse von Meine Playlist")
        #expect(name.counter == 1, "die Handlung schlägt jeden Ausgangswert")
        #expect(name.displayName == "Mein Guide")
        let entry = try #require(try await fx.settings().entry(fx.entryID))
        #expect(entry.name == "Mein Guide")
        #expect(entry.legacyPlaylistSourceID == fx.playlist.id)
        #expect(try await fx.settings().adoptedPlaylistIDs == [fx.playlist.id])
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == AdoptionFixture.legacyAddress)
    }

    @Test(arguments: [
        EPGAdoptionAction.rename("X"), .setEnabled(false), .setInterval(hours: 24), .moveTo(position: 0),
        .delete, .setProviderEnabled(false), .setProviderInterval(hours: 6),
        .setAddress("https://neu.example.test/x.xml")
    ])
    func everyActionAdoptsAndLeavesThePlaylistAndPayloadUntouched(_ action: EPGAdoptionAction) async throws {
        let fx = try AdoptionFixture()
        let fieldsBefore = try fx.sourceFields()
        let payloadBefore = try fx.payloadBytes()

        let result = try await fx.adoption.adopt(playlist: fx.playlist, action: action)

        #expect(result == .adopted(entryID: fx.entryID))
        #expect(try await fx.settings().adoptedPlaylistIDs == [fx.playlist.id])
        // A13, §5.4: `Source` und Nutzlast bleiben Byte für Byte, der Marker bleibt gesetzt.
        #expect(try fx.sourceFields() == fieldsBefore)
        #expect(try fx.payloadBytes() == payloadBefore)
    }

    @Test func theProviderSwitchAsFirstActionAdoptsAndSwitchesTheProvider() async throws {
        let fx = try AdoptionFixture()

        try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(true))

        let settings = try await fx.settings()
        #expect(settings.providerEnabledByPlaylist[fx.playlist.id] == true)
        #expect(settings.adoptedPlaylistIDs == [fx.playlist.id])
        let row = try #require(try await fx.rows().first { $0.kind == .providerEnabled })
        #expect(row.entryID == fx.playlist.id)
        #expect(row.counter == 1)
    }

    // MARK: - Einmalig und idempotent

    @Test func aSecondActionFindsTheSourceAndAddsNoSecondAdoption() async throws {
        let fx = try AdoptionFixture()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Eins"))

        let second = try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Zwei"))

        #expect(second == .alreadyAdopted(entryID: fx.entryID))
        let rows = try await fx.rows()
        #expect(rows.filter { $0.kind == .adopt }.count == 1)
        #expect(try await fx.settings().entries.count == 1)
        #expect(try await fx.settings().entry(fx.entryID)?.name == "Zwei", "die spätere Änderung überlebt")
        #expect(try await fx.versionCount(of: fx.entryID) == 1, "kein zweiter Schlüsselbund-Eintrag")
    }

    @Test func twoParallelAdoptionsOnOneDeviceYieldOneSource() async throws {
        let fx = try AdoptionFixture()
        async let first = fx.adoption.adopt(playlist: fx.playlist, action: .rename("Erste"))
        async let second = fx.adoption.adopt(playlist: fx.playlist, action: .setInterval(hours: 24))

        let results = try await [first, second]

        #expect(results.filter { if case .adopted = $0 { true } else { false } }.count == 1)
        #expect(results.filter { if case .alreadyAdopted = $0 { true } else { false } }.count == 1)
        #expect(try await fx.rows().filter { $0.kind == .adopt }.count == 1)
        #expect(try await fx.settings().entries.count == 1)
        let entry = try #require(try await fx.settings().entry(fx.entryID))
        #expect(entry.intervalHours == 24)
        #expect(entry.name == "Erste")
    }

    @Test func aLaterChangeAndTheDeletionSurviveTheAdoption() async throws {
        let fx = try AdoptionFixture()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setEnabled(false))
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setInterval(hours: 48))
        #expect(try await fx.settings().entry(fx.entryID)?.isEnabled == false)
        #expect(try await fx.settings().entry(fx.entryID)?.intervalHours == 48)

        try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        // Eine weitere Handlung, ein wiederholtes Löschen und eine nachgereichte Übernahme-Zeile
        // beleben nichts.
        try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        try await fx.device.deliver([epgRow(
            .adopt, fx.entryID, at: 9_999, name: "Wieder", flag: true, index: 0, playlist: fx.playlist.id
        )])

        #expect(try await fx.settings().entry(fx.entryID)?.isDeleted == true)
        #expect(try await fx.settings().adoptedPlaylistIDs == [fx.playlist.id], "übernommen bleibt übernommen")
        #expect(try await fx.versionCount(of: fx.entryID) == 0, "Löschen räumt alle Fassungen")
    }

    @Test func theNewSourceTakesTheEndOfTheList() async throws {
        let fx = try AdoptionFixture()
        let other = try await fx.device.repository.create(name: "Andere", address: "https://a.example.test/g.xml")

        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        let order = try await fx.settings().liveEntries.map(\.entryID)
        #expect(order == [other, fx.entryID])
    }

    @Test func movingTheAdoptedSourceReordersTheList() async throws {
        let fx = try AdoptionFixture()
        let first = try await fx.device.repository.create(name: "Eins", address: "https://a.example.test/g.xml")
        let second = try await fx.device.repository.create(name: "Zwei", address: "https://b.example.test/g.xml")

        try await fx.adoption.adopt(playlist: fx.playlist, action: .moveTo(position: 0))

        #expect(try await fx.settings().liveEntries.map(\.entryID) == [fx.entryID, first, second])
    }

    // MARK: - Sonderfälle

    @Test func deletingNeedsNoAddressAndCreatesNoVersion() async throws {
        let fx = try AdoptionFixture(address: nil)

        let result = try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)

        #expect(result == .adopted(entryID: fx.entryID))
        let rows = try await fx.rows()
        #expect(rows.map(\.kindRaw).sorted() == ["adopt", "delete"])
        #expect(try #require(rows.first { $0.kind == .adopt }).addressVersionID == nil)
        #expect(try await fx.settings().entry(fx.entryID)?.isDeleted == true)
        #expect(fx.device.backend.count == 0, "kein Konto, nicht einmal ein Vermerk")
    }

    @Test func aMissingAddressBlocksEverythingButDeleteAndEnteringOne() async throws {
        let blocked: [EPGAdoptionAction] = [
            .rename("X"), .setEnabled(false), .setInterval(hours: 12), .moveTo(position: 0),
            .setProviderEnabled(true), .setProviderInterval(hours: 6)
        ]
        for action in blocked {
            let fx = try AdoptionFixture(address: nil)
            await #expect(throws: EPGAdoptionError.addressMissingOnDevice) {
                try await fx.adoption.adopt(playlist: fx.playlist, action: action)
            }
            #expect(try await fx.rows().isEmpty, "\(action): nichts geschrieben")
            #expect(fx.device.backend.count == 0)
        }
    }

    @Test func enteringAnAddressAdoptsWithTheInputWhenTheStoredOneIsMissing() async throws {
        let fx = try AdoptionFixture(address: nil)
        let entered = "https://eingabe.example.test/guide.xml"

        try await fx.adoption.adopt(playlist: fx.playlist, action: .setAddress(entered))

        let rows = try await fx.rows()
        #expect(try #require(rows.first { $0.kind == .adopt }).addressVersionID == nil)
        #expect(try #require(rows.first { $0.kind == .address }).counter == 1)
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == entered)
        #expect(try await fx.versionCount(of: fx.entryID) == 1)
    }

    @Test func enteringAnAddressKeepsTheInitialValueSoAParallelAdoptionCannotOverrideIt() async throws {
        let fx = try AdoptionFixture()
        let entered = "https://eingabe.example.test/guide.xml"

        try await fx.adoption.adopt(playlist: fx.playlist, action: .setAddress(entered))

        let rows = try await fx.rows()
        let adopt = try #require(rows.first { $0.kind == .adopt })
        let change = try #require(rows.first { $0.kind == .address })
        #expect(adopt.counter == 0)
        #expect(change.counter == 1)
        #expect(adopt.addressVersionID != change.addressVersionID)
        #expect(try await fx.versionCount(of: fx.entryID) == 2)
        // Die Eingabe gilt; der Ausgangswert bleibt als Rückfall lokal liegen.
        #expect(try await fx.device.repository.address(entryID: fx.entryID) == entered)
        let initial = try #require(adopt.addressVersionID)
        #expect(try fx.device.store.load(entryID: fx.entryID, version: initial) == AdoptionFixture.legacyAddress)
    }

    @Test func aMarkerFieldOnTheAppleTVIsAdoptedOnlyByDeleting() async throws {
        let fx = try AdoptionFixture(isAppleTV: true)
        let blocked: [EPGAdoptionAction] = [
            .rename("X"), .setEnabled(false), .setProviderEnabled(false), .setAddress("https://x.example.test/a.xml")
        ]
        for action in blocked {
            await #expect(throws: EPGAdoptionError.blockedOnAppleTV) {
                try await fx.adoption.adopt(playlist: fx.playlist, action: action)
            }
        }
        #expect(try await fx.rows().isEmpty)

        try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)

        #expect(try await fx.settings().entry(fx.entryID)?.isDeleted == true)
    }

    @Test func aFieldWithoutAMarkerIsNeverAdopted() async throws {
        // A29: Eine 1.4-App hat den Marker vor der Übernahme gelöscht — der Eintrag verschwindet, das ist die
        // Handlung des Nutzers. Dasselbe gilt für die Adresse nur auf dem Apple TV (E3 a, kein Marker).
        let fx = try AdoptionFixture(marker: false)
        await #expect(throws: EPGAdoptionError.noLegacyField) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }
        await #expect(throws: EPGAdoptionError.noLegacyField) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        }
        #expect(try await fx.rows().isEmpty)

        let tv = try AdoptionFixture(isAppleTV: true, marker: false)
        await #expect(throws: EPGAdoptionError.noLegacyField) {
            try await tv.adoption.adopt(playlist: tv.playlist, action: .delete)
        }
    }

    @Test func theMarkerClearedBy14BeforeTheAdoptionRemovesTheEntry() async throws {
        let fx = try AdoptionFixture()
        try fx.setMarker(nil)

        await #expect(throws: EPGAdoptionError.noLegacyField) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }
        #expect(try await fx.rows().isEmpty)
        #expect(try await fx.settings().adoptedPlaylistIDs.isEmpty)
    }

    @Test func after14ChangesOrDeletesTheFieldTheAdoptedSourceStaysAndNothingIsWritten() async throws {
        // A28: 2.0 liest das Altfeld nach der Übernahme nicht mehr und schreibt es nie.
        let fx = try AdoptionFixture()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
        let address = try await fx.device.repository.address(entryID: fx.entryID)

        try fx.overwritePayload(address: "https://vierzehn.example.test/anders.xml")
        try fx.setMarker(nil)
        let touched = try fx.payloadBytes()
        let fieldsBefore = try fx.sourceFields()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Danach"))
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setEnabled(false))

        #expect(try await fx.device.repository.address(entryID: fx.entryID) == address, "die Liste folgt dem Altfeld nicht")
        #expect(try fx.payloadBytes() == touched, "2.0 schreibt die Nutzlast nie um")
        #expect(try fx.sourceFields() == fieldsBefore, "und den Marker nie")
        #expect(try await fx.settings().entry(fx.entryID)?.name == "Danach")
    }

    @Test func anInvalidInputWritesNothing() async throws {
        let fx = try AdoptionFixture()
        await #expect(throws: EPGSourceError.invalidAddress) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .setAddress("ftp://x.example.test/a.xml"))
        }
        await #expect(throws: EPGSourceError.invalidName) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("   "))
        }
        await #expect(throws: EPGSourceError.invalidInterval) {
            try await fx.adoption.adopt(playlist: fx.playlist, action: .setInterval(hours: 7))
        }
        #expect(try await fx.rows().isEmpty)
        #expect(fx.device.backend.count == 0)
    }

    @Test func anUnavailableSecretIsNotTreatedAsAMissingAddress() async throws {
        let fx = try AdoptionFixture()
        let unavailable = UnavailableCredentials()
        let adoption = EPGLegacyAdoption(
            sources: fx.device.repository, cache: fx.cache, credentials: unavailable, isAppleTV: false
        )
        await #expect(throws: EPGAdoptionError.credentialUnavailable) {
            try await adoption.adopt(playlist: fx.playlist, action: .rename("X"))
        }
        #expect(try await fx.rows().isEmpty)
    }
}

/// Ein Zugangsspeicher, der vorübergehend nicht lesbar ist (gesperrtes Gerät).
private final class UnavailableCredentials: CredentialStoring, @unchecked Sendable {
    func save(credentialRef: UUID, secret: Data) throws {}
    func load(credentialRef: UUID) throws -> Data { throw KeychainCredentialStoreError.unavailable(-25308) }
    func delete(credentialRef: UUID) {}
    func remove(credentialRef: UUID) -> Bool { true }
    func removeReporting(credentialRef: UUID) -> CredentialRemoval { .removed }
}
