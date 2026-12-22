import CloudKit
import CoreData
import Foundation
import Testing
@testable import IPTVSync

/// Zaehlt Provider-Aufrufe ueber Aktor-Grenzen hinweg (die Provider sind `@Sendable`).
actor Zaehler {
    private(set) var stand = 0
    func hoch() { stand += 1 }
}

@Suite struct CloudKitSyncStatusTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "CloudKitSyncStatusTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func missingPersistenceDoesNotInventADate() throws {
        let defaults = try makeDefaults()
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults) == nil)
    }

    @Test func persistenceRoundTripsADateWithItsOwner() throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_000_000)

        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let abgelegt = CloudKitLastSyncPersistence.stored(defaults: defaults)
        #expect(abgelegt?.date == date)
        #expect(abgelegt?.accountID == "KONTO-A")
    }

    @Test func persistenceIgnoresANonDateValue() throws {
        let defaults = try makeDefaults()
        defaults.set(0.0, forKey: CloudKitLastSyncPersistence.lastSuccessfulSyncKey)
        defaults.set("KONTO-A", forKey: CloudKitLastSyncPersistence.lastSyncAccountKey)

        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults) == nil)
    }

    /// Die halbe Ablage gibt es nicht: Eine Zeit ohne Eigentuemer ist keine Zeit. Genau
    /// darauf ruht die Zusage, dass ein Nachtrag des Eigentuemers nur fuer Beobachtungen
    /// AUS DIESEM LAUF greifen kann.
    @Test func aStoredDateWithoutAnOwnerIsNotReadable() throws {
        let defaults = try makeDefaults()
        defaults.set(Date(timeIntervalSince1970: 1_787_000_050), forKey: CloudKitLastSyncPersistence.lastSuccessfulSyncKey)

        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults) == nil)
    }

    @Test func clearingRemovesBothHalves() throws {
        let defaults = try makeDefaults()
        CloudKitLastSyncPersistence.set(Date(timeIntervalSince1970: 1), accountID: "KONTO-A", defaults: defaults)

        CloudKitLastSyncPersistence.clear(defaults: defaults)

        #expect(defaults.object(forKey: CloudKitLastSyncPersistence.lastSuccessfulSyncKey) == nil)
        #expect(defaults.object(forKey: CloudKitLastSyncPersistence.lastSyncAccountKey) == nil)
    }

    @Test func successfulImportRecordsItsEndDate() {
        let end = Date(timeIntervalSince1970: 1_787_000_100)
        let date = CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: end)
            .recordedSyncDate
        #expect(date == end)
    }

    @Test func successfulExportRecordsItsEndDate() {
        let end = Date(timeIntervalSince1970: 1_787_000_200)
        let date = CloudKitSyncEventSnapshot(kind: .export, succeeded: true, endDate: end)
            .recordedSyncDate
        #expect(date == end)
    }

    @Test func failedImportDoesNotRecordADate() {
        let date = CloudKitSyncEventSnapshot(
            kind: .import,
            succeeded: false,
            endDate: Date(timeIntervalSince1970: 1_787_000_300)
        ).recordedSyncDate
        #expect(date == nil)
    }

    @Test func successfulSetupDoesNotCountAsSync() {
        let date = CloudKitSyncEventSnapshot(
            kind: .setup,
            succeeded: true,
            endDate: Date(timeIntervalSince1970: 1_787_000_400)
        ).recordedSyncDate
        #expect(date == nil)
    }

    @Test func successfulImportWithoutEndDateDoesNotInventOne() {
        let date = CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: nil)
            .recordedSyncDate
        #expect(date == nil)
    }

    @Test func snapshotIgnoresNotificationWithoutUserInfo() {
        let notification = Notification(name: NSPersistentCloudKitContainer.eventChangedNotification)
        #expect(CloudKitSyncEventSnapshot(notification: notification) == nil)
    }

    @Test func snapshotIgnoresNotificationWithWrongPayload() {
        let notification = Notification(
            name: NSPersistentCloudKitContainer.eventChangedNotification,
            userInfo: [NSPersistentCloudKitContainer.eventNotificationUserInfoKey: "kein Event"]
        )
        #expect(CloudKitSyncEventSnapshot(notification: notification) == nil)
    }

    @Test @MainActor func storeStartsWithoutATimestampWhenNothingWasObserved() throws {
        let defaults = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .noAccount },
            accountIdentityProvider: { "KONTO-A" }
        )
        #expect(store.lastSuccessfulSyncAt == nil)
    }

    @Test @MainActor func storeKeepsAPreviouslyObservedDate() throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_000_500)
        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )
        #expect(store.lastSuccessfulSyncAt == date)
    }

    @Test @MainActor func storeIgnoresFailedAndSetupEvents() throws {
        let defaults = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )
        let end = Date(timeIntervalSince1970: 1_787_000_600)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .setup, succeeded: true, endDate: end)
        )
        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: false, endDate: end)
        )
        store.recordIfSuccessful(nil)

        #expect(store.lastSuccessfulSyncAt == nil)
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults) == nil)
    }

    @Test @MainActor func storeRecordsALaterSuccessAndIgnoresAnOlderOne() async throws {
        let defaults = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )
        await store.refreshAccountStatus()
        let first = Date(timeIntervalSince1970: 1_787_000_700)
        let later = Date(timeIntervalSince1970: 1_787_000_800)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: first)
        )
        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .export, succeeded: true, endDate: later)
        )
        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: first)
        )

        #expect(store.lastSuccessfulSyncAt == later)
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults)?.date == later)
    }

    @Test func accountAvailabilityMapsEveryKnownStatus() {
        #expect(CloudKitAccountAvailability(.available) == .available)
        #expect(CloudKitAccountAvailability(.noAccount) == .noAccount)
        #expect(CloudKitAccountAvailability(.restricted) == .restricted)
        #expect(CloudKitAccountAvailability(.temporarilyUnavailable) == .temporarilyUnavailable)
        #expect(CloudKitAccountAvailability(.couldNotDetermine) == .unknown)
    }

    /// Diese eine Entscheidung traegt die gesamte Fusszeile: Nur `available` gleicht ab, jeder
    /// andere Stand bekommt den Satz „bleibt auf diesem Geraet" — und NICHT „kein Konto".
    /// Frueher stand daneben ein zweiter Test auf die Fusszeilen-Konstanten; der verglich die
    /// Konstante mit sich selbst und konnte per Konstruktion nicht fehlschlagen.
    @Test func onlyAvailableAllowsICloudSync() {
        #expect(CloudKitAccountAvailability.available.allowsICloudSync)
        for status: CloudKitAccountAvailability in [
            .noAccount, .restricted, .temporarilyUnavailable, .unknown
        ] {
            #expect(!status.allowsICloudSync)
        }
    }

    @Test @MainActor func startRefreshesAccountStatusWithoutInventingASync() async throws {
        let defaults = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )

        store.start()
        await store.refreshAccountStatus()

        #expect(store.accountStatus == .available)
        #expect(store.lastSuccessfulSyncAt == nil)
        store.stop()
    }

    /// **Idempotenz, und zwar nachweisbar.** Eine frühere Fassung dieses Tests prüfte nur, dass
    /// Status und Zeit nach dem zweiten `start()` noch stimmen — das taten sie auch ohne jede
    /// Idempotenz, weil `start()` den Status gar nicht anfasst und die Zeit aus derselben
    /// Ablage zurückgelesen worden wäre. Er konnte per Konstruktion nicht fehlschlagen.
    ///
    /// Was zählt, ist die Anzahl der Beobachter: Ein zweiter Satz Schleifen wäre unkündbar und
    /// liefe bis zum Prozessende mit. Der Zähler im Provider macht genau das sichtbar.
    @Test @MainActor func startTwiceDoesNotStartASecondObserver() async throws {
        let defaults = try makeDefaults()
        let abrufe = Zaehler()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: {
                await abrufe.hoch()
                return .available
            },
            accountIdentityProvider: { "KONTO-A" }
        )
        let date = Date(timeIntervalSince1970: 1_787_001_000)

        store.start()
        await store.refreshAccountStatus()
        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: date)
        )
        let nachDemErstenStart = await abrufe.stand

        store.start()
        // Dem zweiten Beobachter Gelegenheit geben, sich zu zeigen: Sein erster Schritt waere
        // ein Statusabruf. Ohne dieses Nachlaufen koennte die Zusicherung ihn schlicht
        // verpassen und der Test waere gruen, ohne etwas zu beweisen.
        for _ in 0..<20 { await Task.yield() }
        #expect(await abrufe.stand == nachDemErstenStart)
        #expect(store.accountStatus == .available)
        #expect(store.lastSuccessfulSyncAt == date)
        store.stop()
    }

    @Test @MainActor func lastSyncStaysHiddenUntilAccountStatusIsKnown() throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_001_050)
        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )

        #expect(store.lastSuccessfulSyncAt == date)
        #expect(store.accountStatus == .unknown)
        #expect(store.visibleLastSuccessfulSyncAt == nil)
    }

    @Test @MainActor func lastSyncStaysHiddenWhenAccountDoesNotAllowSync() async throws {
        let defaults = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .noAccount },
            accountIdentityProvider: { "KONTO-A" }
        )
        let date = Date(timeIntervalSince1970: 1_787_001_100)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: date)
        )
        await store.refreshAccountStatus()

        #expect(store.lastSuccessfulSyncAt == date)
        #expect(store.visibleLastSuccessfulSyncAt == nil)
    }

    @Test @MainActor func lastSyncIsVisibleOnlyWhenAccountAllowsSync() async throws {
        let defaults = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )
        let date = Date(timeIntervalSince1970: 1_787_001_200)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: date)
        )
        await store.refreshAccountStatus()

        #expect(store.visibleLastSuccessfulSyncAt == date)
    }
}
