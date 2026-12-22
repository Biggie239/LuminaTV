import Foundation

/// Zustand des gemeinsamen Schlüssels auf dem Server, ohne CloudKit-Typen.
public enum PresenceServerKeyState: Equatable, Sendable {
    /// Der Server hat keinen Schlüssel (Zone neu oder nach Cloud-Reset).
    case absent
    /// Der Server hat einen Schlüssel mit dieser `keyID`.
    case present(keyID: String)
    /// Der Zustand ist unbekannt (Abruf gescheitert, kein Konto, Sync aus).
    case unavailable
}

public enum PresenceKeyDecision: Equatable, Sendable {
    /// Lokalen Schlüssel behalten.
    case keepLocal
    /// Schlüssel vom Server übernehmen und lokal ersetzen.
    case adoptServer
    /// Neuen Schlüssel erzeugen und mit `ifServerRecordUnchanged` speichern.
    case createNew
    /// Nichts tun: Es gibt keinen nutzbaren Schlüssel und keinen Serverstand. Verhalten wie nach B-859.
    case unavailable
}

/// Reine Regeln für den gemeinsamen Schlüssel: **Der Server gewinnt.** Neu erzeugt wird nur, wenn
/// der Server nachweislich keinen hat.
public enum PresenceKeyPolicy {
    public static func decide(localKeyID: String?, server: PresenceServerKeyState) -> PresenceKeyDecision {
        switch server {
        case .present(let serverKeyID):
            localKeyID == serverKeyID ? .keepLocal : .adoptServer
        case .absent:
            // Auch ein vorhandener lokaler Schlüssel wird nicht hochgeladen: Fehlt der Serverstand,
            // wurde die Zone zurückgesetzt, und der lokale Schlüssel stammt aus der alten Zone.
            .createNew
        case .unavailable:
            localKeyID == nil ? .unavailable : .keepLocal
        }
    }

    /// Ein Chiffrat mit fremder `keyID` (oder ohne eigenen Schlüssel) heißt: Serverschlüssel nachholen.
    public static func mustRefetch(sealedKeyID: String, localKeyID: String?) -> Bool {
        sealedKeyID != localKeyID
    }

    /// Nach einem abgewiesenen Speichern (`serverRecordChanged`): Der Server hat inzwischen einen
    /// Schlüssel, und der gilt.
    public static func resolveSaveConflict(localKeyID: String?, serverKeyID: String) -> PresenceKeyDecision {
        localKeyID == serverKeyID ? .keepLocal : .adoptServer
    }
}
