import Foundation
import Security
import Testing
import IPTVModels
import IPTVPresence
import IPTVSync
@testable import IPTVPresenceCloud

/// Der Reset-Schritt `.deletePresenceZone` auf Seiten des Ports (B-860): `zoneNotFound` ist Erfolg,
/// jeder andere Fehler bleibt ein Schrittfehler, und die Reset-Sperre blockiert den Schritt nicht.
@Suite(.serialized) struct PresenceZoneCleanerTests {
    @Test func deletingTheZoneCallsTheClientOnce() async throws {
        let client = FakePresenceClient()
        try await PresenceZoneCleaner(client: client).deletePresenceZone()
        #expect(await client.deleteZoneCalls == 1)
        #expect(await client.zoneExists == false)
    }

    @Test func aMissingZoneCountsAsSuccess() async throws {
        let client = FakePresenceClient()
        await client.setZoneExists(false)
        // Der Fake wirft für eine fehlende Zone `zoneNotFound` — wie CloudKit.
        try await PresenceZoneCleaner(client: client).deletePresenceZone()
        #expect(await client.deleteZoneCalls == 1)
    }

    @Test func everyOtherErrorFailsTheStep() async {
        for error in [
            PresenceCloudError.notAuthenticated, .transient(retryAfter: 3), .permanent(code: 9), .changeTokenExpired
        ] {
            let client = FakePresenceClient()
            await client.setDeleteZoneError(error)
            await #expect(throws: PresenceCloudError.self) {
                try await PresenceZoneCleaner(client: client).deletePresenceZone()
            }
        }
    }

    /// Der Schritt läuft unter gehaltener Sperre — sie gilt den Schreibern der App, nicht dem Reset.
    @Test func theStepRunsUnderAnEngagedResetGate() async throws {
        let gate = ActivityQuiesce()
        gate.engage(.resetInProgress)
        let client = FakePresenceClient()
        try await ActivityQuiesce.$current.withValue(gate) {
            try await PresenceZoneCleaner(client: client).deletePresenceZone()
        }
        #expect(await client.deleteZoneCalls == 1)
    }
}

/// Die Schlüsselbund-Ablage der Präsenz: Konten, Abfrageform und Sperre. Das echte Schlüsselbund wird
/// bewusst nicht berührt (Paket-Tests laufen ohne Host-App) — geprüft wird, dass die Items genau so
/// beschaffen sind, dass die drei Löschwege des Resets sie treffen.
@Suite struct KeychainPresenceIdentityStoreTests {
    @Test func theAccountNamesAreAStableContract() {
        #expect(PresenceIdentityAccount.deviceID == "presence.deviceID")
        #expect(PresenceIdentityAccount.key == "presence.key")
        #expect(PresenceIdentityAccount.revision == "presence.revision")
        #expect(PresenceIdentityAccount.all.count == 3)
    }

    @Test func theItemsLiveInTheCredentialsServiceAndAreNeverSynchronizable() {
        let store = KeychainPresenceIdentityStore()
        for account in PresenceIdentityAccount.all {
            let query = store.baseQuery(account: account)
            #expect(query[kSecAttrService as String] as? String == KeychainServiceWideDeletion.productionService)
            #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
            #expect(query[kSecAttrAccount as String] as? String == account)
            #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        }
    }

    /// B-950: Die Kennung darf nicht über ein verschlüsseltes Backup auf ein anderes Gerät wandern.
    @Test func theItemsAreBoundToThisDevice() {
        #expect(KeychainPresenceIdentityStore.accessibility
            == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
    }

    @Test func everyWriteRefusesWhileAResetIsRunningWithoutTouchingTheKeychain() {
        let gate = ActivityQuiesce()
        gate.engage()
        let store = KeychainPresenceIdentityStore(service: "de.lokalwerk.iptv.tests.\(UUID().uuidString)")
        ActivityQuiesce.$current.withValue(gate) {
            #expect(throws: ActivityQuiesced.self) { try store.saveDeviceID(PresenceDeviceID()) }
            #expect(throws: ActivityQuiesced.self) { try store.saveKey(Data(repeating: 1, count: 32)) }
            #expect(throws: ActivityQuiesced.self) { try store.saveRevision(7) }
        }
    }
}
