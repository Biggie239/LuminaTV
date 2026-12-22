import Foundation
import Security
import SwiftData
import SwiftUI
import Synchronization
import Testing
import UIKit
import IPTVModels
import IPTVPairing
@testable import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-905 PR 7c (Plan §25.7 E-01 bis E-10, AT-1, AT-5):**
/// Fokus nach Hinzufügen, leeres Adressfeld, Alt-Einstieg („Programmführer“-Zeile),
/// alte Seite ohne Neuanlage, Altadress-Bereinigung bei Neuanlage/Draft-Empfang und
/// unverändertes Verhalten bei geschlossenem Schalter.
@Suite @MainActor struct EPGSourceTVFormsHostedTests {
    // MARK: - E-01 / AT-5: Fokus nach Hinzufügen erst nach @Query-Bestätigung

    @Test func afterAddFocusGoesToTheNewCard() async {
        let existing = UUID()
        let createdID = UUID()

        // 1. Solange @Query die neue Karte noch nicht liefert, wartet die Fokusauflösung (T6).
        let pending = EPGSourceTVRules.PendingFocus.afterAdd(createdID)
        #expect(EPGSourceTVRules.resolvePendingFocus(pending, currentRowIDs: [existing]) == .wait)

        // 2. Sobald @Query genau diese Karte bestätigt, wird sie fokussiert.
        #expect(EPGSourceTVRules.resolvePendingFocus(pending, currentRowIDs: [existing, createdID]) == .row(createdID))

        // 3. `createReturningID` liefert die neue Kennung nur für den noch aktiven Formularbesuch (AT-5, Klasse R).
        var ports = EPGSourceWriteModel.Ports.inert
        ports.create = { _, _ in createdID }
        let write = EPGSourceWriteModel(ports: ports)
        let session = EPGFormSession()
        write.formDidAppear(session)

        var receivedID: UUID?
        write.createReturningID(name: "Neu", address: "https://epg.example/a.xml", session: session) { id in
            receivedID = id
        }
        for _ in 0..<200 where write.isBusy { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(receivedID == createdID, "Aktiver Besuch erhält die neue Quellenkennung")

        // Gegenprobe: verschwindet das Formular vor Rückkehr, wird `onSuccess` verworfen.
        let staleSession = EPGFormSession()
        write.formDidAppear(staleSession)
        write.formDidDisappear(staleSession)
        var staleCalled = false
        write.createReturningID(name: "Spät", address: "https://epg.example/b.xml", session: staleSession) { _ in
            staleCalled = true
        }
        for _ in 0..<200 where write.isBusy { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(!staleCalled, "Geschlossener Besuch darf kein Fokusziel mehr setzen")
    }

    @Test func aWaitingFocusReturnAcceptsOnlyTheOriginalCard() {
        let request = EPGSourceTVRules.PendingFocus.afterAdd(UUID())
        #expect(request.acceptsFocus(.addSource))
        #expect(!request.acceptsFocus(.row(UUID())))
    }

    @Test func focusRetryRequiresTheSameRequestAndTheActivePane() {
        let request = EPGSourceTVRules.FocusRetry(origin: .addSource, target: .row(UUID()))

        #expect(request.canApply(currentID: request.id, isPaneActive: true, isRailFocused: false))
        #expect(!request.canApply(currentID: request.id, isPaneActive: true, isRailFocused: true))
        #expect(!request.canApply(currentID: request.id, isPaneActive: false, isRailFocused: false))
        #expect(!request.canApply(currentID: UUID(), isPaneActive: true, isRailFocused: false))
        #expect(!request.canApply(currentID: nil, isPaneActive: true, isRailFocused: false))
    }

    @Test func focusRequestDoesNotCountAsControlConfirmationDuringPop() {
        let request = EPGSourceTVRules.FocusRetry(origin: .addSource, target: .row(UUID()))

        #expect(request.canContinue(after: .bindingChanged(request.target)))
        #expect(request.canContinue(after: .bindingChanged(.addSource)))
        #expect(request.canContinue(after: .bindingChanged(nil)))
        #expect(request.canContinue(after: .bindingChanged(request.target)))
        #expect(!request.canContinue(after: .controlConfirmed(request.id)))
    }

    @Test func onlyTheActiveControlConfirmationEndsTheRetry() {
        let request = EPGSourceTVRules.FocusRetry(origin: .addSource, target: .row(UUID()))
        let staleRequest = EPGSourceTVRules.FocusRetry(origin: .addSource, target: request.target)

        #expect(request.canContinue(after: .controlConfirmed(staleRequest.id)))
        #expect(!request.canContinue(after: .bindingChanged(.row(UUID()))))
        #expect(!request.canContinue(after: .controlConfirmed(request.id)))
        #expect(!request.canApply(currentID: nil, isPaneActive: true, isRailFocused: false))
    }

    // MARK: - E-05: Adressseite immer leer & nur für eigene Quellen

    @Test func theAddressScreenNeverShowsTheStoredAddress() {
        let draft = EPGAddressDraft()
        #expect(draft.text.isEmpty, "Ein neuer Adress-Entwurf ist immer leer (N-5)")

        let own = makeRow(kind: .own)
        let legacy = makeRow(kind: .legacy, playlistID: UUID())
        let provider = makeRow(kind: .provider, playlistID: UUID())

        #expect(EPGSourceTVRules.detailActions(for: own, ownRows: [own]).canEditAddress)
        #expect(!EPGSourceTVRules.detailActions(for: legacy, ownRows: [legacy]).canEditAddress, "Altfeld nie über Adresseingabe")
        #expect(!EPGSourceTVRules.detailActions(for: provider, ownRows: []).canEditAddress)
    }

    // MARK: - E-07: Programmführer-Zeile

    @Test func theLegacyEntryOpensTheOldPageOnlyForATVOnlyAddress() {
        #expect(
            EPGSourceTVRules.legacyEntryDestination(
                epgSourcesOffered: true, hasLocalEPGOverride: true, hasMarker: false
            ) == .oldPage,
            "Altfall „nur Apple TV“ öffnet weiter die alte Seite"
        )
        #expect(
            EPGSourceTVRules.legacyEntryDestination(
                epgSourcesOffered: true, hasLocalEPGOverride: false, hasMarker: false
            ) == .tvProgrammeArea
        )
        #expect(
            EPGSourceTVRules.legacyEntryDestination(
                epgSourcesOffered: true, hasLocalEPGOverride: true, hasMarker: true
            ) == .tvProgrammeArea
        )
        #expect(
            EPGSourceTVRules.legacyEntryDestination(
                epgSourcesOffered: true, hasLocalEPGOverride: false, hasMarker: true
            ) == .tvProgrammeArea
        )
    }

    // MARK: - E-08: Alte Seite ohne lokale Altadresse bietet kein Feld

    @Test func theOldPageOffersNoNewAddressWhenOffered() {
        #expect(
            !EPGSourceTVRules.oldEPGPageAllowsEdit(
                epgSourcesOffered: true, hasLocalOverride: false, hasMarker: false
            ),
            "Ohne lokale Altadresse kein neues Altfeld anlegbar (T7)"
        )
        #expect(
            !EPGSourceTVRules.oldEPGPageAllowsEdit(
                epgSourcesOffered: true, hasLocalOverride: true, hasMarker: true
            ),
            "Marker-Altfeld wird auf der alten Seite nicht bearbeitet"
        )
        #expect(
            EPGSourceTVRules.oldEPGPageAllowsEdit(
                epgSourcesOffered: true, hasLocalOverride: true, hasMarker: false
            ),
            "Bestehender Altfall „nur Apple TV“ bleibt bearbeit- und entfernbar"
        )
    }

    // MARK: - E-09 / AT-1: Neue TV-Playlist trägt bei offenem Schalter nie eine Altadresse

    @Test func aNewTVPlaylistNeverCarriesALegacyAddressWhenOffered() throws {
        let overrideURL = "https://epg.example/legacy.xml"
        #expect(EPGSourceTVRules.effectiveCreateEPGOverride(overrideURL, epgSourcesOffered: true).isEmpty)

        let rawSecret = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: "https://tv.example/list.m3u", epgOverrideURL: overrideURL
            )
        )
        let sanitized = EPGSourceTVRules.sanitizedM3USecretForTVCreate(rawSecret, epgSourcesOffered: true)
        let decoded = try ProviderAccess.m3uPayload(secret: sanitized)
        #expect(decoded.playlistURL == "https://tv.example/list.m3u")
        #expect(decoded.epgOverrideURL == nil || decoded.epgOverrideURL?.isEmpty == true)
    }

    // MARK: - E-10: Geschlossener Schalter unverändert zur Basis

    @Test func closedGateTVFormsMatchTheBaseline() throws {
        let overrideURL = "https://epg.example/legacy.xml"
        #expect(
            EPGSourceTVRules.legacyEntryDestination(
                epgSourcesOffered: false, hasLocalEPGOverride: false, hasMarker: false
            ) == .oldPage
        )
        #expect(
            EPGSourceTVRules.oldEPGPageAllowsEdit(
                epgSourcesOffered: false, hasLocalOverride: false, hasMarker: false
            )
        )
        #expect(EPGSourceTVRules.effectiveCreateEPGOverride(overrideURL, epgSourcesOffered: false) == overrideURL)

        let rawSecret = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: "https://tv.example/list.m3u", epgOverrideURL: overrideURL
            )
        )
        let unchanged = EPGSourceTVRules.sanitizedM3USecretForTVCreate(rawSecret, epgSourcesOffered: false)
        let decoded = try ProviderAccess.m3uPayload(secret: unchanged)
        #expect(decoded.epgOverrideURL == overrideURL)
    }

    // MARK: - Routen-Tor für 7c

    @Test func tvProgrammeFormRoutesSitBehindTheSourcesGate() {
        #expect(TVSettingsRoute.tvProgrammeAdd.sensitiveArea == .sourceManagement)
        #expect(TVSettingsRoute.tvProgrammeAddress(UUID()).sensitiveArea == .sourceManagement)
    }

    // MARK: - Fernlöschung vor @Query-Bestätigung

    @Test func afterAddFocusResolvesWhenRemoteDeleteArrivesBeforeConfirmation() {
        let existing = UUID()
        let createdID = UUID()
        let pending = EPGSourceTVRules.PendingFocus.afterAdd(createdID)

        #expect(
            EPGSourceTVRules.resolvePendingFocus(
                pending, currentRowIDs: [existing], deletedEntryIDs: [createdID]
            ) == .row(existing),
            "Fernlöschung verbraucht .afterAdd und fokussiert die erste lebende Karte"
        )
        #expect(
            EPGSourceTVRules.resolvePendingFocus(
                pending, currentRowIDs: [], deletedEntryIDs: [createdID]
            ) == .syncAll,
            "Ohne verbleibende Karte landet der Fokus auf „Alle jetzt synchronisieren“"
        )
    }

    // MARK: - Kopplungs-Empfang für bestehende M3U-Quelle bereinigt Altadresse

    @Test func credentialPairingStoreStripsLegacyEPGOverrideWhenOfferedAndKeepsItWhenClosed() async throws {
        let overrideURL = "https://epg.example/legacy.xml"
        let playlistURL = "https://tv.example/list.m3u"
        let m3uSecret = try #require(
            M3UCredentialPayload.secretData(playlistURL: playlistURL, epgOverrideURL: overrideURL)
        )

        // 1. Offener Schalter: Altadresse wird vor dem Speichern entfernt, Playlist bleibt erhalten.
        let openContainer = try ModelContainerFactory.makeInMemoryContainer()
        let openKeychain = InMemoryTestCredentialStore()
        let openRef = UUID()
        let openSourceID = try await SourceRepository.make(modelContainer: openContainer)
            .add(kind: .m3uURL, displayName: "M3U Offen", credentialRef: openRef)
        let openStore = CredentialPairingStore(
            container: openContainer, keychain: openKeychain, parental: openParentalModel(), epgSourcesOffered: true
        )
        let openReport = await openStore.store(
            payload: PairingPayload(secretsBySourceID: [openSourceID: m3uSecret]),
            descriptors: [PairingSourceDescriptor(sourceID: openSourceID, credentialRef: openRef)],
            needed: [openSourceID]
        )
        #expect(openReport.storedCount == 1)
        let openDecoded = try ProviderAccess.m3uPayload(secret: try #require(openKeychain.value(for: openRef)))
        #expect(openDecoded.playlistURL == playlistURL)
        #expect(openDecoded.epgOverrideURL == nil || openDecoded.epgOverrideURL?.isEmpty == true)

        // 2. Geschlossener Schalter: Nutzlast bleibt unverändert (E-10).
        let closedContainer = try ModelContainerFactory.makeInMemoryContainer()
        let closedKeychain = InMemoryTestCredentialStore()
        let closedRef = UUID()
        let closedSourceID = try await SourceRepository.make(modelContainer: closedContainer)
            .add(kind: .m3uURL, displayName: "M3U Zu", credentialRef: closedRef)
        let closedStore = CredentialPairingStore(
            container: closedContainer, keychain: closedKeychain, parental: openParentalModel(), epgSourcesOffered: false
        )
        let closedReport = await closedStore.store(
            payload: PairingPayload(secretsBySourceID: [closedSourceID: m3uSecret]),
            descriptors: [PairingSourceDescriptor(sourceID: closedSourceID, credentialRef: closedRef)],
            needed: [closedSourceID]
        )
        #expect(closedReport.storedCount == 1)
        let closedDecoded = try ProviderAccess.m3uPayload(secret: try #require(closedKeychain.value(for: closedRef)))
        #expect(closedDecoded.playlistURL == playlistURL)
        #expect(closedDecoded.epgOverrideURL == overrideURL)
    }

    // MARK: - Hilfen

    private struct StubPasscode: DeviceOwnerAuthenticating {
        func isDevicePasscodeSet() async -> Bool { true }
        func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult { .unavailable }
    }

    private func openParentalModel() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: StubPasscode(), isOffered: false)
    }

    private final class InMemoryTestCredentialStore: CredentialStoring, @unchecked Sendable {
        private var storage: [UUID: Data] = [:]
        func save(credentialRef: UUID, secret: Data) throws { storage[credentialRef] = secret }
        func load(credentialRef: UUID) throws -> Data {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
        func delete(credentialRef: UUID) { storage.removeValue(forKey: credentialRef) }
        func value(for credentialRef: UUID) -> Data? { storage[credentialRef] }
    }

    private func makeRow(kind: EPGSourceRow.Kind, playlistID: UUID? = nil) -> EPGSourceRow {
        let id = UUID()
        return EPGSourceRow(
            id: id, kind: kind, playlistID: playlistID, name: "Test", position: 1,
            isOn: true, isEffective: true, address: .local, note: nil,
            target: kind == .own ? .external(entryID: id) : nil,
            lastRefreshAt: nil, intervalHours: 12, storedFailure: nil
        )
    }
}

