import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 4: **Zwei-Geräte-Simulation der Übernahme** (Plan §9.1, E12 b). Zwei Container, zwei
/// Schlüsselbund-Attrappen, zwei Uhren; Zeilen und Fassungen reisen getrennt, verzögert, in umgekehrter
/// Folge und unvollständig. Ein echter Zwei-Geräte-Nachweis (iCloud) fehlt bewusst (E12 b).
@Suite struct EPGLegacyAdoptionTwoDeviceTests {
    private let day: TimeInterval = 86_400

    private func pair() throws -> (a: AdoptionFixture, b: AdoptionFixture) {
        let id = UUID()
        return (try AdoptionFixture(playlistID: id), try AdoptionFixture(playlistID: id))
    }

    private func exchange(_ a: AdoptionFixture, _ b: AdoptionFixture, reversed: Bool = false) async throws {
        if reversed {
            try await a.device.receiveRows(from: b.device)
            try await b.device.receiveRows(from: a.device)
        } else {
            try await b.device.receiveRows(from: a.device)
            try await a.device.receiveRows(from: b.device)
        }
    }

    // A1, A8: zwei Geräte übernehmen dasselbe Altfeld mit verschiedenen Handlungen
    @Test(arguments: [false, true])
    func twoDevicesAdoptingInParallelYieldOneSourceAndKeepBothChanges(_ reversed: Bool) async throws {
        let (a, b) = try pair()
        try await a.adoption.adopt(playlist: a.playlist, action: .rename("Von A"))
        try await b.adoption.adopt(playlist: b.playlist, action: .setEnabled(false))

        try await exchange(a, b, reversed: reversed)

        let (left, right) = try await (a.settings(), b.settings())
        #expect(left == right)
        #expect(left.entries.count == 1)
        #expect(left.entry(a.entryID)?.name == "Von A")
        #expect(left.entry(a.entryID)?.isEnabled == false)
        #expect(left.adoptedPlaylistIDs == [a.playlist.id])
    }

    // A21: Ohne Fassungsabgleich bleibt jedes Gerät mit seiner eigenen arbeitsfähig
    @Test func eachDeviceStaysOperableWithItsOwnVersion() async throws {
        let (a, b) = try pair()
        try await a.adoption.adopt(playlist: a.playlist, action: .rename("Von A"))
        try await b.adoption.adopt(playlist: b.playlist, action: .rename("Von B"))
        try await exchange(a, b)

        #expect(try await a.device.repository.address(entryID: a.entryID) == AdoptionFixture.legacyAddress)
        #expect(try await b.device.repository.address(entryID: b.entryID) == AdoptionFixture.legacyAddress)
        #expect(try a.versionCount(of: a.entryID) == 1)
        #expect(try b.versionCount(of: b.entryID) == 1)
    }

    // A5: die Uhr eines Geräts geht einen Tag vor; die ausdrückliche Handlung des anderen gewinnt trotzdem
    @Test(arguments: [false, true])
    func aLaterExplicitChangeBeatsTheOtherDevicesInitialValuesEvenWithAClockAhead(_ reversed: Bool) async throws {
        let (a, b) = try pair()
        b.device.clock.set(epgT0.addingTimeInterval(day))
        try await b.adoption.adopt(playlist: b.playlist, action: .setInterval(hours: 6))
        a.device.clock.set(epgT0.addingTimeInterval(60))
        try await a.adoption.adopt(playlist: a.playlist, action: .rename("Meine Wahl"))

        try await exchange(a, b, reversed: reversed)

        #expect(try await a.settings().entry(a.entryID)?.name == "Meine Wahl")
        #expect(try await b.settings().entry(a.entryID)?.name == "Meine Wahl")
        #expect(try await a.settings() == b.settings())
    }

    // A2: die Löschung gewinnt in jeder Ankunftsfolge
    @Test(arguments: [false, true])
    func aDeletionSurvivesTheOtherDevicesAdoptionAndChanges(_ reversed: Bool) async throws {
        let (a, b) = try pair()
        try await a.adoption.adopt(playlist: a.playlist, action: .delete)
        try await b.adoption.adopt(playlist: b.playlist, action: .rename("Neuer Name"))
        try await b.adoption.adopt(playlist: b.playlist, action: .setAddress("https://b.example.test/neu.xml"))

        try await exchange(a, b, reversed: reversed)

        #expect(try await a.settings().entry(a.entryID)?.isDeleted == true)
        #expect(try await b.settings().entry(a.entryID)?.isDeleted == true)
        #expect(try await a.settings().adoptedPlaylistIDs == [a.playlist.id])
    }

    // A21, A22: Zeilen und Fassungen reisen getrennt und verzögert
    @Test func rowsAndVersionsTravelSeparatelyAndInEitherOrder() async throws {
        let (a, b) = try pair()
        // B hat die Nutzlast, aber keine eigene Fassung dieser Quelle — wie ein Gerät, das die Zeilen eher
        // sieht als den Schlüsselbund.
        try await a.adoption.adopt(playlist: a.playlist, action: .rename("Von A"))

        try await b.device.receiveRows(from: a.device)
        #expect(try await b.device.repository.address(entryID: a.entryID) == nil, "Adresse fehlt auf diesem Gerät")
        #expect(try await b.rows().count == 2)

        b.device.receiveVersions(from: a.device)
        #expect(try await b.device.repository.address(entryID: a.entryID) == AdoptionFixture.legacyAddress)

        // Umgekehrt: erst die Fassung, dann die Zeilen. Eine Fassung ohne Zeile wird nie gelöscht.
        let c = try AdoptionFixture(playlistID: a.playlist.id)
        c.device.receiveVersions(from: a.device)
        #expect(try c.versionCount(of: a.entryID) == 1)
        try await c.device.receiveRows(from: a.device)
        #expect(try await c.device.repository.address(entryID: a.entryID) == AdoptionFixture.legacyAddress)
    }

    // A10: unvollständig übertragen
    @Test func aPartialTransferStillYieldsAValidState() async throws {
        let (a, b) = try pair()
        try await a.adoption.adopt(playlist: a.playlist, action: .rename("Von A"))
        let rows = try await a.rows()

        try await b.device.deliver(rows.filter { $0.kind == .name })
        #expect(try await b.settings().entries.isEmpty, "eine Handlung ohne Übernahme-Zeile erzeugt keine Quelle")
        try await b.device.deliver(rows.filter { $0.kind == .adopt })

        let entry = try #require(try await b.settings().entry(a.entryID))
        #expect(entry.name == "Von A")
    }

    // A19: das Scheitern auf einem Gerät berührt das andere nicht
    @Test func aFailedAdoptionOnOneDeviceLeavesTheOtherUntouched() async throws {
        struct Failure: Error {}
        let (a, b) = try pair()
        await b.device.repository.setBeforeRowInsert { throw Failure() }
        await #expect(throws: Failure.self) {
            try await b.adoption.adopt(playlist: b.playlist, action: .rename("Von B"))
        }
        try await a.adoption.adopt(playlist: a.playlist, action: .rename("Von A"))

        try await exchange(a, b)

        #expect(b.device.backend.count == 0, "die gescheiterte Übernahme hat nichts im Schlüsselbund hinterlassen")
        #expect(try await a.settings() == b.settings())
        #expect(try await b.settings().entry(a.entryID)?.name == "Von A")
    }
}
