import Foundation
import Security
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-738: Dieselbe Semantik-Suite über beide Ablagewege. Wer eine Regel ändert, bricht
/// beide Konformen sichtbar — nicht zwei parallele Kopien, die auseinanderlaufen können.
@Suite struct AppResetStateStoreSemanticsHostedTests {
    @Test(arguments: AppResetStoreKind.allCases)
    func emptyLoadsAsIdle(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            let loaded = try harness.store().load()
            #expect(loaded == .idle)
        }
    }

    @Test(arguments: AppResetStoreKind.allCases)
    func runningStateRoundTripsThroughASecondInstance(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            let running = AppResetPersistedState(
                isRunning: true, lastCompletedStep: .deleteLocal, failedStep: nil, failureCount: 0
            )
            try harness.store().save(running)
            let loaded = try harness.peerStore().load()
            #expect(loaded.isRunning)
            #expect(loaded.lastCompletedStep == .deleteLocal)
            #expect(loaded.installID == harness.installID)
        }
    }

    @Test(arguments: AppResetStoreKind.allCases)
    func foreignInstallIdentityLooksIdle(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            try harness.store().save(
                AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteSynced)
            )
            let loaded = try harness.store(installID: "other-device").load()
            #expect(loaded == .idle)
        }
    }

    @Test(arguments: AppResetStoreKind.allCases)
    func corruptPayloadMakesLoadThrow(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            try harness.writeCorruptPayload()
            #expect(throws: (any Error).self) { try harness.store().load() }
        }
    }

    @Test(arguments: AppResetStoreKind.allCases)
    func peekAlphabetIsComplete(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            #expect(harness.peek() == .missing)

            try harness.writeCorruptPayload()
            #expect(harness.peek() == .unreadable)
            try harness.store().clear()

            try harness.store().save(
                AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteLocal)
            )
            #expect(harness.peek() == .running)

            try harness.store().save(
                AppResetPersistedState(
                    isRunning: false, lastCompletedStep: .deleteLocal, abandoned: true
                )
            )
            #expect(harness.peek() == .notRunning)
        }
    }

    @Test(arguments: AppResetStoreKind.allCases)
    func clearOfAMissingMarkerSucceedsAndStaysIdle(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            try harness.store().clear()
            let idle = try harness.peerStore().load()
            #expect(idle == .idle)
            #expect(harness.peek() == .missing)
        }
    }

    @Test(arguments: AppResetStoreKind.allCases)
    func clearRemovesASavedMarkerForASecondInstance(kind: AppResetStoreKind) throws {
        try AppResetStoreHarness.with(kind) { harness in
            try harness.store().save(
                AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteFiles)
            )
            try harness.store().clear()
            let idle = try harness.peerStore().load()
            #expect(idle == .idle)
            #expect(harness.peek() == .missing)
        }
    }
}

/// Nachweis an den echten Symbolen, nicht als Kommentar: die drei Produktions-Bereichsnamen
/// (Marker, Zugänge, Installations-Kennung) sind paarweise verschieden.
@Suite struct AppResetServiceNameHostedTests {
    @Test func productionServiceNamesArePairwiseDisjoint() {
        let marker = KeychainAppResetStateStore.productionService
        let credentials = KeychainServiceWideDeletion.productionService
        let install = InstallIdentity.keychainService

        #expect(marker != credentials)
        #expect(marker != install)
        #expect(credentials != install)
    }

    @Test func twoKeychainServicesDoNotShareState() throws {
        let serviceA = "de.lokalwerk.iptv.reset.test.\(UUID().uuidString)"
        let serviceB = "de.lokalwerk.iptv.reset.test.\(UUID().uuidString)"
        let storeA = KeychainAppResetStateStore(installID: "same", service: serviceA)
        let storeB = KeychainAppResetStateStore(installID: "same", service: serviceB)
        defer {
            try? storeA.clear()
            try? storeB.clear()
        }

        try storeA.save(AppResetPersistedState(isRunning: true, lastCompletedStep: .deleteLocal))
        let fromB = try storeB.load()
        let fromA = try storeA.load()
        #expect(fromB == .idle)
        #expect(fromA.isRunning)
    }
}

enum AppResetStoreKind: String, CaseIterable, Sendable {
    case file
    case keychain
}

private struct AppResetStoreHarness {
    let kind: AppResetStoreKind
    let installID: String
    private let fileURL: URL?
    private let service: String
    private let account: String

    static func with(
        _ kind: AppResetStoreKind,
        installID: String = "harness-device",
        _ body: (AppResetStoreHarness) throws -> Void
    ) throws {
        let harness = AppResetStoreHarness(kind: kind, installID: installID)
        defer { harness.teardown() }
        try body(harness)
    }

    private init(kind: AppResetStoreKind, installID: String) {
        self.kind = kind
        self.installID = installID
        self.account = "state"
        switch kind {
        case .file:
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "b738-store-\(UUID().uuidString)", directoryHint: .isDirectory)
            self.fileURL = directory.appending(path: FileAppResetStateStore.fileName)
            self.service = ""
        case .keychain:
            self.fileURL = nil
            self.service = "de.lokalwerk.iptv.reset.test.\(UUID().uuidString)"
        }
    }

    func store(installID: String? = nil) -> any AppResetStateStoring {
        let id = installID ?? self.installID
        switch kind {
        case .file:
            return FileAppResetStateStore(fileURL: fileURL!, installID: id)
        case .keychain:
            return KeychainAppResetStateStore(installID: id, service: service, account: account)
        }
    }

    func peerStore(installID: String? = nil) -> any AppResetStateStoring {
        store(installID: installID)
    }

    func peek() -> FileAppResetStateStore.MarkerFilePeek {
        switch kind {
        case .file:
            return FileAppResetStateStore.peekFile(at: fileURL!)
        case .keychain:
            return KeychainAppResetStateStore.peek(service: service, account: account)
        }
    }

    func writeCorruptPayload() throws {
        switch kind {
        case .file:
            let directory = fileURL!.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("kein-json".utf8).write(to: fileURL!)
        case .keychain:
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrSynchronizable as String: false,
                kSecValueData as String: Data("kein-json".utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let status = SecItemAdd(query as CFDictionary, nil)
            guard status == errSecSuccess else {
                throw KeychainAppResetStateStore.StoreError(status: status)
            }
        }
    }

    func teardown() {
        switch kind {
        case .file:
            if let fileURL {
                try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
            }
        case .keychain:
            try? KeychainAppResetStateStore(
                installID: installID, service: service, account: account
            ).clear()
        }
    }
}
