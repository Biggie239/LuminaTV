import CryptoKit
import Foundation
import IPTVModels
import IPTVPresence

/// Ergebnis des LAN-ausgelösten Schlüsselnachholens.
public enum LocalKeyRefetchOutcome: Sendable, Equatable {
    /// Nicht nachgeholt: Frist von 60 s, keine Sitzung oder kein abgeglichener Schlüssel.
    case skipped
    /// Der Server wurde gefragt (der Schlüssel kann sich geändert haben oder nicht).
    case completed
}

/// Ereignisse, die den Link im lokalen Netz an- oder abschalten (B-860 PR 3b).
public enum PresenceLifecycleEvent: Sendable, Equatable {
    /// Der Schlüssel ist abgeglichen: Lesen, Schreiben und das lokale Netz dürfen laufen.
    case keyReady
    /// Eine Laufbedingung fiel weg (iCloud-Abgleich aus, Reset-Sperre): Alles Lokale muss enden.
    case halted
    /// Der Halt wurde aufgehoben (die Bedingungen gelten wieder, ein Anlass hat den Dienst fortgesetzt). Der Schlüssel
    /// bleibt dabei erhalten — es kommt **kein** erneutes `keyReady`.
    case resumed
}

/// Die Naht zum lokalen Netz (B-860 PR 3b, ADR 0008): Das Center bleibt die einzige Stelle, die Schlüssel,
/// Revisionszähler und Peer-Tabelle besitzt; der Link (`IPTVPresenceLocal`) bekommt nur diese schmale,
/// CloudKit-freie Oberfläche. Der Komponist (`PresenceService`) verdrahtet beides.
extension PresenceCenter {

    /// Der aktuelle Schlüssel, wenn die Sitzung ihn gegen den Server abgeglichen hat.
    public func currentKey() -> SymmetricKey? {
        guard let current = session, current.keyReady, !current.halted else { return nil }
        return current.localKey?.key
    }

    /// Die Kennung dieses Geräts in der laufenden Sitzung.
    public func ownDeviceID() -> PresenceDeviceID? {
        session?.deviceID
    }

    /// Kennt die Zone ein anderes registriertes Gerät? Wahr, sobald ein Abruf einen fremden Record geliefert
    /// hat (auch einen erloschenen) oder die Tabelle einen gültigen Peer hält. Ohne zweites Gerät fragt die App
    /// nie nach „Lokales Netzwerk“ (Einzelgeräte-Nutzer).
    public func knowsOtherDevices() -> Bool {
        guard let current = session else { return false }
        return current.sawForeignRecord || !current.peers.activePeers(now: clock()).isEmpty
    }

    /// Meldet dieses Gerät gerade einen eigenen Download auf `account`? (Antwort auf eine `yieldRequest`: Der
    /// Anspruch verschwindet, sobald der Koordinator den Transfer pausiert hat.)
    public func isOwnDownloading(account: String) -> Bool {
        ownDownload?.accounts.contains(account) == true
    }

    /// Die eigene Präsenz für das lokale Netz — **über denselben Revisionszähler** wie die Cloud-Schreibungen:
    /// Die Revision wird vergeben und vor der Weitergabe persistiert (ein Absturz darf keine Nummer
    /// wiederverwenden). Mit getrennten Zählern ordnete `PeerTable` LAN- und Cloud-Meldungen desselben
    /// Geräts falsch. `nil` ohne abgeglichenen Schlüssel oder bei gesperrten Bedingungen.
    public func makeLocalPresencePayload() -> PresencePayload? {
        guard let current = session, current.keyReady, !current.halted else { return nil }
        guard conditionsHold() else {
            haltForCondition()
            return nil
        }
        let revision = PresenceRevisionClock.next(after: current.lastRevision, now: clock())
        // Die Sperre unmittelbar vor dem Schlüsselbund-Schreiben, ohne `await` dazwischen.
        guard ResetGate.refuse() == nil else {
            haltForCondition()
            return nil
        }
        do {
            try identity.saveRevision(revision)
        } catch {
            presenceLogger.error("Präsenz: Revision konnte nicht gespeichert werden")
            return nil
        }
        session?.lastRevision = revision
        return PresencePayload(
            deviceID: current.deviceID, deviceName: current.deviceName, activity: currentActivity, revision: revision
        )
    }

