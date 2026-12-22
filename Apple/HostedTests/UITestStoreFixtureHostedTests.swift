import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-871: Der UI-Test-Helfer, der Stores löscht, darf nur auf ein gültiges
/// Startargument reagieren — nie auf einen gespeicherten Wert, einen fehlenden oder einen
/// unbekannten Modus.
@Suite struct UITestStoreFixtureHostedTests {

    @Test(arguments: [
        [String](),
        ["-UITestCorruptStore"],
        ["-UITestCorruptStore", "typo"],
        ["-UITestCorruptStore", "LOCAL"],
        ["UITestCorruptStore", "local"]
    ])
    func invalidOrMissingArgumentSelectsNothing(arguments: [String]) {
        #expect(UITestStoreFixture.requestedMode(in: ["/app"] + arguments) == nil)
    }

    @Test func onlyExplicitModesAreAccepted() {
        #expect(UITestStoreFixture.requestedMode(in: ["/app", "-UITestCorruptStore", "local"]) == .local)
        #expect(UITestStoreFixture.requestedMode(in: ["/app", "-UITestCorruptStore", "synced"]) == .synced)
    }

    /// Ein gespeicherter Wert gleichen Namens löst nichts aus: Der Modus kommt nur aus den
    /// Startargumenten dieses Testprozesses, und die tragen den Schalter nicht.
    @Test func storedDefaultsValueIsIgnored() {
        let key = "UITestCorruptStore"
        UserDefaults.standard.set("local", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        #expect(UITestStoreFixture.requestedMode(in: ProcessInfo.processInfo.arguments) == nil)
    }

    @Test func localModeCorruptsLocalAndClearsSynced() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "fixture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appending(path: "local.store")
        let synced = root.appending(path: "synced.store")
        let sentinel = Data("sentinel".utf8)
        for url in [local, synced] { try sentinel.write(to: url) }

        UITestStoreFixture.prepare(.local, local: local, synced: synced)

        #expect(try Data(contentsOf: local).count == 4096)
        #expect(try Data(contentsOf: local) != sentinel)
        #expect(!FileManager.default.fileExists(atPath: synced.path(percentEncoded: false)))
    }
}

/// B-874: Der Testdaten-Modus liest nur das eigene Startargument mit genau dem Wert `demo`.
@Suite struct TestDataModeHostedTests {
    @Test func onlyTheExactArgumentAndValueRequestTheMode() {
        #expect(TestDataMode.isRequested(in: ["app", "-LuminaTestData", "demo"]))
        #expect(!TestDataMode.isRequested(in: ["app", "-LuminaTestData"]))
        #expect(!TestDataMode.isRequested(in: ["app", "-LuminaTestData", "Demo"]))
        #expect(!TestDataMode.isRequested(in: ["app", "-LuminaTestData", "-x", "demo"]))
        #expect(!TestDataMode.isRequested(in: ["app", "LuminaTestData", "demo"]))
    }

    /// Der Testprozess läuft ohne das Argument: Der Modus ist aus und setzt keine Schalter.
    @Test func withoutArgumentNothingIsApplied() {
        #expect(!TestDataMode.isActive)
        let suite = "TestDataModeHostedTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        TestDataMode.applyLaunchDefaultsIfRequested(defaults: defaults)
        #expect(defaults.volatileDomain(forName: UserDefaults.argumentDomain)[CloudKitSyncPreference.syncDisabledKey] == nil)
    }
}
