import Foundation
import IPTVMetadata
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Schalter, der sich mitten in einem Netzschritt umlegen lässt.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isOn: Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

/// Transport, dessen Challenge den Schalter umlegt, bevor sie antwortet — „Freigabe entzogen während des
/// ersten Netzschritts".
private actor SwitchingTransport: KeyVendorTransporting {
    private(set) var challengeCalls = 0
    private(set) var attestCalls = 0
    private(set) var keyCalls = 0
    private let flagToSwitchOff: Flag?

    init(switchingOff flag: Flag?) { flagToSwitchOff = flag }

    func challenge() async throws -> String {
        challengeCalls += 1
        flagToSwitchOff?.set(false)
        return "challenge"
    }

    func attest(keyID: String, challenge: String, attestation: Data) async throws -> VendedKey {
        attestCalls += 1
        return VendedKey(apiKey: "neuer-schluessel", expiresIn: 1_209_600)
    }

    func requestKey(keyID: String, challenge: String, assertion: Data) async throws -> VendedKey {
        keyCalls += 1
        return VendedKey(apiKey: "neuer-schluessel", expiresIn: 1_209_600)
    }
}

/// Die interne Freigabe des Vendors (B-824; seit B-902 ohne öffentliche Quelle — der Vendor-Init für TMDB
/// kennt sie nicht, die Vorgabe ist „immer frei"): Ein Abruf, der bei AN begonnen hat, macht nach dem
/// Entziehen keinen weiteren Netzschritt. Die Tests bauen den Vendor deshalb über den internen Init.
@Suite("MetadataKeyVendor · Freigabe zwischen den Schritten")
struct MetadataKeyVendorAllowanceTests {
    private func makeVendor(
        transport: SwitchingTransport, store: KeyVendorFixtures.Spy, defaults: UserDefaults, isAllowed: @escaping @Sendable () -> Bool
    ) -> MetadataKeyVendor {
        MetadataKeyVendor(
            kind: .tmdb(transport: transport, store: store),
            attestation: KeyVendorFixtures.Attest(),
            defaults: DefaultsBox(defaults),
            isAllowed: isAllowed
        )
    }

    @Test func switchingOffDuringTheChallengeStopsBeforeAttestation() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorAllowanceTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let flag = Flag(true)
        let store = KeyVendorFixtures.Spy()
        let transport = SwitchingTransport(switchingOff: flag)
        let vendor = makeVendor(transport: transport, store: store, defaults: isolated.defaults) { flag.isOn }

        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 1)
        #expect(await transport.attestCalls == 0, "kein Attest-/Key-Abruf nach dem Entziehen")
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil)
    }

    @Test func aStartWhileOffMakesNoRequestAtAll() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorAllowanceTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = SwitchingTransport(switchingOff: nil)
        let vendor = makeVendor(
            transport: transport, store: KeyVendorFixtures.Spy(), defaults: isolated.defaults
        ) { false }

        await vendor.refreshIfNeeded()

        #expect(await transport.challengeCalls == 0)
    }

    /// Ohne Angabe ist der Vendor immer frei — der öffentliche TMDB-Init hat keine Freigabe mehr.
    @Test func thePublicInitIsAlwaysAllowed() async throws {
        let isolated = try KeyVendorFixtures.isolatedDefaults("MetadataKeyVendorAllowanceTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let store = KeyVendorFixtures.Spy()
        let transport = SwitchingTransport(switchingOff: nil)
        let vendor = MetadataKeyVendor(
            keyTransport: transport, attestation: KeyVendorFixtures.Attest(), store: store,
            defaults: DefaultsBox(isolated.defaults)
        )

        await vendor.refreshIfNeeded()

        #expect(await transport.attestCalls == 1)
        #expect(TMDBKeyConfiguration.vendedKey(store: store) == "neuer-schluessel")
    }
}
