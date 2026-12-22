import Foundation
import IPTVModels
import Testing
@testable import IPTVSync

/// Gerätecode-Double: gesetzt oder nicht, Ergebnis der Prüfung frei wählbar.
final class FakeDeviceOwnerAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    var passcodeSet: Bool
    var result: DeviceOwnerAuthenticationResult
    private(set) var authenticateCalls = 0
    /// Biometrie-Entsperren (Nachtrag 2026-11-18).
    var biometry: DeviceBiometryKind = .faceID
    var biometricResult: DeviceOwnerAuthenticationResult = .succeeded
    private(set) var biometricCalls = 0

    init(passcodeSet: Bool = true, result: DeviceOwnerAuthenticationResult = .succeeded) {
        self.passcodeSet = passcodeSet
        self.result = result
    }

    func isDevicePasscodeSet() async -> Bool { passcodeSet }

    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult {
        authenticateCalls += 1
        return result
    }

    func availableBiometry() async -> DeviceBiometryKind { biometry }

    func authenticateWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult {
        biometricCalls += 1
        return biometricResult
    }
}

/// Uhr, die Tests von Hand vorstellen.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }
    var date: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    func set(_ date: Date) { lock.withLock { current = date } }
}

@MainActor
@Suite struct ParentalControlModelTests {
    // Eine kleine Iterationszahl hält die Tests schnell; der Hasher liest sie aus dem Datensatz.
    nonisolated static func record(for digits: String, iterations: Int = 1_000) throws -> PINRecord {
        try PINHasher.makeRecord(for: ParentalPIN(digits)!, iterations: iterations)
    }

    nonisolated static func pin(_ digits: String) -> ParentalPIN { ParentalPIN(digits)! }

    @MainActor struct Rig {
        let store = InMemoryParentalControlStore()
        let auth = FakeDeviceOwnerAuthenticator()
        let clock = TestClock()
        let model: ParentalControlModel

        init(offered: Bool = true, passcodeSet: Bool = true, existingPIN: String? = nil) throws {
            auth.passcodeSet = passcodeSet
            if let existingPIN { store.setPINRead(.found(try ParentalControlModelTests.record(for: existingPIN))) }
            let clock = clock
            model = ParentalControlModel(
                store: store, authenticator: auth, isOffered: offered, now: { clock.date }
            )
        }
    }

    // MARK: - Schalter aus

    @Test func gateOffShowsNothingAndLoadsNothing() async throws {
        let rig = try Rig(offered: false, existingPIN: "1234")
        await rig.model.load()
        #expect(!rig.model.isLoaded)
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        #expect(!rig.model.canEditLockList)
        #expect(await rig.model.verify(Self.pin("1234")) == .notAvailable)
        #expect(await rig.model.setUpPIN(Self.pin("1111"), confirmation: Self.pin("1111")) == .notAllowed)
        #expect(await rig.model.setLocksSettings(false) == false)
    }

    @Test func passcodeQuestionComesFromTheAuthenticator() async throws {
        let rig = try Rig(passcodeSet: false)
        #expect(await rig.model.devicePasscodeIsSet() == false)
        rig.auth.passcodeSet = true
        #expect(await rig.model.devicePasscodeIsSet())
    }

    @Test func releaseGateConstantIsOnSinceThisRelease() {
        #expect(ParentalControlReleaseGate.isOfferedInThisBuild)
    }

    // MARK: - Laden und Fail-closed

    @Test func loadWithoutPINIsOpen() async throws {
        let rig = try Rig()
        #expect(rig.model.gate(for: .sourceManagement) == .loading)
        await rig.model.load()
        #expect(rig.model.session == .noPIN)
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        // B-922: Gespeichert bleibt die Voreinstellung, angezeigt wird ohne PIN „aus" und nicht bedienbar.
        #expect(rig.model.lockList.locksSettings && rig.model.lockList.locksRecognizedAdult)
        #expect(!rig.model.displaysLocksSettings && !rig.model.displaysLocksRecognizedAdult)
        #expect(!rig.model.canEditLockSwitches)
    }

