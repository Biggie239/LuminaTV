import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 1: Zwei-Geräte-Simulation (Plan §9.1). Zwei Container, zwei Schlüsselbund-Attrappen; Zeilen
/// und Fassungen reisen getrennt, verzögert, in umgekehrter Folge und unvollständig.
private struct SharedSource {
    let a: EPGDevice
    let b: EPGDevice
    let entry: UUID
}

@Suite struct EPGTwoDeviceTests {
    private let address = "https://example.test/guide.xml?key=geheim"
    private let day: TimeInterval = 86_400

    /// Beide Geräte kennen dieselbe Quelle (angelegt auf A, Zeilen und Fassung zu B übertragen).
    private func sharedSource() async throws -> SharedSource {
        let a = try EPGDevice(), b = try EPGDevice()
        let entry = try await a.repository.create(name: "Gemeinsam", address: address)
        try await b.receiveRows(from: a)
        b.receiveVersions(from: a)
        return SharedSource(a: a, b: b, entry: entry)
    }

    private func exchange(_ a: EPGDevice, _ b: EPGDevice, reversed: Bool = false) async throws {
        if reversed {
            try await a.receiveRows(from: b)
            try await b.receiveRows(from: a)
        } else {
            try await b.receiveRows(from: a)
            try await a.receiveRows(from: b)
        }
    }

    // A1, A13: zwei Geräte übernehmen dasselbe Altfeld
    @Test func twoDevicesAdoptingTheSameLegacyFieldYieldOneSource() async throws {
        let a = try EPGDevice(), b = try EPGDevice()
        let playlist = UUID(), entry = UUID()
        for (device, offset) in [(a, 0.0), (b, 5.0)] {
            device.clock.set(epgT0.addingTimeInterval(offset))
            let when = device.clock.now
            try await device.repository.insertWithNewAddressVersion(entryID: entry, address: address) { version in
                [EPGChangeRow(kind: .adopt, entryID: entry, counter: 0, createdAt: when, displayName: "Von Playlist",
                              addressVersionID: version, flag: true, sortIndex: 0, legacyPlaylistSourceID: playlist)]
            }
        }
        try await exchange(a, b)
        let left = try await a.repository.settings(), right = try await b.repository.settings()
        #expect(left == right)
        #expect(left.entries.count == 1)
        #expect(left.adoptedPlaylistIDs == [playlist])
        // A21 (Übernahme): Ohne Fassungsabgleich arbeiten beide Geräte mit ihrer eigenen Fassung.
        #expect(try await a.repository.address(entryID: entry) == address)
        #expect(try await b.repository.address(entryID: entry) == address)
    }

    // A2: Löschung gewinnt, in beiden Ankunftsfolgen
    @Test func deleteWinsInBothArrivalOrders() async throws {
        for reversed in [false, true] {
            let shared = try await sharedSource()
        let a = shared.a, b = shared.b, entry = shared.entry
            try await a.repository.delete(entryID: entry)
            try await b.repository.rename(entryID: entry, name: "Neuer Name")
            try await b.repository.setAddress(entryID: entry, address: address + "&b")
            try await exchange(a, b, reversed: reversed)
            #expect(try await a.repository.settings().entry(entry)?.isDeleted == true)
            #expect(try await b.repository.settings().entry(entry)?.isDeleted == true)
            // Eine spätere Übernahme-Zeile derselben Kennung belebt sie nicht.
            try await a.deliver([epgRow(.adopt, entry, at: 9_999, name: "Wieder", flag: true, index: 0, playlist: UUID())])
            #expect(try await a.repository.settings().entry(entry)?.isDeleted == true)
        }
    }

    // A5: Uhr eines Geräts geht einen Tag vor, das andere ändert später
    @Test func aClockAheadDoesNotBeatALaterExplicitChange() async throws {
        for reversed in [false, true] {
            let a = try EPGDevice(), b = try EPGDevice()
            let playlist = UUID(), entry = UUID()
            for (device, offset) in [(a, day), (b, 0)] {
                device.clock.set(epgT0.addingTimeInterval(offset))
                let when = device.clock.now
                try await device.repository.insertWithNewAddressVersion(entryID: entry, address: address) { version in
                    [EPGChangeRow(kind: .adopt, entryID: entry, counter: 0, createdAt: when,
                                  displayName: "Start \(offset)", addressVersionID: version, flag: true,
                                  sortIndex: 0, legacyPlaylistSourceID: playlist)]
                }
            }
            b.clock.set(epgT0.addingTimeInterval(60))
            try await b.repository.rename(entryID: entry, name: "Meine Wahl")
            try await exchange(a, b, reversed: reversed)
            #expect(try await a.repository.settings().entry(entry)?.name == "Meine Wahl")
            #expect(try await b.repository.settings().entry(entry)?.name == "Meine Wahl")
        }
    }

