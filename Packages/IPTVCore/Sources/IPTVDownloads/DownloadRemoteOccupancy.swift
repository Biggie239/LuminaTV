import Foundation

// MARK: - Fremdbelegung durch andere eigene Geräte (B-860)
//
// Die Port-Typen der Koordinator-Naht. Eigene Datei neben `DownloadCoordinatorPorts`, weil sie
// zusammen mit `RemoteDownloadPrecedence` das eine Thema „andere Geräte" bilden.

/// Was ein anderes Gerät auf einem Anbieter-Konto tut.
public enum RemoteOccupancyKind: Sendable, Hashable {
    case playback
    case download
}

/// Ein anderes eigenes Gerät, das ein Anbieter-Konto gerade belegt.
///
/// **Ohne Präsenz-Typen:** `IPTVDownloads` kennt weder CloudKit noch `IPTVPresence`. Ein Adapter in
/// der App übersetzt die Peer-Tabelle in diese Werte; der Koordinator rechnet nur mit ihnen.
public struct RemoteAccountOccupant: Sendable, Equatable {
    /// Der Konto-Abdruck (`ConnectionLimit.singleAccount`).
    public let account: String
    public let kind: RemoteOccupancyKind
    /// Textform der Gerätekennung — für den Gleichstand und die Anzeige.
    public let deviceID: String
    public let deviceName: String
    /// Gerätezeit des Absenders; Grundlage des Gleichstands zwischen zwei Downloads.
    public let startedAt: Date
    /// Wanduhr des Absenders. Der Koordinator rechnet sie am Eingang einmal in seine monotone Uhr um.
    public let expiresAt: Date

    public init(
        account: String, kind: RemoteOccupancyKind, deviceID: String, deviceName: String,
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

/// Die vollständige Fremdbelegung zu einem Zeitpunkt. Sie **ersetzt** die vorige ganz — es gibt
/// kein Beginnen/Beenden-Paar, das auseinanderlaufen könnte.
public struct RemoteOccupancySnapshot: Sendable, Equatable {
    public let ownDeviceID: String
    public let occupants: [RemoteAccountOccupant]
    /// Wanduhr des Absenders beim Erzeugen der Aufnahme (Bezug für `expiresAt`).
    public let observedAt: Date
    /// Monoton je Prozess: ordnet Aufnahmen, die vertauscht zugestellt werden.
    public let revision: UInt64

    public init(
        ownDeviceID: String, occupants: [RemoteAccountOccupant], observedAt: Date, revision: UInt64
    ) {
        self.ownDeviceID = ownDeviceID
        self.occupants = occupants
        self.observedAt = observedAt
        self.revision = revision
    }
}

/// Der eigene laufende Transfer, wie ihn der Koordinator nach außen meldet (B-860). Nur gesetzt
/// bei Verbindungsgrenze 1 — sonst gibt es nichts zu koordinieren.
public struct DownloadOwnTransferClaim: Sendable, Equatable {
    public let account: String
    public let attemptID: UUID
    /// Gerätezeit des Starts. **Diesen Wert** veröffentlicht der Publisher, damit beide Seiten den
    /// Gleichstand aus denselben Zahlen rechnen.
    public let startedAt: Date

    public init(account: String, attemptID: UUID, startedAt: Date) {
        self.account = account
        self.attemptID = attemptID
        self.startedAt = startedAt
    }
}

/// **Download gegen Download auf demselben Konto** (B-860): Der frühere bleibt, der spätere weicht.
///
/// Bewusst die **umgekehrte** Richtung zur Wiedergabe-Rangfolge der Präsenz (dort gewinnt die
/// jüngste Nutzerhandlung): Ein Download hat Fortschritt, den der frühere behält. Beide Seiten
/// vergleichen dieselben zwei Zeitstempel; Uhrabweichung macht die Entscheidung nicht
/// widersprüchlich, nur anders als „wirklich zuerst". Eine strenge Totalordnung auf
/// `(Startzeit, Gerätekennung)`, damit nie beide nachgeben oder beide bleiben.
enum RemoteDownloadPrecedence {
    /// `true`: Unser laufender Transfer weicht dem fremden Download.
    static func shouldYield(
        ownStart: Date, ownID: String, foreignStart: Date, foreignID: String
    ) -> Bool {
        if foreignStart != ownStart { return foreignStart < ownStart }
        return foreignID < ownID
    }
}
