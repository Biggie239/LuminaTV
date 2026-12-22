import Foundation
import SwiftData
import IPTVModels
import IPTVProviders

/// Was lokal über die Verbindungsgrenze einer Quelle bekannt ist (B-859).
public struct StoredConnectionLimit: Sendable, Equatable {
    public let accountDigest: String?
    public let maxConnections: Int?
    /// `nil`: nie gelesen.
    public let checkedAt: Date?

    public init(accountDigest: String?, maxConnections: Int?, checkedAt: Date?) {
        self.accountDigest = accountDigest
        self.maxConnections = maxConnections
        self.checkedAt = checkedAt
    }

    public var limit: ConnectionLimit {
        ConnectionLimit(maxConnections: maxConnections, accountDigest: accountDigest)
    }
}

/// Was der Anbieter über die Laufzeit eines Zugangs sagt (B-892). Kommt aus derselben
/// Anmeldeantwort wie die Verbindungsgrenze. `expiresAt == nil`: unbekannt oder unbefristet.
public struct ProviderSubscription: Sendable, Equatable {
    public let expiresAt: Date?
    public let isTrial: Bool

    public init(expiresAt: Date?, isTrial: Bool) {
        self.expiresAt = expiresAt
        self.isTrial = isTrial
    }

    public init(_ userInfo: XtreamUserInfo) {
        self.init(expiresAt: userInfo.expiresAt, isTrial: userInfo.isTrialAccount)
    }
}

/// Was ein Schreiber über die Serverzeitzone einer Quelle weiß (B-891).
///
/// Drei Zustände statt `String?`, weil „weiß nichts davon" und „Anbieter liefert keine" nicht
/// dasselbe sind: Ein Aufrufer ohne Anmeldeantwort (Download-Prüfung, Wiedergabestart) darf den
/// Wert des Imports nie löschen.
public enum ServerTimeZoneUpdate: Sendable, Equatable {
    /// Dieser Aufrufer kennt die Zeitzone nicht — gespeicherter Wert bleibt.
    case unchanged
    /// Der Anbieter hat eine gültige Kennung geliefert.
    case set(String)
    /// Die Anmeldeantwort lag vor, enthielt aber keine gültige Zeitzone — gespeicherter Wert fällt weg.
    case cleared

    /// Wertet die Zeitzone einer Anmeldeantwort aus: gültig nur, wenn `TimeZone(identifier:)` sie kennt.
    public init(serverInfo: XtreamServerInfo?) {
        let raw = serverInfo?.timezone?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !raw.isEmpty, TimeZone(identifier: raw) != nil {
            self = .set(raw)
        } else {
            self = .cleared
        }
    }
}

/// Lese- und Schreibweg der Verbindungsgrenze auf der geräte-lokalen Meta-Zeile (B-859). Nie über
/// CloudKit, additive Felder, nur Abdruck und Zahl — keine Zugangsdaten (ADR 0002).
extension ChannelCacheRepository {

    // Die drei `stored…`-Leser lesen nur (B-938): ohne Zusammenführen, ohne Löschen, ohne ungespeicherte
    // Änderung am Kontext — sie laufen auf UI-nahen Kontexten, und ein Löschen dort hätte den Marker
    // über einen fremden Speichervorgang verschoben.
    public func storedConnectionLimit(sourceID: UUID) throws -> StoredConnectionLimit? {
        guard let meta = try existingSourceMeta(sourceID: sourceID) else { return nil }
        return StoredConnectionLimit(
            accountDigest: meta.accountDigest,
            maxConnections: meta.maxConnections,
            checkedAt: meta.connectionLimitCheckedAt
        )
    }

    /// Alle Quellen, die denselben Zugang tragen (Playlist- und Xtream-Fassung eines Kontos).
    public func sourceIDs(withAccountDigest digest: String) throws -> [UUID] {
        try modelContext.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.accountDigest == digest }
        )).map(\.sourceID)
    }

    /// Abdrücke aller Konten mit bekannter Verbindungsgrenze 1 (B-860): Nur dann gibt es etwas
    /// zwischen Geräten abzustimmen, und nur dann registriert sich ein Gerät in der Präsenz-Zone.
    /// Gedeckelt durch die Zahl der Quellen; liest keine Zugangsdaten, nur den Abdruck.
    public func singleConnectionAccountDigests() throws -> Set<String> {
        let metas = try modelContext.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.maxConnections == 1 && $0.accountDigest != nil }
        ))
        return Set(metas.compactMap(\.accountDigest))
    }

    /// Die zuletzt gelesene Laufzeit einer Quelle (B-892); `nil`, wenn es keine Meta-Zeile gibt.
    public func storedSubscription(sourceID: UUID) throws -> ProviderSubscription? {
        guard let meta = try existingSourceMeta(sourceID: sourceID) else { return nil }
        return ProviderSubscription(
            expiresAt: meta.subscriptionExpiresAt, isTrial: meta.subscriptionIsTrial
        )
    }

    /// Die zuletzt gespeicherte Serverzeitzone einer Quelle (B-891); `nil`, wenn unbekannt oder keine Meta-Zeile.
    public func storedServerTimeZoneID(sourceID: UUID) throws -> String? {
        try existingSourceMeta(sourceID: sourceID)?.serverTimeZoneID
    }

    /// Hält Konto-Schlüssel und Grenze fest. `serverTimeZone` hat drei Zustände (`ServerTimeZoneUpdate`);
    /// der Vorgabewert `.unchanged` schützt den Importwert vor allen anderen Aufrufern. `subscription == nil` lässt die gespeicherte Laufzeit
    /// unberührt (Aufrufer ohne Anmeldeantwort, etwa die reine Playlist); ein Wert ersetzt sie,
    /// auch ein Wert ohne Datum — dann hat der Anbieter das Datum entfernt (B-892).
    /// Unter derselben Quellen-Sperre wie die übrigen Meta-Schreiber; für eine inzwischen gelöschte Quelle wirft die Lebensdauer-Prüfung, statt
    /// eine herrenlose Zeile anzulegen (B-616).
    public func storeConnectionLimit(
        sourceID: UUID, accountDigest: String?, maxConnections: Int?,
        subscription: ProviderSubscription? = nil,
        serverTimeZone: ServerTimeZoneUpdate = .unchanged,
        checkedAt: Date = .now
    ) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                let meta = try ensureSourceMeta(sourceID: sourceID)
                meta.accountDigest = accountDigest
                meta.maxConnections = maxConnections
                meta.connectionLimitCheckedAt = checkedAt
                if let subscription {
                    meta.subscriptionExpiresAt = subscription.expiresAt
                    meta.subscriptionIsTrial = subscription.isTrial
                }
                switch serverTimeZone {
                case .unchanged: break
                case .set(let identifier): meta.serverTimeZoneID = identifier
                case .cleared: meta.serverTimeZoneID = nil
                }
                try modelContext.saveUnlessResetting()
            }
        }
    }
}
