import Foundation

/// Woher eine fremde Präsenz stammt. Der Verfall hängt an der Quelle: CloudKit zählt die Serverzeit
/// (keine Uhrabweichung des fremden Geräts, keine Verzögerung beim Abruf), das lokale Netz den
/// eigenen Empfangszeitpunkt.
public enum PeerSource: Hashable, Sendable {
    case cloud(serverModified: Date)
    case local(receivedAt: Date)
    /// Platzhalter aus einer `yieldRequest` (B-860 PR 3b): „Das Gerät spielt jetzt“, bis seine echte Präsenz
    /// (höhere Revision) eintrifft. Gilt nur kurz, damit ein Absturz des Absenders nicht lange sperrt.
    case provisional(receivedAt: Date)

    /// Gültigkeit eines Platzhalters in Sekunden.
    public static let provisionalValidity: TimeInterval = 60

    /// Zeitpunkt, ab dem die Gültigkeit läuft.
    public var referenceDate: Date {
        switch self {
        case .cloud(let date), .local(let date), .provisional(let date): date
        }
    }

    /// Wie lange eine Meldung dieser Quelle gilt.
    public var validity: TimeInterval {
        switch self {
        case .cloud, .local: PresenceProtocol.validity
        case .provisional: Self.provisionalValidity
        }
    }
}

public struct PeerEntry: Hashable, Sendable {
    public var payload: PresencePayload
    public var source: PeerSource

    public var expiresAt: Date { source.referenceDate.addingTimeInterval(source.validity) }

    public func isActive(at now: Date) -> Bool { now < expiresAt }
}

/// Eine fremde Beanspruchung eines Kontos, wie sie die Abfragen liefern.
public struct PeerClaim: Hashable, Sendable {
    public let deviceID: PresenceDeviceID
    public let deviceName: String
    public let startedAt: Date
}

/// Tabelle der fremden Geräte (Wertetyp, keine Nebenläufigkeit). Das eigene Gerät zählt nie.
public struct PeerTable: Sendable {
    public let ownDeviceID: PresenceDeviceID
    public private(set) var entries: [PresenceDeviceID: PeerEntry] = [:]

    public init(ownDeviceID: PresenceDeviceID) {
        self.ownDeviceID = ownDeviceID
    }

    /// Trägt eine Präsenz ein. Eigene Meldungen werden ignoriert.
    ///
    /// **Reihenfolge und Verfall sind getrennte Fragen.** Die Reihenfolge je Gerät bestimmt allein
    /// `payload.revision` (vom Absender fortlaufend vergeben, nur mit sich selbst verglichen): Die neuere ersetzt die
    /// ältere, eine ältere (etwa eine spät zugestellte LAN-Nachricht oder ein veralteter CloudKit-Stand)
    /// wird verworfen, gleich welcher Weg sie brachte und wie die Uhr des Empfängers oder Absenders geht. Bei
    /// gleicher `revision` (derselbe Zustand, zweiter Weg) bleibt der bestehende Eintrag, außer die
    /// neue Meldung läuft später ab; dann ersetzt sie ihn, damit die Gültigkeit nicht verkürzt wird.
    /// Der Verfall selbst richtet sich nur nach `source` (CloudKit: Serverzeit, lokal: Empfang).
    /// Gibt zurück, ob die Tabelle sich änderte.
    @discardableResult
    public mutating func upsert(_ payload: PresencePayload, source: PeerSource) -> Bool {
        guard payload.deviceID != ownDeviceID else { return false }
        let candidate = PeerEntry(payload: payload, source: source)
        if let existing = entries[payload.deviceID] {
            if payload.revision < existing.payload.revision { return false }
            // Ein Platzhalter trägt die Revision des Standes, den er überholt. Ein verspätet zugestellter
            // Stand mit **derselben** Revision (der alte Zustand) darf ihn nicht wieder auslöschen; erst die
            // echte, höhere Revision des Absenders ersetzt ihn.
            if case .provisional = existing.source, payload.revision == existing.payload.revision { return false }
            if payload.revision == existing.payload.revision && candidate.expiresAt <= existing.expiresAt {
                return false
            }
        }
        entries[payload.deviceID] = candidate
        return true
    }