// MARK: - Hilfsmittel für EPGOpenFlowIntegrationHostedTests (Plan §23.11)

final class OpenFlowFailRemoveBackend: EPGAddressAccountStoring {
    private let inner: KeychainEPGAddressAccounts
    private let shouldFailRemove: Mutex<Bool>
    init(inner: KeychainEPGAddressAccounts, failRemove: Bool) {
        self.inner = inner
        self.shouldFailRemove = Mutex(failRemove)
    }
    func setFailRemove(_ fail: Bool) { shouldFailRemove.withLock { $0 = fail } }
    func create(account: String, data: Data) throws { try inner.create(account: account, data: data) }
    func write(account: String, data: Data, local: Bool) throws { try inner.write(account: account, data: data, local: local) }
    func read(account: String) throws -> Data { try inner.read(account: account) }
    func accounts() throws -> [String] { try inner.accounts() }
    func remove(account: String) throws {
        if shouldFailRemove.withLock({ $0 }) { throw EPGAddressStoreError.unreadable }
        try inner.remove(account: account)
    }
}

struct OpenFlowWatcherHostView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var sources: [Source]
    let committedSourceID: UUID
    let isHomePrepared: Bool
    let seams: EPGAutoRefreshSeams

    var body: some View {
        Color.clear.autoRefreshTriggerWatch(AutoRefreshEPGWatchBinding(
            sources: sources,
            committedSourceID: { committedSourceID },
            isActive: true, isTreeEnabled: true, isHomePrepared: isHomePrepared,
            isPlayerPresent: false, isImportPresented: false, isSourceSwitchPresented: false,
            seams: seams,
            container: modelContext.container,
            runLegacyPass: { Issue.record("Der Test erwartet den offenen Freigabeschalter") }
        ))
    }
}

