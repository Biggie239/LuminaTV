import Foundation

/// Ausgang eines nebenwirkungsfreien Lesens (`CredentialStoring.peek`): vorhanden, **bestätigt
/// abwesend** oder nicht lesbar (vorübergehend oder dauerhaft). Wer entscheidet, ob er etwas
/// überschreibt oder löscht, darf „nicht lesbar" nie als „abwesend" behandeln.
public enum CredentialPeek: Sendable, Equatable {
    case present(Data)
    case absent
    case unreadable
}

/// Ausgang einer **beweisbaren** Löschung (`CredentialStoring.removeReporting`): nur `removed` heißt, dass
/// sich der Zustand geändert hat. `notFound` ist ein Nicht-Ereignis (nie da) und darf nie als
/// verbindlicher Beginn eines Auftrags zählen (Plan 9b, Zeile 24).
public enum CredentialRemoval: Sendable, Equatable {
    case removed
    case notFound
    case failed
}

/// Abstraktion über die Secret-Ablage (Keychain in Produktion, In-Memory in Tests).
/// `Source.credentialRef` verweist auf einen Eintrag hier — das Secret selbst landet
/// niemals im SwiftData-Model.
public protocol CredentialStoring: Sendable {
    func save(credentialRef: UUID, secret: Data) throws
    func load(credentialRef: UUID) throws -> Data
    func delete(credentialRef: UUID)
    /// **Nebenwirkungsfrei** (B-906 PR A, Plan 9b): kein Schreiben. Unterscheidet „fehlt" von
    /// „nicht lesbar"; wer vor der Freigabe oder zur Rücknahme lesen muss, nutzt dies. (`load` schreibt
    /// seit B-947 ebenfalls nie, wirft aber beide Fälle als Fehler.)
    func peek(credentialRef: UUID) -> CredentialPeek
    /// Löscht und **meldet, ob der Eintrag danach weg ist** (`true`: gelöscht oder nie da).
    func remove(credentialRef: UUID) -> Bool
    /// Wie `remove`, trennt aber „wirklich gelöscht" von „war nicht da" und „gescheitert".
    func removeReporting(credentialRef: UUID) -> CredentialRemoval
}

extension CredentialStoring {
    /// Standard für Speicher ohne Lesenebenwirkung: bestätigt „nicht gefunden" ist abwesend, jeder
    /// andere Fehler ist nicht lesbar.
    public func peek(credentialRef: UUID) -> CredentialPeek {
        do {
            return .present(try load(credentialRef: credentialRef))
        } catch KeychainCredentialStoreError.notFound {
            return .absent
        } catch {
            return .unreadable
        }
    }

    public func remove(credentialRef: UUID) -> Bool {
        delete(credentialRef: credentialRef)
        return true
    }

    /// Standard über `peek`: nur ein bestätigt vorhandener (oder unlesbarer, also vermutlich vorhandener)
    /// Eintrag zählt nach dem Löschen als `removed`; ein bestätigt abwesender als `notFound`.
    public func removeReporting(credentialRef: UUID) -> CredentialRemoval {
        let existed: Bool
        switch peek(credentialRef: credentialRef) {
        case .absent: existed = false
        case .present, .unreadable: existed = true
        }
        guard remove(credentialRef: credentialRef) else { return .failed }
        return existed ? .removed : .notFound
    }
}
