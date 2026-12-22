import Foundation
import IPTVPresence

/// Was ein anderes Gerät auf einem Konto tut — flach, eine Zeile je Konto und Tätigkeit.
public enum PresenceOccupantKind: Sendable, Hashable {
    case playback
    case download
}

/// Eine fremde Beanspruchung eines Anbieter-Kontos. Die App kopiert sie 1:1 in die Port-Typen des
/// Download-Koordinators (`IPTVDownloads` kennt dieses Modul nicht).
public struct PresenceOccupant: Sendable, Equatable {
    /// Konto-Abdruck.
    public let account: String
    public let kind: PresenceOccupantKind
    /// Textform der Gerätekennung.
    public let deviceID: String
    public let deviceName: String
    /// Gerätezeit des Absenders, **je Tätigkeit** (Wiedergabe und Download haben eigene Starts).
    public let startedAt: Date
    /// Ende der Gültigkeit in der Wanduhr (Serverzeit der letzten Änderung + 5 min).
    public let expiresAt: Date

    public init(
        account: String, kind: PresenceOccupantKind, deviceID: String, deviceName: String,
        startedAt: Date, expiresAt: Date
    ) {
        self.account = account
        self.kind = kind
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.startedAt = startedAt
        self.expiresAt = expiresAt
    }
}

/// Die vollständige Fremdbelegung zu einem Zeitpunkt; sie **ersetzt** die vorige ganz.
public struct PresenceOccupancySnapshot: Sendable, Equatable {
    public let ownDeviceID: String
    public let occupants: [PresenceOccupant]
    /// Wanduhr beim Bauen der Aufnahme (Bezug für `expiresAt`).
    public let observedAt: Date
    /// Streng wachsend je Prozess.
    public let revision: UInt64

    public init(ownDeviceID: String, occupants: [PresenceOccupant], observedAt: Date, revision: UInt64) {
        self.ownDeviceID = ownDeviceID
        self.occupants = occupants
        self.observedAt = observedAt
        self.revision = revision
    }
}

enum PresenceOccupancyFlattening {
    /// Flacht die gültigen Peers ab: Jede Beanspruchung (Wiedergabe, Download) wird je Konto zu einem
    /// Eintrag mit **eigener** Startzeit. Reihenfolge stabil (Gerät, Art, Konto).
    static func occupants(from peers: [PeerEntry]) -> [PresenceOccupant] {
        var result: [PresenceOccupant] = []
        for entry in peers {
            let payload = entry.payload
            let claims: [(PresenceOccupantKind, PresenceClaim)] = [
                payload.activity.playback.map { (.playback, $0) },
                payload.activity.download.map { (.download, $0) }
            ].compactMap { $0 }
            for (kind, claim) in claims {
                for (account, startedAt) in claim.startedAtByAccount.sorted(by: { $0.key < $1.key }) {
                    result.append(PresenceOccupant(
                        account: account, kind: kind, deviceID: payload.deviceID.description,
                        deviceName: payload.deviceName, startedAt: startedAt,
                        expiresAt: entry.expiresAt
                    ))
                }
            }
        }
        return result
    }
}

extension PresenceOccupancySnapshot {
    /// Die fremde Wiedergabe, der **unsere** Wiedergabe auf `account` weichen muss (B-860 PR 2c) —
    /// oder `nil`.
    ///
    /// Zählt nur eine **gültige** (`expiresAt > now`) **Wiedergabe** (kein Download) **desselben
    /// Kontos** eines **anderen** Geräts, die nach `PresencePrecedence` Vorfahrt hat. Eine
    /// Gerätekennung, die sich nicht als Kennung lesen lässt, verdrängt nie: Ein Eintrag, den wir
    /// nicht einordnen können, ist kein Grund, einen laufenden Film zu beenden. Bei mehreren
    /// Treffern gilt der späteste Start (bei gleichem Start die größere Kennung), damit die Anzeige
    /// den tatsächlichen Verdränger nennt.
    public func overridingPlayback(
        account: String, ownStart: Date, ownDeviceID: PresenceDeviceID, now: Date
    ) -> PresenceOccupant? {
        var winner: (occupant: PresenceOccupant, id: PresenceDeviceID)?
        for occupant in occupants where occupant.kind == .playback
            && occupant.account == account && occupant.expiresAt > now {
            guard let foreignID = UUID(uuidString: occupant.deviceID).map({ PresenceDeviceID($0) }),
                  foreignID != ownDeviceID,
                  PresencePrecedence.shouldYield(
                      ownStart: ownStart, ownID: ownDeviceID,
                      foreignStart: occupant.startedAt, foreignID: foreignID
                  ) else { continue }
            if let current = winner,
               !PresencePrecedence.shouldYield(
                   ownStart: current.occupant.startedAt, ownID: current.id,
                   foreignStart: occupant.startedAt, foreignID: foreignID
               ) { continue }
            winner = (occupant, foreignID)
        }
        return winner?.occupant
    }
}

extension PresenceOccupancySnapshot {
    /// Die fremde Belegung von `account`, die ein **neuer Start** auf diesem Gerät stören würde
    /// (B-860 PR 3a) — oder `nil`. Grundlage des Hinweises vor dem Start.
    ///
    /// Zählt nur **gültige** (`expiresAt > now`) Einträge **anderer** Geräte desselben Kontos. Eine
    /// Gerätekennung, die sich nicht als Kennung lesen lässt, zählt nicht (wie in `overridingPlayback`:
    /// Ein Eintrag, den wir nicht einordnen können, ist kein Grund, eine Rückfrage zu stellen). Eine
    /// fremde **Wiedergabe** hat Vorrang vor einem Download; unter mehreren derselben Art gilt der früheste
    /// Start, bei Gleichstand die kleinere Kennung — dieselbe Ordnung wie der Koordinator für die Anzeige
    /// in der Downloads-Liste (`remoteBlockerName`), damit beide Stellen dasselbe Gerät nennen.
    public func startConflict(
        account: String, ownDeviceID: PresenceDeviceID, now: Date
    ) -> PresenceOccupant? {
        let candidates = occupants.filter { occupant in
            guard occupant.account == account, occupant.expiresAt > now,
                  let foreignID = UUID(uuidString: occupant.deviceID).map({ PresenceDeviceID($0) })
            else { return false }
            return foreignID != ownDeviceID
        }
        return candidates.min { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .playback }
            if lhs.startedAt != rhs.startedAt { return lhs.startedAt < rhs.startedAt }
            return lhs.deviceID < rhs.deviceID
        }
    }
}