    // A6: Uhr wird zurückgestellt
    @Test func aClockSetBackDoesNotLoseTheNewerChange() async throws {
        let device = try EPGDevice()
        let entry = try await device.repository.create(name: "Start", address: address)
        device.clock.set(epgT0.addingTimeInterval(day))
        try await device.repository.rename(entryID: entry, name: "Erste")
        device.clock.set(epgT0.addingTimeInterval(-day))
        try await device.repository.rename(entryID: entry, name: "Zweite")
        #expect(try await device.repository.settings().entry(entry)?.name == "Zweite")
    }

    // A7: zwei gleichzeitige Änderungen desselben Merkmals mit gleichem Zähler
    @Test func concurrentChangesOfTheSameAttributeResolveIdenticallyEverywhere() async throws {
        var outcomes = Set<String>()
        for reversed in [false, true] {
            let shared = try await sharedSource()
        let a = shared.a, b = shared.b, entry = shared.entry
            a.clock.set(epgT0.addingTimeInterval(100)); b.clock.set(epgT0.addingTimeInterval(200))
            try await a.repository.rename(entryID: entry, name: "Von A")
            try await b.repository.rename(entryID: entry, name: "Von B")
            try await exchange(a, b, reversed: reversed)
            let left = try await a.repository.settings().entry(entry)?.name
            let right = try await b.repository.settings().entry(entry)?.name
            #expect(left == right)
            outcomes.insert(left ?? "")
        }
        #expect(outcomes == ["Von B"])
        // Gleiche Uhr: entscheidet die Kennung, trotzdem überall dieselbe.
        let shared = try await sharedSource()
        let a = shared.a, b = shared.b, entry = shared.entry
        a.clock.set(epgT0.addingTimeInterval(300)); b.clock.set(epgT0.addingTimeInterval(300))
        try await a.repository.rename(entryID: entry, name: "Von A")
        try await b.repository.rename(entryID: entry, name: "Von B")
        try await exchange(a, b)
        #expect(try await a.repository.settings() == b.repository.settings())
    }

    // A8: verschiedene Merkmale stören sich nicht
    @Test func changesOfDifferentAttributesBothSurvive() async throws {
        let shared = try await sharedSource()
        let a = shared.a, b = shared.b, entry = shared.entry
        try await a.repository.setEnabled(entryID: entry, enabled: false)
        try await b.repository.setAddress(entryID: entry, address: address + "&neu")
        try await exchange(a, b)
        for device in [a, b] {
            let state = try await device.repository.settings().entry(entry)
            #expect(state?.isEnabled == false)
        }
        #expect(try await b.repository.address(entryID: entry) == address + "&neu")
        // A hat die neue Fassung noch nicht: „Adresse fehlt“, kein Schreibvorgang, Schalter wirkt trotzdem.
        let before = a.backend.snapshot()
        #expect(try await a.repository.address(entryID: entry) == nil)
        #expect(a.backend.snapshot() == before)
        a.receiveVersions(from: b)
        #expect(try await a.repository.address(entryID: entry) == address + "&neu")
    }

    // A9: gleichzeitig umsortieren
    @Test func concurrentReorderingIsDeterministic() async throws {
        let a = try EPGDevice(), b = try EPGDevice()
        var ids: [UUID] = []
        for number in 0..<3 { ids.append(try await a.repository.create(name: "S\(number)", address: address)) }
        try await b.receiveRows(from: a)
        try await a.repository.reorder(entryIDs: [ids[2], ids[0], ids[1]])
        try await b.repository.reorder(entryIDs: [ids[1], ids[2], ids[0]])
        try await exchange(a, b)
        let left = try await a.repository.settings().entries.map(\.entryID)
        let right = try await b.repository.settings().entries.map(\.entryID)
        #expect(left == right)
        #expect(Set(left) == Set(ids))
    }

    // A10, A11, A12: falsche Reihenfolge, doppelt, unbekannte Art
    @Test func rowsArrivingInTheWrongOrderTwiceOrFromTheFutureAreHarmless() async throws {
        let shared = try await sharedSource()
        let a = shared.a, entry = shared.entry
        try await a.repository.rename(entryID: entry, name: "Zwei")
        let rows = try await a.allRows()
        let full = EPGSettings.fold(rows)
        let late = try EPGDevice()
        // Änderungen vor `create`, dann `create`, dann alles nochmal, dazu eine Zeile unbekannter Art.
        let creates = rows.filter { $0.kindRaw == "create" }
        try await late.deliver(rows.filter { $0.kindRaw != "create" })
        #expect(try await late.repository.settings().entries.isEmpty)
        try await late.deliver(creates + rows + [epgRow(.name, entry, counter: 50).withKind("zukunft")])
        let state = try await late.repository.settings()
        #expect(state.entries == full.entries)
    }

    // A17: Anbieter-Schalter auf zwei Geräten
    @Test func providerSwitchBehavesLikeAnyOtherAttribute() async throws {
        let a = try EPGDevice(), b = try EPGDevice()
        let playlist = UUID()
        try a.addPlaylist(playlist); try b.addPlaylist(playlist)
        a.clock.set(epgT0.addingTimeInterval(10)); b.clock.set(epgT0.addingTimeInterval(20))
        try await a.repository.setProviderEnabled(playlist: playlist, enabled: false)
        try await b.repository.setProviderEnabled(playlist: playlist, enabled: true)
        try await exchange(a, b)
        let left = try await a.repository.settings(), right = try await b.repository.settings()
        #expect(left == right)
        #expect(left.providerIsEnabled(playlist: playlist))
    }