/// Dauerhaft öffnende Schranke: `open()` weckt alle Wartenden und lässt auch später eintreffende `wait()` sofort durch.
final class OpenFlowBarrier: Sendable {
    private struct State {
        var isOpen = false
        var arrived = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())
    var hasArrived: Bool { state.withLock { $0.arrived } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { s -> Bool in
                s.arrived = true
                if s.isOpen { return true }
                s.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.isOpen = true
            let all = s.waiters
            s.waiters.removeAll()
            return all
        }
        for waiter in waiters { waiter.resume() }
    }
}

struct OpenFlowNoOpFiles: AppResetFileCleaning {
    func removeResetFiles() throws {}; func remainingCount() -> Int { 0 }
}

struct OpenFlowNoOpDefaults: AppResetUserDefaultsCleaning {
    func removePersistentDomain() {}; func remainingCount() -> Int { 0 }
    func disableCloudSync() {}; func removePersistentDomainKeepingSyncDisabled() {}; func remainingLocalResetCount() -> Int { 0 }
}

struct OpenFlowNoOpParental: AppResetParentalControlCleaning {
    func deleteParentalControl() throws {}
}

final class OpenFlowSpyKeychain: AppResetKeychainCleaning {
    let service: String
    private let count = Mutex(0)
    var localDeletes: Int { count.withLock { $0 } }
    init(service: String) { self.service = service }
    func deleteAllCredentials() throws {}; func remainingCount() throws -> Int { 0 }; func remainingLocalCount() throws -> Int { 0 }
    func deleteLocalCredentials() throws { count.withLock { $0 += 1 }; try KeychainLocalDeletion.deleteAll(service: service) }
}

