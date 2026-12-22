import CryptoKit
import Foundation
import IPTVModels
import IPTVPresence

/// Schlüsselabgleich (B-860, Entwurf 3): **Der Server gewinnt.** Auf dem Server liegt höchstens ein
/// `PresenceKey` (fester Name, `ifServerRecordUnchanged`); ein Gerät lädt nie einen lokalen Schlüssel
/// hoch, und wer eine Abweichung sieht, konvergiert zum Server.
extension PresenceCenter {

    enum ServerKeyLookup {
        case record(PresenceKeyRecord)
        case absent
        case unavailable
    }

    /// Ergebnis des Abgleichs. `changed`: Der lokale Schlüssel wurde ersetzt oder neu angelegt.
    struct KeySyncResult {
        let ready: Bool
        let changed: Bool
    }

    /// Liest den Serverschlüssel. Fehlt die Zone, wird sie angelegt und der Schlüssel gilt als
    /// abwesend (Cloud-Reset eines anderen Geräts).
    ///
    /// **Die Epoche wird nach jedem suspendierenden Aufruf geprüft, im Erfolgs- wie im Fehlerpfad,
    /// bevor ein neuer Seiteneffekt folgt:** Ein verspätetes `zoneNotFound` aus einer beendeten Sitzung
    /// darf keine Zone mehr anlegen. Überholte Arbeit liefert `.unavailable` ohne jede Wirkung; die
    /// Aufrufer prüfen die Epoche ohnehin als Nächstes.
    func lookUpServerKey(epoch: UInt64) async -> ServerKeyLookup {
        do {
            let record = try await client.fetchKey()
            guard isCurrent(epoch) else { return .unavailable }
            if let record { return record.isWellFormed ? .record(record) : .unavailable }
            return .absent
        } catch {
            guard isCurrent(epoch) else { return .unavailable }
            guard case PresenceCloudError.zoneNotFound = error else {
                logCloudError(error, during: "fetchKey")
                return .unavailable
            }
            guard ResetGate.refuse() == nil else { return .unavailable }
            do {
                try await client.ensureZone()
            } catch {
                guard isCurrent(epoch) else { return .unavailable }
                logCloudError(error, during: "ensureZone")
                return .unavailable
            }
            return isCurrent(epoch) ? .absent : .unavailable
        }
    }

    /// Gleicht den lokalen Schlüssel gegen den Server ab (einmal je Sitzung und nach Zonen-Recovery).
    func ensureKey(epoch: UInt64) async -> KeySyncResult {
        let localID = session?.localKey?.keyID
        let lookup = await lookUpServerKey(epoch: epoch)
        guard isCurrent(epoch) else { return KeySyncResult(ready: false, changed: false) }
        let decision: PresenceKeyDecision
        switch lookup {
        case .record(let record):
            decision = PresenceKeyPolicy.decide(localKeyID: localID, server: .present(keyID: record.keyID))
        case .absent:
            decision = PresenceKeyPolicy.decide(localKeyID: localID, server: .absent)
        case .unavailable:
            decision = PresenceKeyPolicy.decide(localKeyID: localID, server: .unavailable)
        }
        switch decision {
        case .keepLocal:
            return markKeyReady(changed: false)
        case .adoptServer:
            guard case .record(let record) = lookup else { return KeySyncResult(ready: false, changed: false) }
            return adopt(record)
        case .createNew:
            return await createKey(epoch: epoch, localKeyID: localID)
        case .unavailable:
            // Verhalten wie nach B-859: kein Schlüssel, nichts lesen, nichts schreiben; der nächste
            // Anlass versucht es erneut.
            session?.keyReady = false
            return KeySyncResult(ready: false, changed: false)
        }
    }

    private func createKey(epoch: UInt64, localKeyID: String?) async -> KeySyncResult {
        let fresh = randomKey()
        let record = PresenceKeyRecord(keyData: fresh.withUnsafeBytes { Data($0) })
        guard ResetGate.refuse() == nil else { return KeySyncResult(ready: false, changed: false) }
        let outcome: PresenceKeySaveOutcome
        do {
            outcome = try await client.saveKeyIfAbsent(record)
        } catch {
            // Ein verspäteter Fehler der alten Sitzung darf die neue nicht beenden.
            guard isCurrent(epoch) else { return KeySyncResult(ready: false, changed: false) }
            logCloudError(error, during: "saveKey")
            if case PresenceCloudError.notAuthenticated = error { stopSession() }
            return KeySyncResult(ready: false, changed: false)
        }
        guard isCurrent(epoch) else { return KeySyncResult(ready: false, changed: false) }
        switch outcome {
        case .saved:
            return adopt(record)
        case .serverHas(let serverRecord):
            guard serverRecord.isWellFormed else { return KeySyncResult(ready: false, changed: false) }
            // Der Verlierer eines gleichzeitigen Anlegens übernimmt den Serverschlüssel.
            switch PresenceKeyPolicy.resolveSaveConflict(localKeyID: localKeyID, serverKeyID: serverRecord.keyID) {
            case .keepLocal: return markKeyReady(changed: false)
            default: return adopt(serverRecord)
            }
        }
    }

    /// Übernimmt einen Schlüssel lokal. Schlägt das Speichern fehl, bleibt der Dienst ohne Schlüssel
    /// (ein nur im Speicher gehaltener Schlüssel überstünde keinen Neustart und erzeugte Rennen).
    func adopt(_ record: PresenceKeyRecord) -> KeySyncResult {
        guard let active = ActiveKey(data: record.keyData) else { return KeySyncResult(ready: false, changed: false) }
        guard ResetGate.refuse() == nil else { return KeySyncResult(ready: false, changed: false) }
        do {
            try identity.saveKey(record.keyData)
        } catch {
            presenceLogger.error("Präsenz: Schlüssel konnte nicht gespeichert werden")
            return KeySyncResult(ready: false, changed: false)
        }
        session?.localKey = active
        return markKeyReady(changed: true)
    }

    private func markKeyReady(changed: Bool) -> KeySyncResult {
        guard session?.localKey != nil else { return KeySyncResult(ready: false, changed: false) }
        let wasReady = session?.keyReady == true
        session?.keyReady = true
        if !wasReady { lifecycleHandler?(.keyReady) }
        if changed {
            // Nach **jedem** Schlüsselwechsel zählt der zuletzt geschriebene Stand nicht mehr: Die
            // anderen könnten uns sonst nicht lesen.
            session?.lastWritten = nil
            // Das lokale Netz verschlüsselt mit demselben Schlüssel: offene Verbindungen sind jetzt veraltet.
            keyChangeHandler?()
        }
        return KeySyncResult(ready: true, changed: changed)
    }

    /// Nach einem Schlüsselwechsel die eigene Präsenz sofort neu versiegelt schreiben — aber nur,
    /// wenn es etwas zu berichten gibt (nicht-idle oder in dieser Sitzung schon geschrieben). Die
    /// Registrierung eines noch nie aufgetretenen Geräts regelt `registerIfNeeded`.
    func rewriteOwnPresenceAfterKeyChange() {
        guard let current = session else { return }
        guard !currentActivity.isIdle || current.hasWritten else { return }
        requestWrite(force: true)
    }
}