    /// Trägt eine über das lokale Netz empfangene, bereits verifizierte Präsenz ein. Der Verfall zählt ab
    /// `receivedAt` (unsere Uhr, nie die des Absenders). Veröffentlicht nur bei einer Änderung.
    @discardableResult
    public func ingestLocal(_ payload: PresencePayload, receivedAt: Date) -> Bool {
        guard session?.halted == false else { return false }
        let changed = session?.peers.upsert(payload, source: .local(receivedAt: receivedAt)) ?? false
        if changed { publishSnapshot() }
        return changed
    }

    /// `yieldRequest` eines Geräts als provisorische Fremdwiedergabe (60 s): Die bestehenden Wege
    /// (Koordinator pausiert, Player weicht über 2c) laufen unverändert. Die echte Präsenz des Absenders
    /// ersetzt den Platzhalter. `false` für ein unbekanntes Gerät.
    @discardableResult
    public func ingestProvisionalPlayback(from deviceID: PresenceDeviceID, account: String, receivedAt: Date) -> Bool {
        guard session?.halted == false else { return false }
        let changed = session?.peers.upsertProvisionalPlayback(
            deviceID: deviceID, account: account, receivedAt: receivedAt
        ) ?? false
        if changed { publishSnapshot() }
        return changed
    }

    /// Hook bei Schlüsselwechsel (`adopt`/`createKey`): Der Link schließt dann alle Verbindungen. Läuft
    /// synchron im Actor; der Handler darf nur anstoßen, nicht warten.
    public func setKeyChangeHandler(_ handler: (@Sendable () -> Void)?) {
        keyChangeHandler = handler
    }

    /// Hook für `keyReady` und `halted`. Läuft synchron im Actor; der Handler darf nur anstoßen.
    public func setLifecycleHandler(_ handler: (@Sendable (PresenceLifecycleEvent) -> Void)?) {
        lifecycleHandler = handler
    }

    /// Ein Gerät im lokalen Netz benutzt eine fremde `keyID`: den Serverschlüssel nachholen, **höchstens
    /// einmal je 60 s** aus diesem Anlass — eine fremde Installation im WLAN darf uns nicht gegen CloudKit
    /// hämmern. Es wird nur geholt und ggf. übernommen, nie ein Schlüssel angelegt (`createNew` bleibt dem
    /// Abrufzyklus vorbehalten).
    public func refetchKeyAfterLocalMismatch() async -> LocalKeyRefetchOutcome {
        guard let current = session, current.keyReady, !current.halted, conditionsHold() else { return .skipped }
        let now = clock()
        if let last = lastLocalKeyRefetch, now >= last, now.timeIntervalSince(last) < Self.localRefetchInterval {
            return .skipped
        }
        lastLocalKeyRefetch = now
        let epoch = current.epoch
        let lookup = await lookUpServerKey(epoch: epoch)
        guard isCurrent(epoch) else { return .skipped }
        // Nur ein gelesener Serverschlüssel zählt als „nachgeholt“; ein nicht erreichbarer Server (oder eine
        // fehlende Zone) heißt `.skipped`, damit der Link daraus keinen Schluss „bleibt fremd“ zieht.
        guard case .record(let record) = lookup else { return .skipped }
        if record.keyID != session?.localKey?.keyID, adopt(record).ready {
            rewriteOwnPresenceAfterKeyChange()
        }
        return .completed
    }

    static var localRefetchInterval: TimeInterval { 60 }
}
