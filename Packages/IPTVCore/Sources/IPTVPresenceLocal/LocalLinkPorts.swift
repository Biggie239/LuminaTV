import CryptoKit
import Foundation
import IPTVPresence

/// Der gemeinsame Schlüssel samt Kennung, wie ihn der Link vom Präsenzdienst bekommt.
public struct LocalLinkKey: Sendable {
    public let key: SymmetricKey
    public let keyID: String

    public init(key: SymmetricKey) {
        self.key = key
        keyID = PresenceKeyID.make(for: key)
    }
}

/// Ergebnis der Bitte an das Center, den Serverschlüssel nachzuholen.
public enum LocalKeyRefetchResult: Sendable, Equatable {
    /// Das Center hat nicht nachgeholt (Frist von 60 s, keine Sitzung, kein Schlüssel).
    case skipped
    /// Das Center hat den Server gefragt; der aktuelle Schlüssel steht danach in `currentKey`.
    case completed
}

/// Ergebnis einer `yieldRequest`-Anfrage an ein anderes Gerät.
public enum LocalYieldOutcome: Sendable, Equatable {
    case granted
    case refused
    case notApplicable
    /// Kein erreichbares Gerät, Frist abgelaufen oder Verbindung gefallen.
    case unreachable
}

/// Alles, was der Link vom Präsenzdienst braucht — als Closures, damit er weder CloudKit noch das
/// Center kennt. Der Komponist (`PresenceService`) verdrahtet sie mit dem `PresenceCenter`.
public struct LocalLinkPorts: Sendable {
    /// Der aktuelle Schlüssel; `nil` ohne abgeglichenen Schlüssel (dann verbindet der Link nicht).
    public var currentKey: @Sendable () async -> LocalLinkKey?
    /// Die eigene Präsenz, **mit dem Revisionszähler des Centers** (sonst ordnet die Tabelle LAN- und
    /// Cloud-Meldungen falsch). `nil` ohne Sitzung.
    public var ownPayload: @Sendable () async -> PresencePayload?
    /// Eine fremde, verifizierte Präsenz; `receivedAt` ist der eigene Empfangszeitpunkt.
    public var ingest: @Sendable (PresencePayload, Date) async -> Void
    /// Ein Gegenüber benutzt eine fremde `keyID`. Das Center holt (höchstens einmal je 60 s) den
    /// Serverschlüssel nach.
    public var keyIDMismatch: @Sendable (String) async -> LocalKeyRefetchResult
    /// Ein Gerät bittet um Vorfahrt auf diesem Konto.
    public var yieldRequested: @Sendable (_ account: String, _ from: PresenceDeviceID) async -> PresenceYieldResult

    public init(
        currentKey: @escaping @Sendable () async -> LocalLinkKey?,
        ownPayload: @escaping @Sendable () async -> PresencePayload?,
        ingest: @escaping @Sendable (PresencePayload, Date) async -> Void,
        keyIDMismatch: @escaping @Sendable (String) async -> LocalKeyRefetchResult = { _ in .skipped },
        yieldRequested: @escaping @Sendable (String, PresenceDeviceID) async -> PresenceYieldResult = { _, _ in
            .notApplicable
        }
    ) {
        self.currentKey = currentKey
        self.ownPayload = ownPayload
        self.ingest = ingest
        self.keyIDMismatch = keyIDMismatch
        self.yieldRequested = yieldRequested
    }
}

/// Fristen des Links. Die Vorgaben sind die Zahlen aus Entwurf Abschnitt 4; Tests setzen eigene.
public struct LocalLinkTiming: Sendable {
    /// Hello der Gegenseite binnen dieser Frist nach Verbindungsbeginn.
    public var helloDeadline: Duration = .seconds(3)
    /// Erster versiegelter Rahmen (`presence`) binnen dieser Frist nach dem Hello der Gegenseite.
    public var firstPresenceDeadline: Duration = .seconds(3)
    /// Leerlauf ohne Rahmen; danach wird geschlossen.
    public var idleTimeout: Duration = .seconds(300)
    /// Antwortfrist einer `yieldRequest`; danach schließt der Absender die Verbindung.
    public var yieldDeadline: Duration = .seconds(3)
    /// Mindestabstand zweier Verbindungsversuche zu demselben Dienstnamen.
    public var connectInterval: Duration = .seconds(10)
    /// Mindestabstand zweier Meldungen „fremde keyID“ an das Center.
    public var mismatchReportInterval: TimeInterval = 60
    /// Erneuerung der eigenen Präsenz (lokale Einträge verfallen nach Empfang + 300 s).
    public var renewalInterval: Duration = .seconds(120)

    public init() {}

    public static let standard = LocalLinkTiming()
}

/// Deckel der Verbindungen.
public enum LocalLinkLimits {
    public static let maxConnections = 8
    public static let maxUnauthenticated = 4
    public static let maxPerPeer = 2
    /// Größe des Hello im Klartext: Der Absender bleibt darunter, der Empfänger lehnt mehr als 1 KiB ab.
    public static let maxHelloLength = 1024
}

public enum LocalLinkProtocol {
    /// Bonjour-Diensttyp (B-860 PR 3b).
    public static let bonjourServiceType = "_luminatvsync._tcp"
}

/// Momentaufnahme für Tests und Diagnose — nur Zähler, nie Namen, Schlüssel oder Kennungen.
public struct LocalLinkDiagnostics: Sendable, Equatable {
    public var connections = 0
    public var unauthenticated = 0
    public var authenticated = 0
    public var ownServices = 0
    public var foreignServices = 0
    public var pendingYields = 0
    public var browserDenied = false
}
