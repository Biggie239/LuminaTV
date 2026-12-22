import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 4, Plan §5.2: der **Apple-TV-Nachzug** — nur tvOS, nur lokal, nur bei geltender Adresse mit
/// Zähler 0, nur wenn sie lokal fehlt und in der lokalen Altnutzlast steht. Davor `ResetGate` und Besitz,
/// danach Nachprüfung (B13); erst frische Auftragskennung, dann Adresse (R3-3).
@Suite struct EPGLocalCatchUpTests {
    /// Ein iPhone, das übernommen hat, und ein Apple TV, das nur die Zeilen sieht.
    private func phoneAndTV(
        action: EPGAdoptionAction = .rename("Vom iPhone"), tvPayloadAddress: String? = AdoptionFixture.legacyAddress,
        tvIsAppleTV: Bool = true
    ) async throws -> (phone: AdoptionFixture, tv: AdoptionFixture) {
        let id = UUID()
        let phone = try AdoptionFixture(playlistID: id)
        let tv = try AdoptionFixture(playlistID: id, isAppleTV: tvIsAppleTV, address: tvPayloadAddress)
        try await phone.adoption.adopt(playlist: phone.playlist, action: action)
        try await tv.device.receiveRows(from: phone.device)
        return (phone, tv)
    }

    private func localAccounts(_ fx: AdoptionFixture) throws -> [String] {
        try fx.device.backend.accounts().filter { $0.hasPrefix("epg.") }
    }

