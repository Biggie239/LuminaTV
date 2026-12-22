import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 1: Das Repository fügt nur Zeilen ein (A3, A4, A13 bis A16, A25, A31) und liest alles
/// (R3-1).
@Suite struct EPGSourceRepositoryTests {
    private let address = "http://user:pass@example.test/xmltv.xml?token=geheim"

    /// Führt eine Handlung aus und belegt: Jede vorher vorhandene Zeile ist danach bytegleich da.
    private func appendOnly(_ device: EPGDevice, _ action: () async throws -> Void) async throws {
        let before = try await device.allRows()
        try await action()
        let after = try await device.allRows()
        let afterByID = Dictionary(uniqueKeysWithValues: after.map { ($0.changeID, $0) })
        for row in before { #expect(afterByID[row.changeID] == row) }
        #expect(after.count >= before.count)
    }

    @Test func everyRepositoryActionOnlyAppendsRows() async throws {
        let device = try EPGDevice()
        let playlist = UUID()
        try device.addPlaylist(playlist)
        var first = UUID(), second = UUID()
        try await appendOnly(device) { first = try await device.repository.create(name: "Eins", address: address) }
        try await appendOnly(device) { second = try await device.repository.create(name: nil, address: address) }
        try await appendOnly(device) { try await device.repository.rename(entryID: first, name: "Neu") }
        try await appendOnly(device) { try await device.repository.setEnabled(entryID: first, enabled: false) }
        try await appendOnly(device) { try await device.repository.setEnabled(entryID: first, enabled: true) }
        try await appendOnly(device) { try await device.repository.setInterval(entryID: first, hours: 12) }
        try await appendOnly(device) { try await device.repository.reorder(entryIDs: [second, first]) }
        try await appendOnly(device) { try await device.repository.setAddress(entryID: first, address: address + "2") }
        try await appendOnly(device) { try await device.repository.setProviderEnabled(playlist: playlist, enabled: false) }
        try await appendOnly(device) { try await device.repository.setProviderInterval(playlist: playlist, hours: 6) }
        try await appendOnly(device) { try await device.repository.delete(entryID: second) }
        let state = try await device.repository.settings()
        #expect(state.entry(first)?.name == "Neu")
        #expect(state.entry(first)?.intervalHours == 12)
        #expect(state.entry(second)?.isDeleted == true)
        #expect(state.providerEnabledByPlaylist[playlist] == false)
        #expect(state.providerIntervalByPlaylist[playlist] == 6)
    }

    @Test func defaultNameIsNeverDerivedFromTheHost() async throws {
        let device = try EPGDevice()
        let id = try await device.repository.create(name: "  ", address: "https://geheim.example/x.xml")
        let name = try await device.repository.settings().entry(id)?.name
        #expect(name == "Eigene Quelle 1")
    }

    @Test func createAndEnableAreBlockedAtFiveEffectiveSources() async throws {
        let device = try EPGDevice()
        var ids: [UUID] = []
        for _ in 0..<5 { ids.append(try await device.repository.create(name: nil, address: address)) }
        await #expect(throws: EPGSourceError.limitReached) {
            try await device.repository.create(name: nil, address: address)
        }
        try await device.repository.setEnabled(entryID: ids[0], enabled: false)
        let sixth = try await device.repository.create(name: nil, address: address)
        await #expect(throws: EPGSourceError.limitReached) {
            try await device.repository.setEnabled(entryID: ids[0], enabled: true)
        }
        // Löschen ist erlaubt und gibt den Platz frei.
        try await device.repository.delete(entryID: sixth)
        try await device.repository.setEnabled(entryID: ids[0], enabled: true)
    }

    @Test func overflowNeverSwitchesAnythingOffAutomatically() async throws {
        // A16: sechs Quellen aus zwei Mengen; Anzeige ja, automatisches Abschalten nein.
        let device = try EPGDevice()
        let ids = (0..<6).map { _ in UUID() }
        let rows = ids.enumerated().map { epgRow(.create, $1, at: Double($0), name: "S\($0)", flag: true, index: $0) }
        try await device.deliver(Array(rows[0..<3]))
        try await device.deliver(Array(rows[3...]))
        let before = try await device.allRows().count
        let state = try await device.repository.settings()
        #expect(state.effectiveEntries.count == 5)
        #expect(state.entry(ids[5])?.isEnabled == true && state.entry(ids[5])?.isEffective == false)
        #expect(try await device.allRows().count == before)
    }

    @Test func invalidInputIsRejectedWithoutWriting() async throws {
        let device = try EPGDevice()
        await #expect(throws: EPGSourceError.invalidAddress) {
            try await device.repository.create(name: "x", address: "ftp://example.test/x")
        }
        let id = try await device.repository.create(name: "x", address: address)
        await #expect(throws: EPGSourceError.invalidInterval) {
            try await device.repository.setInterval(entryID: id, hours: 7)
        }
        await #expect(throws: EPGSourceError.invalidName) { try await device.repository.rename(entryID: id, name: " ") }
        await #expect(throws: EPGSourceError.unknownSource) {
            try await device.repository.rename(entryID: UUID(), name: "y")
        }
        try await device.repository.delete(entryID: id)
        await #expect(throws: EPGSourceError.unknownSource) { try await device.repository.setEnabled(entryID: id, enabled: false) }
    }

    @Test func providerActionsRequireAnExistingPlaylist() async throws {
        let device = try EPGDevice()
        do {
            try await device.repository.setProviderEnabled(playlist: UUID(), enabled: false)
            Issue.record("Eine unbekannte Playlist muss abgelehnt werden.")
        } catch let error as ImportError {
            #expect(String(describing: error) == String(describing: ImportError.sourceRemoved))
        }
        #expect(try await device.allRows().isEmpty)
    }

    @Test func adoptionTouchesNoFieldOfTheSource() async throws {
        // A13: Die Übernahme nutzt dieselbe Mechanik wie `create` und schreibt nie an `Source`.
        let device = try EPGDevice()
        let playlist = UUID()
        try device.addPlaylist(playlist)
        let before = try ModelContext(device.container).fetch(FetchDescriptor<Source>()).map(SourceSnapshot.init(copying:))
        let entry = UUID()
        try await device.repository.insertWithNewAddressVersion(entryID: entry, address: address) { version in
            [epgRow(.adopt, entry, name: "XMLTV-Adresse", version: version, flag: true, index: 0, playlist: playlist)]
        }
        try await device.repository.create(name: nil, address: address)
        try await device.repository.setProviderEnabled(playlist: playlist, enabled: false)
        let after = try ModelContext(device.container).fetch(FetchDescriptor<Source>()).map(SourceSnapshot.init(copying:))
        #expect(before == after)
        #expect(try await device.repository.settings().adoptedPlaylistIDs == [playlist])
    }

    @Test func readsAndStartNeverWriteAnything() async throws {
        // A14, A15, A25, A31: Kein Schreiber ohne Nutzerhandlung — Start, Neustart, Lesen, Räumen.
        let device = try EPGDevice()
        let id = try await device.repository.create(name: "A", address: address)
        let rows = try await device.allRows()
        let accounts = device.backend.snapshot()
        let restarted = try device.restarted()
        _ = try await restarted.repository.settings()
        _ = try await restarted.repository.address(entryID: id)
        #expect(try await restarted.repository.recoverPendingWrites() == 0)
        _ = try restarted.store.purgeVersions(ofEntries: [])
        #expect(try await restarted.allRows() == rows)
        #expect(restarted.backend.snapshot() == accounts)
        #expect(EPGSourcesReleaseGate.isOfferedInThisBuild)
    }

    @Test func aFreshInstallWritesNothingOnStart() async throws {
        let device = try EPGDevice()
        _ = try await device.repository.settings()
        #expect(try await device.repository.recoverPendingWrites() == 0)
        #expect(try await device.allRows().isEmpty)
        #expect(device.backend.count == 0)
    }

    // MARK: - R3-1: kein Lesedeckel

    @Test func theDeleteRowOnTheLastPageStillDeletesTheSource() async throws {
        let device = try EPGDevice()
        let filler = UUID(), gone = UUID(), other = UUID()
        let context = ModelContext(device.container)
        var inserted = 0
        func put(_ row: EPGChangeRow) {
            context.insert(row.makeModel())
            inserted += 1
        }
        put(epgRow(.create, filler, at: 0, name: "Filler", flag: true, index: 0))
        put(epgRow(.create, gone, at: 1, name: "Weg", flag: true, index: 1))
        put(epgRow(.create, other, at: 2, name: "Andere", flag: true, index: 2))
        for number in 0..<11_995 {
            put(epgRow(.name, filler, counter: 1 + number % 3, at: Double(10 + number), name: "F\(number)"))
        }
        // Die Löschzeile ist die zuletzt angelegte Zeile; gelesen wird alles in einem Abruf.
        put(epgRow(.name, other, counter: 7, at: 20_000, name: "Höchster Zähler"))
        put(epgRow(.delete, gone, counter: 1, at: 20_001))
        try context.save()
        #expect(inserted == 12_000)

        let state = try await device.repository.settings()
        #expect(state.rowCount == 12_000)
        #expect(try await device.repository.readAllRows().count == 12_000)
        #expect(state.entry(gone)?.isDeleted == true)
        #expect(state.liveEntries.map(\.entryID).contains(gone) == false)
        #expect(state.deletedEntryIDs == [gone])
        // Die Zählervergabe sieht den Höchstwert aus der zuletzt angelegten Zeile.
        #expect(state.nextCounter(entryID: other, attribute: .name) == 8)
        try await device.repository.rename(entryID: other, name: "Neu")
        let renamed = try await device.allRows().filter { $0.entryID == other && $0.kindRaw == "name" }.map(\.counter).max()
        #expect(renamed == 8)
    }
}