    // A18: Playlist gelöscht, spätere Anbieter-Zeile trifft ein
    @Test func providerRowsGoWithThePlaylistAndLateOnesHaveNoEffect() async throws {
        let device = try EPGDevice()
        let playlist = UUID()
        try device.addPlaylist(playlist)
        let own = try await device.repository.create(name: "Eigene", address: address)
        try await device.repository.setProviderEnabled(playlist: playlist, enabled: false)
        try await device.repository.setProviderInterval(playlist: playlist, hours: 6)

        let context = ModelContext(device.container)
        let source = try #require(try context.fetch(FetchDescriptor<Source>()).first)
        try SyncedSourceDeletion.delete(source, in: context, pageSize: 50, save: { try context.save() })
        let rows = try await device.allRows()
        #expect(rows.allSatisfy { $0.kindRaw != "providerEnabled" && $0.kindRaw != "providerInterval" })
        #expect(rows.contains { $0.entryID == own && $0.kindRaw == "create" })

        try await device.deliver([epgRow(.providerEnabled, playlist, counter: 9, at: 5_000, flag: false)])
        let state = try await device.repository.settings()
        #expect(state.providerEnabledByPlaylist[playlist] == nil)
        #expect(state.providerIsEnabled(playlist: playlist))
    }

    // A21: Adresszeile vor ihrer Fassung
    @Test func anAddressRowBeforeItsVersionMeansAddressMissingAndWritesNothing() async throws {
        let a = try EPGDevice(), b = try EPGDevice()
        let entry = try await a.repository.create(name: "A", address: address)
        try await b.receiveRows(from: a)
        let before = b.backend.snapshot()
        #expect(try await b.repository.address(entryID: entry) == nil)
        try await b.repository.setEnabled(entryID: entry, enabled: false)
        #expect(b.backend.snapshot() == before)
        b.receiveVersions(from: a)
        #expect(try await b.repository.address(entryID: entry) == address)
    }

    // A22: Fassung vor ihrer Zeile
    @Test func aVersionOfAnUnknownSourceIsNeverDeleted() async throws {
        let a = try EPGDevice(), b = try EPGDevice()
        let entry = try await a.repository.create(name: "A", address: address)
        b.receiveVersions(from: a)
        let deleted = try await b.repository.settings().deletedEntryIDs
        #expect(try b.store.purgeVersions(ofEntries: deleted) == 0)
        #expect(try b.versions(of: entry).count == 1)
    }

    // A23: A löscht, Bs neue Fassung trifft später ein
    @Test func aLateVersionOfADeletedSourceFallsAtTheNextPass() async throws {
        let shared = try await sharedSource()
        let a = shared.a, b = shared.b, entry = shared.entry
        try await a.repository.delete(entryID: entry)
        try await b.repository.setAddress(entryID: entry, address: address + "&spaet")
        try await a.receiveRows(from: b)
        a.receiveVersions(from: b)
        // B's Schlüsselbund trägt die ursprüngliche und die neue Fassung; beide reisen zu A.
        #expect(try a.versions(of: entry).count == 2)
        let deleted = try await a.repository.settings().deletedEntryIDs
        #expect(try a.store.purgeVersions(ofEntries: deleted) == 2)
        #expect(try a.versions(of: entry).isEmpty)
    }

    // A24: Präfix-Löschung trifft keine lebende Quelle
    @Test func purgeNeverTouchesALivingSource() async throws {
        let device = try EPGDevice()
        let living = try await device.repository.create(name: "Lebt", address: address)
        let dying = try await device.repository.create(name: "Stirbt", address: address)
        try await device.repository.delete(entryID: dying)
        let deleted = try await device.repository.settings().deletedEntryIDs
        #expect(deleted == [dying])
        _ = try device.store.purgeVersions(ofEntries: deleted)
        #expect(try device.versions(of: living).count == 1)
        #expect(try await device.repository.address(entryID: living) == address)
    }

    // A26: Apple TV überschreibt lokal dieselbe Fassung
    @Test func appleTVOverwritesOnlyItsOwnDevice() async throws {
        let phone = try EPGDevice(), tv = try EPGDevice(isAppleTV: true)
        let entry = try await phone.repository.create(name: "A", address: address)
        try await tv.receiveRows(from: phone)
        tv.receiveVersions(from: phone)
        let version = try #require(tv.versions(of: entry).first)
        let phoneBefore = phone.backend.snapshot()
        try tv.store.saveLocal(entryID: entry, version: version, address: address + "&tv")
        #expect(phone.backend.snapshot() == phoneBefore)
        #expect(try await tv.repository.address(entryID: entry) == address + "&tv")
        #expect(try await phone.repository.address(entryID: entry) == address)
        // Lokal überschrieben: Diese Fassung verlässt den Schlüsselbund dieses Apple TV nie.
        #expect(tv.backend.syncableAccounts().isEmpty)
    }
}
