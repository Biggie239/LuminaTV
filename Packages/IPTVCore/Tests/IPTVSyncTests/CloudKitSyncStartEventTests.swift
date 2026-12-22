import Foundation
import Testing
@testable import IPTVSync

/// B-861: Core Data meldet jeden Import und Export zweimal — beim Start ohne `endDate` und mit
/// `succeeded == false`, beim Ende mit dem Ergebnis. Die Startmeldung ist kein Fehlschlag.
/// Vorher landete jeder Export (während der Wiedergabe alle 10 s) als `kein-fehlerobjekt/0` im
/// Protokoll, obwohl er Sekunden später erfolgreich endete.
@Suite @MainActor struct CloudKitSyncStartEventTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private func makeStore() throws -> CloudKitSyncStatusStore {
        let suiteName = "CloudKitSyncStartEventTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { nil }
        )
    }

    @Test func startedEventIsNotAFailure() throws {
        let store = try makeStore()

        for art in [CloudKitSyncEventKind.import, .export] {
            store.recordIfSuccessful(
                CloudKitSyncEventSnapshot(kind: art, succeeded: false, endDate: nil)
            )
        }
        #expect(store.lastSyncFailure == nil)
    }

    /// Eine Startmeldung räumt einen echten, älteren Fehlschlag nicht weg — nur ein späterer
    /// Erfolg darf das.
    @Test func startedEventKeepsAnEarlierFailure() throws {
        let store = try makeStore()
        let fehlschlag = CloudKitSyncFailureDetail(domain: "CKErrorDomain", code: 2)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(
                kind: .export, succeeded: false,
                endDate: Date(timeIntervalSince1970: 1_787_002_100), failure: fehlschlag
            )
        )
        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .export, succeeded: false, endDate: nil)
        )
        #expect(store.lastSyncFailure == fehlschlag)
    }
}
