import Foundation
import Testing
@testable import IPTVSync

/// Ergebnis der Hilfsmethode `changePIN` (nur Tests): Der Ablauf besteht im Modell aus Prüfen der
/// alten PIN, Kandidat und Bestätigung — die Hilfen fassen ihn für die Tabellenfälle zusammen.
enum ParentalChangeOutcome: Equatable {
    case changed
    case mismatch
    case passcodeRequired
    case verification(ParentalVerifyOutcome)
    case storeFailure
}

extension ParentalControlModel {
    /// Kandidat und Bestätigung in einem Aufruf.
    func twoStep(
        _ pin: ParentalPIN, _ confirmation: ParentalPIN, purpose: ParentalNewPINPurpose
    ) async -> ParentalSetupOutcome {
        switch await beginNewPIN(pin, purpose: purpose) {
        case .passcodeRequired: return .passcodeRequired
        case .notAllowed: return .notAllowed
        case .ready: return await confirmNewPIN(confirmation)
        }
    }

    func setUpPIN(_ pin: ParentalPIN, confirmation: ParentalPIN) async -> ParentalSetupOutcome {
        await twoStep(pin, confirmation, purpose: .setUp)
    }

    func replacePINAfterDeviceOwnerAuthentication(
        _ pin: ParentalPIN, confirmation: ParentalPIN
    ) async -> ParentalSetupOutcome {
        await twoStep(pin, confirmation, purpose: .replace)
    }

    func changePIN(
        current: ParentalPIN, new pin: ParentalPIN, confirmation: ParentalPIN
    ) async -> ParentalChangeOutcome {
        let check = await verify(current, grantsChange: true)
        guard check == .verified else { return .verification(check) }
        switch await twoStep(pin, confirmation, purpose: .change) {
        case .saved: return .changed
        case .mismatch: return .mismatch
        case .passcodeRequired: return .passcodeRequired
        case .notAllowed, .storeFailure, .lockListUnavailable: return .storeFailure
        }
    }

    func cancelDeviceOwnerAuthorization() { cancelPendingAuthorizations() }
}

/// Hält genau einen Aufruf an, bis der Test ihn freigibt — ohne Zeitschlaf, nur über Signale.
final class PauseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var entered = false
    private let semaphore = DispatchSemaphore(value: 0)

    func arm() { lock.withLock { armed = true; entered = false } }

    /// Vom blockierenden Aufrufer (Hintergrund-Thread) gerufen.
    func pauseIfArmed() {
        let shouldPause = lock.withLock { () -> Bool in
            guard armed else { return false }
            armed = false
            entered = true
            return true
        }
        if shouldPause { semaphore.wait() }
    }

    var hasEntered: Bool { lock.withLock { entered } }
    func release() { semaphore.signal() }

    func waitUntilEntered() async {
        while !hasEntered { await Task.yield() }
    }
}

/// Schlüsselbund-Double, dessen Lese- und Schreibzugriffe sich anhalten lassen. Alles andere geht an
/// den Speicher im Arbeitsspeicher.
///
/// - `loadGate`: vor dem Lesen des PIN-Datensatzes.
/// - `afterPINReadGate`: **nach** dem Lesen des PIN-Datensatzes (beim Lesen des Zählers, das in
///   `readAll` direkt folgt) — hält ein Laden fest, das die PIN schon gelesen hat (B-922).
/// - `listLoadGate`: vor dem Lesen der Liste.
/// - `saveGate` / `listSaveGate`: vor dem Schreiben von PIN bzw. Liste.
final class PausingParentalControlStore: ParentalControlStoring, @unchecked Sendable {
    let base = InMemoryParentalControlStore()
    let loadGate = PauseGate()
    let afterPINReadGate = PauseGate()
    let listLoadGate = PauseGate()
    let saveGate = PauseGate()
    let listSaveGate = PauseGate()
    private let lock = NSLock()
    private var listSaves = 0
    private var pinSaveFailure: ParentalControlStoreError?

    /// Wie oft `saveLockList` aufgerufen wurde (auch gescheiterte Aufrufe).
    var lockListSaveCount: Int { lock.withLock { listSaves } }
    /// Nur `savePINRecord` wirft (jedes Mal, bis `nil`) — das Listenschreiben davor gelingt.
    func failPINSaves(with error: ParentalControlStoreError?) { lock.withLock { pinSaveFailure = error } }

    func loadPINRecord() -> ParentalStoreRead<PINRecord> { loadGate.pauseIfArmed(); return base.loadPINRecord() }
    func savePINRecord(_ record: PINRecord) throws {
        saveGate.pauseIfArmed()
        if let failure = lock.withLock({ pinSaveFailure }) { throw failure }
        try base.savePINRecord(record)
    }
    func deletePINRecord() throws { try base.deletePINRecord() }
    func loadAttemptState() -> ParentalStoreRead<PINAttemptState> {
        afterPINReadGate.pauseIfArmed()
        return base.loadAttemptState()
    }
    func saveAttemptState(_ state: PINAttemptState) throws { try base.saveAttemptState(state) }
    func clearAttemptState() throws { try base.clearAttemptState() }
    func loadLockList() -> ParentalLockListRead { listLoadGate.pauseIfArmed(); return base.loadLockList() }
    func saveLockList(_ list: ContentLockList) throws {
        lock.withLock { listSaves += 1 }
        listSaveGate.pauseIfArmed()
        try base.saveLockList(list)
    }
}

/// Gerätebesitzer-Double, dessen Gerätecode-Abfrage und Prüfung sich anhalten lassen.
final class PausableAuthenticator: DeviceOwnerAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var passcodeContinuation: CheckedContinuation<Void, Never>?
    private var authContinuation: CheckedContinuation<Void, Never>?
    private var pausePasscode = false
    private var pauseAuth = false

    func pausePasscodeCheck() { lock.withLock { pausePasscode = true } }
    func pauseAuthentication() { lock.withLock { pauseAuth = true } }

    var isPasscodeCheckPending: Bool { lock.withLock { passcodeContinuation != nil } }
    var isAuthenticationPending: Bool { lock.withLock { authContinuation != nil } }

    func releasePasscodeCheck() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { passcodeContinuation = nil }
            return passcodeContinuation
        }
        continuation?.resume()
    }

    func releaseAuthentication() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { authContinuation = nil }
            return authContinuation
        }
        continuation?.resume()
    }

    func isDevicePasscodeSet() async -> Bool {
        let shouldPause = lock.withLock { () -> Bool in
            defer { pausePasscode = false }
            return pausePasscode
        }
        if shouldPause {
            await withCheckedContinuation { continuation in
                lock.withLock { passcodeContinuation = continuation }
            }
        }
        return true
    }

    func authenticate(reason: String) async -> DeviceOwnerAuthenticationResult {
        let shouldPause = lock.withLock { () -> Bool in
            defer { pauseAuth = false }
            return pauseAuth
        }
        if shouldPause {
            await withCheckedContinuation { continuation in
                lock.withLock { authContinuation = continuation }
            }
        }
        return .succeeded
    }

    /// Biometrie läuft über denselben Halt wie `authenticate` (`pauseAuthentication`).
    func availableBiometry() async -> DeviceBiometryKind { .faceID }

    func authenticateWithBiometrics(reason: String, fallbackTitle: String) async -> DeviceOwnerAuthenticationResult {
        await authenticate(reason: reason)
    }
}
