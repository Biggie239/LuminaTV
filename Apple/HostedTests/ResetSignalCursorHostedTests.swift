import Foundation
import Security
import Testing
import IPTVModels
import IPTVMetadata
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-743: Was nur am echten Schlüsselbund prüfbar ist.
///
/// Das Paket greift nicht auf den Schlüsselbund zu (B-705) — die Semantik des Cursor-Speichers
/// gegen Datei und Speicher steht deshalb in `ResetSignalCursorStoreTests`. Hier liegt der Rest:
/// der Schlüsselbund-Speicher selbst, die gescopte Löschung mit Ausnahme und der Marker mit
/// seinem neuen Scope-Feld.
@Suite(.serialized) struct ResetSignalCursorHostedTests {
    private let basis = Date(timeIntervalSince1970: 400_000)

    /// Eigener Service je Lauf — nie der Produktions-Service. Ein Test, der den echten
    /// Credentials-Service leert, löschte die Zugänge auf dem Gerät, auf dem er läuft.
    private func testService(_ name: String) -> String {
        "de.lokalwerk.iptv.tests.b743.\(name).\(UUID().uuidString)"
    }

    private func aufraeumen(service: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
        ] as CFDictionary)
    }

    private func anlegen(service: String, account: String) {
        SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data("x".utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ] as CFDictionary, nil)
    }

    // --- Cursor im Schlüsselbund: dieselbe Semantik wie Datei und Speicher ---

    @Test func missingCursorLoadsAsNil() throws {
        let service = testService("cursor-leer")
        defer { aufraeumen(service: service) }

        let store = KeychainResetSignalCursorStore(
            installID: "A", service: service, account: "sync-cursor"
        )
        #expect(try store.load() == nil)
    }

    @Test func cursorRoundTripsThroughASecondInstance() throws {
        let service = testService("cursor-roundtrip")
        defer { aufraeumen(service: service) }

        try KeychainResetSignalCursorStore(installID: "A", service: service, account: "sync-cursor")
            .save(ResetSignalCursor(executedNumber: 6, baselineDate: basis))

        let zweite = KeychainResetSignalCursorStore(
            installID: "A", service: service, account: "sync-cursor"
        )
        #expect(try zweite.load()?.executedNumber == 6)
        #expect(try zweite.load()?.baselineDate == basis)
    }

    /// Fremde Installation gilt als frisch — und frisch heißt: führt nichts aus.
    @Test func foreignInstallIdentityLooksFresh() throws {
        let service = testService("cursor-fremd")
        defer { aufraeumen(service: service) }

        try KeychainResetSignalCursorStore(installID: "A", service: service, account: "sync-cursor")
            .save(ResetSignalCursor(executedNumber: 6, baselineDate: basis))

        let fremd = KeychainResetSignalCursorStore(
            installID: "B", service: service, account: "sync-cursor"
        )
        #expect(try fremd.load() == nil)
    }

    /// **Marker und Cursor teilen den Service, aber nicht das Item.** Wären es dieselben,
    /// überschriebe eines das andere — und der Cursor überlebte den Reset nicht mehr.
    @Test func markerAndCursorDoNotOverwriteEachOther() throws {
        let service = testService("cursor-marker")
        defer { aufraeumen(service: service) }

        let marker = KeychainAppResetStateStore(
            installID: "A", service: service, account: KeychainAppResetStateStore.productionAccount
        )
        let cursor = KeychainResetSignalCursorStore(
            installID: "A", service: service,
            account: KeychainResetSignalCursorStore.productionAccount
        )

        try marker.save(AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteLocal))
        try cursor.save(ResetSignalCursor(executedNumber: 3, baselineDate: basis))

        #expect(try marker.load().lastCompletedStep == .deleteLocal)
        #expect(try cursor.load()?.executedNumber == 3)
    }

    // --- Gescopte Löschung ---

    /// Der Kern von Entscheid 4 am echten Schlüsselbund: Alles fällt **außer** dem
    /// ausgenommenen Account.
    @Test func scopedDeletionKeepsExactlyTheExemptedAccount() throws {
        let service = testService("scoped")
        defer { aufraeumen(service: service) }

        let bewahrt = LegacyTMDBKeychain.credentialRef.uuidString
        anlegen(service: service, account: bewahrt)
        anlegen(service: service, account: UUID().uuidString)
        anlegen(service: service, account: UUID().uuidString)
        #expect(try KeychainScopedDeletion.accounts(service: service).count == 3)

        try KeychainScopedDeletion.deleteAll(service: service, keepingAccounts: [bewahrt])

        #expect(try KeychainScopedDeletion.accounts(service: service) == [bewahrt])
        #expect(
            try KeychainScopedDeletion.remainingCount(
                service: service, keepingAccounts: [bewahrt]
            ) == 0
        )
    }

    /// Ohne Ausnahmen ist die gescopte Löschung die service-weite — das ist das Verhalten des
    /// vollen Laufs.
    @Test func scopedDeletionWithoutExemptionsClearsEverything() throws {
        let service = testService("scoped-leer")
        defer { aufraeumen(service: service) }

        anlegen(service: service, account: UUID().uuidString)
        try KeychainScopedDeletion.deleteAll(service: service, keepingAccounts: [])
        #expect(try KeychainScopedDeletion.accounts(service: service).isEmpty)
    }

    /// Idempotent: Ein zweiter Lauf über einen bereits geleerten Service ist Erfolg, kein Fehler.
    /// Sonst scheiterte jede Wiederaufnahme an ihrem eigenen Fortschritt.
    @Test func scopedDeletionIsIdempotent() throws {
        let service = testService("scoped-idem")
        defer { aufraeumen(service: service) }

        let bewahrt = LegacyTMDBKeychain.credentialRef.uuidString
        anlegen(service: service, account: bewahrt)
        anlegen(service: service, account: UUID().uuidString)

        try KeychainScopedDeletion.deleteAll(service: service, keepingAccounts: [bewahrt])
        try KeychainScopedDeletion.deleteAll(service: service, keepingAccounts: [bewahrt])

        #expect(try KeychainScopedDeletion.accounts(service: service) == [bewahrt])
    }

    /// Der Port, der in der App gebaut wird, muss dieselbe Ausnahme tragen — sonst löschte der
    /// Aufräum-Weg den TMDB-Schlüssel, obwohl er ihn erhalten soll.
    @Test func theLivePortCarriesTheExemption() throws {
        let service = testService("port")
        defer { aufraeumen(service: service) }

        let bewahrt = LegacyTMDBKeychain.credentialRef.uuidString
        anlegen(service: service, account: bewahrt)
        anlegen(service: service, account: UUID().uuidString)

        let port = LiveKeychainReset(service: service, preservedAccounts: [bewahrt])
        try port.deleteOrphanedCredentials()

        #expect(try KeychainScopedDeletion.accounts(service: service) == [bewahrt])
        #expect(try port.remainingOrphanedCount() == 0)
    }

    // --- Marker mit Scope ---

    /// Der Scope überlebt das Schreiben und Lesen — er trägt die Nummer, mit der ein
    /// abgestürzter ferngesteuerter Lauf fortgesetzt wird.
    @Test func theMarkerCarriesTheScope() throws {
        let service = testService("marker-scope")
        defer { aufraeumen(service: service) }

        let store = KeychainAppResetStateStore(installID: "A", service: service, account: "state")
        try store.save(
            AppResetPersistedState(
                isRunning: true, lastCompletedStep: .deleteCatalogCaches,
                scope: .remoteCleanup(number: 17)
            )
        )

        #expect(try store.load().scope == .remoteCleanup(number: 17))
    }

    /// **Ein Altmarker ohne Scope-Feld liest weiter** — und läuft die Alt-Folge ohne Broadcast.
    /// Ohne diesen Fallback wäre der Fortschritt eines Nutzers weg, der beim Update mitten im
    /// Reset steckt.
    @Test func aLegacyMarkerWithoutScopeStillDecodes() throws {
        let alt = """
        {"isRunning":true,"lastCompletedStep":"deleteLocal","abandoned":false,"failureCount":0}
        """
        let decoded = try JSONDecoder().decode(
            AppResetPersistedState.self, from: Data(alt.utf8)
        )

        #expect(decoded.isRunning)
        #expect(decoded.lastCompletedStep == .deleteLocal)
        #expect(decoded.scope == nil)
        #expect(!AppResetPlan.steps(for: decoded.scope).contains(.broadcast))
    }
}
