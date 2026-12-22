import Foundation
import Testing
@testable import IPTVSync

/// Eigene Suite, weil die Zusage eine andere ist als in `CloudKitSyncStatusTests`: dort geht es
/// darum, dass keine Zeit ERFUNDEN wird — hier darum, dass eine echte Zeit dem richtigen Konto
/// gehoert. Abmelden und ein anderes iCloud-Konto anmelden darf die alte Zeit nicht erben.
///
/// Die Regel, die alle Faelle traegt: Eine Zeit ist sichtbar, wenn ihr Eigentuemer das gerade
/// angemeldete Konto ist. Geloescht wird nichts.
@Suite struct CloudKitSyncAccountOwnershipTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "CloudKitSyncAccountOwnershipTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @MainActor
    private func makeStore(
        defaults: UserDefaults,
        status: CloudKitAccountAvailability = .available,
        kennung: @escaping @Sendable () async -> String?
    ) -> CloudKitSyncStatusStore {
        CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { status },
            accountIdentityProvider: kennung
        )
    }

    // MARK: - Die Zeit gehoert einem Konto

    @Test @MainActor func aDateFromAnotherAccountStaysHidden() async throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_002_000)
        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let store = makeStore(defaults: defaults, kennung: { "KONTO-B" })
        await store.refreshAccountStatus()

        #expect(store.visibleLastSuccessfulSyncAt == nil)
    }

    @Test @MainActor func aDateFromTheSameAccountIsVisible() async throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_002_100)
        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let store = makeStore(defaults: defaults, kennung: { "KONTO-A" })
        await store.refreshAccountStatus()

        #expect(store.visibleLastSuccessfulSyncAt == date)
    }

    /// Zurueck zum ersten Konto: Die Zeit gehoert ihm weiterhin und darf wieder erscheinen.
    /// Sie wurde nie weggeworfen — genau deshalb geht das.
    @Test @MainActor func switchingBackShowsTheOwnAccountsDateAgain() async throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_002_150)
        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let beiB = makeStore(defaults: defaults, kennung: { "KONTO-B" })
        await beiB.refreshAccountStatus()
        #expect(beiB.visibleLastSuccessfulSyncAt == nil)

        let wiederA = makeStore(defaults: defaults, kennung: { "KONTO-A" })
        await wiederA.refreshAccountStatus()
        #expect(wiederA.visibleLastSuccessfulSyncAt == date)
    }

    /// **Unbekannt heisst nie etwas behaupten.** Ohne Netz liefert der Lader `nil` — dann ist
    /// weder ein Wechsel belegt noch ein Verbleib, und die Zeit bleibt unsichtbar statt
    /// moeglicherweise falsch.
    @Test @MainActor func anUnknownAccountShowsNothingAndDestroysNothing() async throws {
        let defaults = try makeDefaults()
        let date = Date(timeIntervalSince1970: 1_787_002_300)
        CloudKitLastSyncPersistence.set(date, accountID: "KONTO-A", defaults: defaults)

        let ohneNetz = makeStore(defaults: defaults, kennung: { nil })
        await ohneNetz.refreshAccountStatus()
        #expect(ohneNetz.visibleLastSuccessfulSyncAt == nil)
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults)?.date == date)

        let mitNetz = makeStore(defaults: defaults, kennung: { "KONTO-A" })
        await mitNetz.refreshAccountStatus()
        #expect(mitNetz.visibleLastSuccessfulSyncAt == date)
    }

    // MARK: - Der Nachtrag des Eigentuemers

    /// Der erste Abgleich einer Neuinstallation trifft ein, WAEHREND die Kennung geladen wird.
    /// Er bekommt seinen Eigentuemer nachgereicht und ueberlebt den Neustart.
    @Test @MainActor func aDateObservedBeforeTheAccountIsKnownGetsItsOwner() async throws {
        let defaults = try makeDefaults()
        let store = makeStore(defaults: defaults, kennung: { "KONTO-A" })
        let date = Date(timeIntervalSince1970: 1_787_002_400)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: date)
        )
        // Vor dem Abgleich gibt es keinen Eigentuemer -- also auch nichts Abgelegtes.
        #expect(store.lastSuccessfulSyncAt == date)
        #expect(CloudKitLastSyncPersistence.stored(defaults: defaults) == nil)

        await store.refreshAccountStatus()

        #expect(store.visibleLastSuccessfulSyncAt == date)
        let abgelegt = CloudKitLastSyncPersistence.stored(defaults: defaults)
        #expect(abgelegt?.date == date)
        #expect(abgelegt?.accountID == "KONTO-A")
    }

    /// Genau der Fall, den eine fruehere Fassung verlor: Kontowechsel auf B, und WAEHREND die
    /// Kennung geladen wird, meldet der Spiegel einen echten Erfolg unter B. Die alte Fassung
    /// warf diese frische, richtige Zeit weg, weil die Ablage noch A nannte.
    @Test @MainActor func aSuccessArrivingDuringTheIdentityLookupSurvives() async throws {
        let defaults = try makeDefaults()
        let alt = Date(timeIntervalSince1970: 1_787_002_500)
        CloudKitLastSyncPersistence.set(alt, accountID: "KONTO-A", defaults: defaults)

        let neu = Date(timeIntervalSince1970: 1_787_002_600)
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-B" }
        )
        // Der Erfolg trifft vor dem Abschluss des Abgleichs ein.
        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: neu)
        )

        await store.refreshAccountStatus()

        #expect(store.visibleLastSuccessfulSyncAt == neu)
        let abgelegt = CloudKitLastSyncPersistence.stored(defaults: defaults)
        #expect(abgelegt?.date == neu)
        #expect(abgelegt?.accountID == "KONTO-B")
    }

    // MARK: - Epoche: der juengste Lauf gewinnt, nicht der letzte

    /// Ein haengender alter Abruf darf einen frisch beobachteten Kontowechsel nicht
    /// ueberschreiben. Lauf 1 haengt am Tor und wuerde `.available` melden, Lauf 2 laeuft
    /// waehrenddessen komplett durch und meldet `.noAccount`. Am Ende muss `.noAccount`
    /// stehen — der juengste Lauf gewinnt, nicht der zuletzt zurueckkehrende.
    @Test @MainActor func aStaleRefreshDoesNotOverwriteAFresherOne() async throws {
        let defaults = try makeDefaults()
        let tor = Tor()
        let aufrufe = Aufrufzaehler()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: {
                let nummer = await aufrufe.naechste()
                guard nummer == 1 else { return .noAccount }
                await tor.warte()
                return .available
            },
            accountIdentityProvider: { "KONTO-A" }
        )

        let langsam = Task { @MainActor in await store.refreshAccountStatus() }
        while await aufrufe.stand < 1 { await Task.yield() }

        await store.refreshAccountStatus()
        #expect(store.accountStatus == .noAccount)

        await tor.oeffne()
        await langsam.value

        #expect(store.accountStatus == .noAccount)
    }
}

/// Ein Tor, das einen Provider anhaelt, bis der Test ihn freigibt.
actor Tor {
    private var offen = false
    private var wartende: [CheckedContinuation<Void, Never>] = []

    func warte() async {
        if offen { return }
        await withCheckedContinuation { fortsetzung in
            wartende.append(fortsetzung)
        }
    }

    func oeffne() {
        offen = true
        for fortsetzung in wartende { fortsetzung.resume() }
        wartende.removeAll()
    }
}

/// Vergibt Aufrufnummern, damit ein Provider je Lauf etwas anderes antworten kann.
actor Aufrufzaehler {
    private(set) var stand = 0

    func naechste() -> Int {
        stand += 1
        return stand
    }
}