    @Test func theAppleTVWritesTheLegacyAddressLocallyUnderTheValidVersion() async throws {
        let (phone, tv) = try await phoneAndTV()
        #expect(try await tv.device.repository.address(entryID: tv.entryID) == nil, "Adresse fehlt auf diesem Gerät")
        let version = try #require(try await tv.settings().entry(tv.entryID)?.addressVersionID)

        let written = try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist])

        #expect(written == 1)
        #expect(try await tv.device.repository.address(entryID: tv.entryID) == AdoptionFixture.legacyAddress)
        let account = EPGAddressAccount.version(entryID: tv.entryID, version: version)
        #expect(tv.device.backend.isLocal(account: account) == true, "nur lokal, nie synchronisiert")
        #expect(try await tv.rows().count == phone.rows().count, "der Nachzug schreibt keine Zeile")
        // Ein zweiter Lauf findet nichts mehr zu tun.
        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 0)
    }

    /// Rückweg (Plan §5.2): Bei geschlossenem Freigabeschalter gibt es keinen Nachzug; offen läuft er.
    @Test func noCatchUpWhileTheGateIsClosed() async throws {
        let (_, tv) = try await phoneAndTV()
        tv.cache.setSourcesGateForTesting(false)

        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 0)
        #expect(try localAccounts(tv).isEmpty)

        tv.cache.setSourcesGateForTesting(true)
        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 1)
    }

    @Test func neverOnAPhoneOrPad() async throws {
        let (_, pad) = try await phoneAndTV(tvIsAppleTV: false)

        #expect(try await pad.adoption.catchUpLocalAddresses(playlists: [pad.playlist]) == 0)

        #expect(try localAccounts(pad).isEmpty)
        #expect(try await pad.device.repository.address(entryID: pad.entryID) == nil)
    }

    @Test func aChangedAddressIsNeverReplacedByTheOldPayload() async throws {
        // A25: Nach der Übernahme hat der Nutzer die Adresse geändert (Zähler ≥ 1): Der Nachzug
        // veröffentlicht den alten Wert nicht.
        let (_, tv) = try await phoneAndTV(action: .setAddress("https://neu.example.test/guide.xml"))
        #expect(try await tv.settings().entry(tv.entryID)?.addressIsInitialValue == false)

        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 0)

        #expect(try localAccounts(tv).isEmpty)
    }

    @Test func onlyWhenTheAddressIsMissingLocally() async throws {
        let (_, tv) = try await phoneAndTV()
        let version = try #require(try await tv.settings().entry(tv.entryID)?.addressVersionID)
        try tv.device.store.save(entryID: tv.entryID, address: "https://lokal.example.test/x.xml", version: version)

        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 0)

        #expect(try tv.device.store.load(entryID: tv.entryID, version: version) == "https://lokal.example.test/x.xml")
    }

    @Test(arguments: [nil, "ftp://kein.example.test/x.xml"] as [String?])
    func onlyWhenTheLocalPayloadHoldsAValidAddress(_ payload: String?) async throws {
        let (_, tv) = try await phoneAndTV(tvPayloadAddress: nil)
        if let payload { try tv.overwritePayloadRaw(address: payload) }

        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 0)

        #expect(try localAccounts(tv).isEmpty)
    }

    @Test func aDeletedSourceIsNotCaughtUp() async throws {
        let (_, tv) = try await phoneAndTV(action: .delete)

        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 0)

        #expect(try localAccounts(tv).isEmpty)
    }

    @Test func itInvalidatesTheRunningOrderBeforeWritingTheAddress() async throws {
        // R3-3: Ein laufender Abruf der Quelle scheitert an der frischen Auftragskennung.
        let (_, tv) = try await phoneAndTV()
        let order = try #require(try await tv.cache.beginProgrammeAttempt(
            storeID: tv.entryID, purpose: .import, at: epgT0, orderGuard: tv.cache.orderCheck
        ))
        #expect(try order.isStillValid(in: ModelContext(tv.container)))

        #expect(try await tv.adoption.catchUpLocalAddresses(playlists: [tv.playlist]) == 1)

        #expect(try order.isStillValid(in: ModelContext(tv.container)) == false)
    }

    // MARK: - B13: Reset und Löschung dazwischen

    @Test func aResetBeforeTheWriteWritesNothing() async throws {
        let (_, tv) = try await phoneAndTV()
        let gate = ActivityQuiesce()
        gate.engage()
        let adoption = tv.adoption
        let playlist = tv.playlist

        let written = await ActivityQuiesce.$current.withValue(gate) {
            (try? await adoption.catchUpLocalAddresses(playlists: [playlist])) ?? -1
        }

        #expect(written == 0)
        #expect(try localAccounts(tv).isEmpty)
    }

    @Test func aResetAfterTheWriteRemovesTheVersionAgain() async throws {
        let (_, tv) = try await phoneAndTV()
        let gate = ActivityQuiesce()
        tv.device.backend.setAfterWrite { account in
            if account.hasPrefix("epg.") { gate.engage() }
        }
        let adoption = tv.adoption
        let playlist = tv.playlist

        let written = await ActivityQuiesce.$current.withValue(gate) {
            (try? await adoption.catchUpLocalAddresses(playlists: [playlist])) ?? -1
        }

        #expect(written == 0)
        #expect(try localAccounts(tv).isEmpty, "die eigene Fassung ist wieder weg")
    }

    @Test func aDeletionBetweenTheStepsWritesNothing() async throws {
        let (_, tv) = try await phoneAndTV()
        var change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)
        let entry = tv.entryID
        let device = tv.device
        change.betweenSteps = {
            try? await device.deliver([epgRow(.delete, entry, counter: 1, at: 500)])
        }

        await #expect(throws: EPGSourceError.unknownSource) {
            _ = try await change.catchUpLocalAddress(entryID: entry, address: AdoptionFixture.legacyAddress)
        }

        #expect(try localAccounts(tv).isEmpty)
    }

    @Test func aDeletionAfterTheWriteRemovesTheVersionAgain() async throws {
        let (_, tv) = try await phoneAndTV()
        let container = tv.container
        let entry = tv.entryID
        // Die Löschzeile trifft ein, nachdem die Fassung geschrieben ist und bevor der Nachzug prüft.
        tv.device.backend.setAfterWrite { account in
            guard account.hasPrefix("epg.") else { return }
            let context = ModelContext(container)
            context.insert(epgRow(.delete, entry, counter: 1, at: 500).makeModel())
            try? context.save()
        }
        let change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)

        let wrote = try await change.catchUpLocalAddress(entryID: entry, address: AdoptionFixture.legacyAddress)

        #expect(wrote == false)
        #expect(try localAccounts(tv).isEmpty, "kein Konto einer gelöschten Quelle bleibt")
    }

    /// S-2 / AS-5: Ein Nachzug, der **vor dem Schreiben** nichts zu tun findet, lässt die Kennung eines angemeldeten Abrufs stehen.
    @Test func aCatchUpThatWritesNothingKeepsTheOrder() async throws {
        let (_, tv) = try await phoneAndTV()
        let entry = tv.entryID
        let order = try #require(try await tv.cache.beginProgrammeAttempt(
            storeID: entry, purpose: .import, at: epgT0, orderGuard: tv.cache.orderCheck
        ))
        let device = tv.device
        var change = EPGAddressChange(sources: device.repository, cache: tv.cache)
        // Zwischen Fälligkeitsprüfung und Schreiben steht die Adresse schon lokal da: Der Schreiber findet nichts zu tun.
        change.betweenSteps = { try? await device.repository.saveLocalAddress(entryID: entry, address: "https://anders.example.test/g.xml") }

        let wrote = try await change.catchUpLocalAddress(entryID: entry, address: AdoptionFixture.legacyAddress)

        #expect(wrote == false)
        #expect(try order.isStillValid(in: ModelContext(tv.container)), "die Kennung des Abrufs steht")
    }

    /// S-2, zweiter Ausgang: „Geschrieben, dann Fernlöschung erkannt“ ist nicht „unberührt“ — die Kennung bleibt entwertet.
    @Test func aCatchUpThatWroteAndFoundTheDeletionStaysInvalidated() async throws {
        let (_, tv) = try await phoneAndTV()
        let container = tv.container
        let entry = tv.entryID
        let order = try #require(try await tv.cache.beginProgrammeAttempt(
            storeID: entry, purpose: .import, at: epgT0, orderGuard: tv.cache.orderCheck
        ))
        tv.device.backend.setAfterWrite { account in
            guard account.hasPrefix("epg.") else { return }
            let context = ModelContext(container)
            context.insert(epgRow(.delete, entry, counter: 1, at: 500).makeModel())
            try? context.save()
        }
        let change = EPGAddressChange(sources: tv.device.repository, cache: tv.cache)

        let wrote = try await change.catchUpLocalAddress(entryID: entry, address: AdoptionFixture.legacyAddress)

        #expect(wrote == false)
        // Die gelöschte Quelle macht `isStillValid` ohnehin falsch; maßgeblich ist die gespeicherte Kennung selbst.
        #expect(try await tv.cache.programmeAttemptStatus(sourceID: entry).attemptID != order.attemptID, "geschrieben und wieder entfernt: entwertet")
    }
}

extension AdoptionFixture {
    /// Legt eine Nutzlast mit einer **rohen** (auch ungültigen) Altadresse ab — so, wie sie ein älterer
    /// Stand oder eine fremde App schreiben könnte.
    func overwritePayloadRaw(address: String) throws {
        guard let reference = playlist.credentialRef else { throw AdoptionFixtureError() }
        let payload = M3UCredentialPayload(version: 2, playlistURL: playlistURLText, epgOverrideURL: address)
        try credentials.save(credentialRef: reference, secret: try payload.encoded())
    }
}