    @Test func loadWithPINIsLockedAndGateAsksForPIN() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
    }

    @Test func unreadablePINRecordIsFailClosed() async throws {
        let rig = try Rig()
        rig.store.setPINRead(.unreadable)
        await rig.model.load()
        #expect(rig.model.hasPIN)
        #expect(rig.model.session == .unavailable)
        #expect(rig.model.gate(for: .sourceManagement) == .unavailable)
        #expect(!rig.model.canEditLockList)
        // Retry nach Reparatur: gelesen wird wieder, der Zustand folgt.
        rig.store.setPINRead(.notFound)
        await rig.model.load()
        #expect(rig.model.gate(for: .sourceManagement) == .open)
    }

    @Test func unreadableOrUnknownLockListLocksSettingsWhenPINExists() async throws {
        for read in [ParentalLockListRead.unreadable, .unknownVersion(9)] {
            let rig = try Rig(existingPIN: "1234")
            rig.store.setLockListRead(read)
            await rig.model.load()
            #expect(rig.model.gate(for: .sourceManagement) == .locked)
            #expect(rig.model.lockListHealth != .ok)
            #expect(await rig.model.verify(Self.pin("1234")) == .verified)
            // Auch nach der PIN keine Bearbeitung einer Liste, die wir nicht lesen oder nicht überschreiben dürfen.
            #expect(!rig.model.canEditLockList)
            #expect(await rig.model.setLocksSettings(false) == false)
        }
    }

    @Test func settingsLockSwitchedOffOpensGateEvenWithPIN() async throws {
        let rig = try Rig(existingPIN: "1234")
        rig.store.setLockListRead(.found(ContentLockList(locksSettings: false)!))
        await rig.model.load()
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .open)
    }

    @Test func backgroundRelocksOnlyAnOpenSession() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(rig.model.gate(for: .sourceManagement) == .open)
        rig.model.appEnteredBackground()
        #expect(rig.model.session == .locked)
        #expect(rig.model.gate(for: .sourceManagement) == .locked)
    }

    // MARK: - Einrichten

    @Test func setupTwiceMismatchSavesNothing() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("1234"), confirmation: Self.pin("1235")) == .mismatch)
        #expect(rig.store.loadPINRecord() == .notFound)
        #expect(rig.model.session == .noPIN)
    }

    @Test func setupSavesHashedRecordAndOpensSession() async throws {
        let rig = try Rig()
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .saved)
        #expect(rig.model.session == .unlocked)
        guard case .found(let record) = rig.store.loadPINRecord() else {
            Issue.record("Datensatz fehlt")
            return
        }
        #expect(PINHasher.verify(Self.pin("4711"), against: record))
        #expect(!PINHasher.verify(Self.pin("0000"), against: record))
    }

    @Test func setupRequiresDevicePasscode() async throws {
        let rig = try Rig(passcodeSet: false)
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .passcodeRequired)
        #expect(rig.store.loadPINRecord() == .notFound)
        #expect(!rig.model.hasPIN)
    }

    @Test func setupIsRefusedWhenAPINAlreadyExists() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        #expect(await rig.model.setUpPIN(Self.pin("9999"), confirmation: Self.pin("9999")) == .notAllowed)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
    }

    @Test func storeWriteFailureOnSetupReportsAndKeepsNoPIN() async throws {
        let rig = try Rig()
        await rig.model.load()
        rig.store.failNextWrite(with: .keychain(status: -25_300))
        #expect(await rig.model.setUpPIN(Self.pin("4711"), confirmation: Self.pin("4711")) == .storeFailure)
        #expect(rig.model.session == .noPIN)
    }

    // MARK: - Ändern und Entfernen

    @Test func changeRequiresTheOldPIN() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        let wrong = await rig.model.changePIN(
            current: Self.pin("0000"), new: Self.pin("5678"), confirmation: Self.pin("5678")
        )
        #expect(wrong == .verification(.wrong(remainingFreeAttempts: 4, wait: nil)))
        // Die alte PIN gilt weiter.
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
        #expect(await rig.model.verify(Self.pin("5678")) != .verified)
    }

    @Test func changeWithOldPINReplacesIt() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        let changed = await rig.model.changePIN(
            current: Self.pin("1234"), new: Self.pin("5678"), confirmation: Self.pin("5678")
        )
        #expect(changed == .changed)
        #expect(await rig.model.verify(Self.pin("5678")) == .verified)
        #expect(await rig.model.verify(Self.pin("1234")) != .verified)
    }

    @Test func changeMismatchLeavesOldPINAndCountsNoAttempt() async throws {
        let rig = try Rig(existingPIN: "1234")
        await rig.model.load()
        let result = await rig.model.changePIN(
            current: Self.pin("1234"), new: Self.pin("5678"), confirmation: Self.pin("5679")
        )
        #expect(result == .mismatch)
        #expect(rig.store.loadAttemptState() == .notFound)
        #expect(await rig.model.verify(Self.pin("1234")) == .verified)
    }

    @Test func removeRequiresOldPINAndKeepsTheList() async throws {
        let rig = try Rig(existingPIN: "1234")
        let key = HiddenGroupKey(sourceID: UUID(), kind: .live, groupTitle: "Test")
        let list = ContentLockList(lockedGroups: [key])!
        rig.store.setLockListRead(.found(list))
        await rig.model.load()
        #expect(await rig.model.removePIN(current: Self.pin("0000")) == .wrong(remainingFreeAttempts: 4, wait: nil))
        #expect(rig.model.hasPIN)
        #expect(await rig.model.removePIN(current: Self.pin("1234")) == .verified)
        #expect(rig.model.session == .noPIN)
        #expect(rig.store.loadPINRecord() == .notFound)
        #expect(rig.store.loadAttemptState() == .notFound)
        #expect(rig.store.loadLockList() == .found(list))
        #expect(rig.model.lockList == list)
    }
}