    /// Trägt für ein bekanntes Gerät einen Platzhalter „spielt `account` seit `receivedAt`“ ein (B-860 PR 3b:
    /// `yieldRequest` von diesem Gerät). Name und übrige Tätigkeit stammen aus dem bestehenden Eintrag,
    /// die Revision bleibt dieselbe — so ersetzt jede echte Meldung des Geräts (höhere Revision) den
    /// Platzhalter. Ein unbekanntes Gerät bleibt unbekannt (`false`): Seine Präsenz ging dem Handschlag
    /// voraus, ein Platzhalter ohne Name wäre erfunden.
    @discardableResult
    public mutating func upsertProvisionalPlayback(
        deviceID: PresenceDeviceID, account: String, receivedAt: Date
    ) -> Bool {
        guard deviceID != ownDeviceID, let existing = entries[deviceID] else { return false }
        var payload = existing.payload
        var accounts = payload.activity.playback?.startedAtByAccount ?? [:]
        accounts[account] = receivedAt
        payload.activity.playback = PresenceClaim(startedAtByAccount: accounts)
        entries[deviceID] = PeerEntry(payload: payload, source: .provisional(receivedAt: receivedAt))
        return true
    }

    public mutating func remove(_ deviceID: PresenceDeviceID) {
        entries[deviceID] = nil
    }

    /// Entfernt erloschene Einträge.
    public mutating func prune(now: Date) {
        entries = entries.filter { $0.value.isActive(at: now) }
    }

    /// Gültige fremde Einträge, stabil nach Gerätekennung sortiert.
    public func activePeers(now: Date) -> [PeerEntry] {
        entries.values
            .filter { $0.isActive(at: now) && $0.payload.deviceID != ownDeviceID }
            .sorted { $0.payload.deviceID < $1.payload.deviceID }
    }

    /// Fremde Wiedergaben auf diesem Konto, früheste zuerst.
    public func foreignPlayback(on account: String, now: Date) -> [PeerClaim] {
        claims(on: account, now: now) { $0.playback }
    }

    /// Fremde Downloads auf diesem Konto, früheste zuerst.
    public func foreignDownload(on account: String, now: Date) -> [PeerClaim] {
        claims(on: account, now: now) { $0.download }
    }

    /// Spielt oder lädt ein anderes Gerät auf diesem Konto? Dann muss unser Download warten
    /// (Wiedergabe gegen Download und Download gegen Download).
    public func isAccountBusyByOtherDevice(_ account: String, now: Date) -> Bool {
        !foreignPlayback(on: account, now: now).isEmpty || !foreignDownload(on: account, now: now).isEmpty
    }

    /// Die fremde Wiedergabe, der wir bei eigener Wiedergabe weichen müssen (falls es eine gibt).
    /// Bei mehreren gewinnt die mit der stärksten Vorfahrt, also die späteste.
    public func playbackOverriding(ownStart: Date, on account: String, now: Date) -> PeerClaim? {
        foreignPlayback(on: account, now: now)
            .filter {
                PresencePrecedence.shouldYield(
                    ownStart: ownStart, ownID: ownDeviceID, foreignStart: $0.startedAt, foreignID: $0.deviceID
                )
            }
            .last
    }

    private func claims(
        on account: String,
        now: Date,
        _ select: (PresenceActivity) -> PresenceClaim?
    ) -> [PeerClaim] {
        activePeers(now: now)
            .compactMap { entry -> PeerClaim? in
                guard let claim = select(entry.payload.activity),
                      let startedAt = claim.startedAt(for: account) else { return nil }
                return PeerClaim(
                    deviceID: entry.payload.deviceID, deviceName: entry.payload.deviceName, startedAt: startedAt
                )
            }
            .sorted { ($0.startedAt, $0.deviceID) < ($1.startedAt, $1.deviceID) }
    }
}
