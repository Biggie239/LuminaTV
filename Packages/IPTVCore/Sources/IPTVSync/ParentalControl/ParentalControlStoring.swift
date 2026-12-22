import Foundation
import Synchronization

/// Ergebnis eines Lesezugriffs auf den Jugendschutz-Speicher (B-876).
///
/// **Drei Zustände, nie zwei.** „Nicht gefunden" und „nicht lesbar" sind verschiedene Aussagen:
/// Wer einen unlesbaren Schlüsselbund als „keine PIN" liest, öffnet damit alle Inhalte.
/// Aufrufer behandeln `.unreadable` deshalb fail-closed (PIN gilt als gesetzt, Inhalte bleiben
/// gesperrt, Wiederholen anbieten).
public enum ParentalStoreRead<Value: Sendable & Equatable>: Sendable, Equatable {
    case found(Value)
    case notFound
    /// Der Schlüsselbund antwortet nicht eindeutig (Fehlerstatus) oder der Inhalt ist beschädigt.
    case unreadable
}

/// Lesezugriff auf die Sperrliste. Eigener Typ, weil „von einem neueren Build geschrieben"
/// ein vierter Zustand ist, den der Schreibweg kennen muss (`ContentLockList.DecodeResult`).
public enum ParentalLockListRead: Sendable, Equatable {
    case found(ContentLockList)
    case notFound
    /// Von einem neueren Build geschrieben — nie überschreiben, bis ein Erwachsener entsperrt.
    case unknownVersion(Int)
    case unreadable
}

/// Fehlversuchszähler und Zeitpunkt des letzten Fehlversuchs — die Eingabe von `PINAttemptPolicy`.
public struct PINAttemptState: Codable, Sendable, Equatable {
    public var failedAttempts: Int
    public var lastFailure: Date?

    public init(failedAttempts: Int, lastFailure: Date?) {
        self.failedAttempts = failedAttempts
        self.lastFailure = lastFailure
    }
}

public enum ParentalControlStoreError: Error, Equatable {
    /// Schlüsselbund-Fehler mit `OSStatus`. Enthält nie PIN oder Prüfwert.
    case keychain(status: Int32)
    case encodingFailed
    /// Der gespeicherte Stand stammt von einem neueren Build; ein Überschreiben würde Daten vernichten.
    case refusedToOverwrite
}

/// Gerätelokaler Speicher für PIN-Datensatz, Fehlversuchszähler und Sperrliste (B-876, ADR 0010).
///
/// PIN und Liste teilen Ort und Lebensdauer (Invariante aus Plan Abschnitt 3). Keine
/// synchronisierte Ablage, kein UserDefaults, kein SwiftData.
public protocol ParentalControlStoring: Sendable {
    func loadPINRecord() -> ParentalStoreRead<PINRecord>
    func savePINRecord(_ record: PINRecord) throws
    /// Entfernt den PIN-Datensatz („PIN entfernen"). Ein fehlender Eintrag ist Erfolg. Die
    /// Sperrliste bleibt stehen.
    func deletePINRecord() throws

    func loadAttemptState() -> ParentalStoreRead<PINAttemptState>
    func saveAttemptState(_ state: PINAttemptState) throws
    /// Setzt den Zähler zurück (nach richtiger PIN). Ein fehlender Eintrag ist Erfolg.
    func clearAttemptState() throws

    func loadLockList() -> ParentalLockListRead
    /// Wirft `.refusedToOverwrite`, wenn dort eine unbekannte Fassung steht, und einen
    /// Schlüsselbund-Fehler, wenn der Stand nicht eindeutig gelesen werden konnte. Beschädigter
    /// Inhalt darf dagegen neu aufgebaut werden.
    func saveLockList(_ list: ContentLockList) throws
}

/// Speicher im Arbeitsspeicher — für Tests und Vorschauen. Kann einzelne Einträge als
/// „unlesbar" oder „unbekannte Fassung" ausgeben, um die Fail-closed-Zweige der Aufrufer zu prüfen.
public final class InMemoryParentalControlStore: ParentalControlStoring, Sendable {
    private struct State {
        var pin: ParentalStoreRead<PINRecord> = .notFound
        var attempts: ParentalStoreRead<PINAttemptState> = .notFound
        var lockList: ParentalLockListRead = .notFound
        var failNextWrite: ParentalControlStoreError?
        var failClearAttemptState: ParentalControlStoreError?
    }

    private let state = Mutex(State())

    public init() {}

    // MARK: - Testhaken

    public func setPINRead(_ value: ParentalStoreRead<PINRecord>) { state.withLock { $0.pin = value } }
    public func setAttemptRead(_ value: ParentalStoreRead<PINAttemptState>) {
        state.withLock { $0.attempts = value }
    }
    public func setLockListRead(_ value: ParentalLockListRead) { state.withLock { $0.lockList = value } }
    /// Der nächste Schreibzugriff wirft diesen Fehler.
    public func failNextWrite(with error: ParentalControlStoreError) {
        state.withLock { $0.failNextWrite = error }
    }

    /// Nur `clearAttemptState` wirft (jedes Mal, bis `nil`) — für Teilfehler zwischen zwei Schreibvorgängen.
    public func failClearAttemptState(with error: ParentalControlStoreError?) {
        state.withLock { $0.failClearAttemptState = error }
    }

    private func takeInjectedFailure() throws {
        let failure = state.withLock { state -> ParentalControlStoreError? in
            defer { state.failNextWrite = nil }
            return state.failNextWrite
        }
        if let failure { throw failure }
    }

    // MARK: - ParentalControlStoring

    public func loadPINRecord() -> ParentalStoreRead<PINRecord> { state.withLock { $0.pin } }

    public func savePINRecord(_ record: PINRecord) throws {
        try takeInjectedFailure()
        state.withLock { $0.pin = .found(record) }
    }

    public func deletePINRecord() throws {
        try takeInjectedFailure()
        state.withLock { $0.pin = .notFound }
    }

    public func loadAttemptState() -> ParentalStoreRead<PINAttemptState> { state.withLock { $0.attempts } }

    public func saveAttemptState(_ value: PINAttemptState) throws {
        try takeInjectedFailure()
        state.withLock { $0.attempts = .found(value) }
    }

    public func clearAttemptState() throws {
        if let failure = state.withLock({ $0.failClearAttemptState }) { throw failure }
        try takeInjectedFailure()
        state.withLock { $0.attempts = .notFound }
    }

    public func loadLockList() -> ParentalLockListRead { state.withLock { $0.lockList } }

    public func saveLockList(_ list: ContentLockList) throws {
        try takeInjectedFailure()
        try state.withLock { state in
            switch state.lockList {
            case .unknownVersion: throw ParentalControlStoreError.refusedToOverwrite
            // `.unreadable` heißt hier „Inhalt beschädigt" (darf neu aufgebaut werden, wie bei
            // `ContentLockList.DecodeResult`); ein Schlüsselbund-Fehler wird als Wurf modelliert.
            case .found, .notFound, .unreadable: state.lockList = .found(list)
            }
        }
    }
}