struct OpenFlowDelayedWorld {
    let container: ModelContainer
    let cache: ChannelCacheRepository
    let playlist: Source
    let entry: UUID
    let coordinator: EPGRefreshCoordinator
}

@MainActor func openFlowCleanUp(_ service: String) {
    SecItemDelete([
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
    ] as CFDictionary)
}

@MainActor func openFlowMountWatcher(
    container: ModelContainer, committedSourceID: UUID, isHomePrepared: Bool, seams: EPGAutoRefreshSeams
) throws -> UIWindow {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let root = OpenFlowWatcherHostView(
        committedSourceID: committedSourceID, isHomePrepared: isHomePrepared, seams: seams
    )
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: root.modelContainer(container))
    window.isHidden = false
    return window
}

func openFlowWriteXMLTV(channel: String, title: String) throws -> URL {
    let start = Date.now.addingTimeInterval(-600), stop = Date.now.addingTimeInterval(3600)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    let xml = "<tv><programme start=\"\(formatter.string(from: start)) +0000\" "
        + "stop=\"\(formatter.string(from: stop)) +0000\" channel=\"\(channel)\"><title>\(title)</title></programme></tv>"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("openflow-\(UUID().uuidString).xml")
    try Data(xml.utf8).write(to: url)
    return url
}

@MainActor func openFlowWaitUntil(_ condition: @MainActor () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(12)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}
