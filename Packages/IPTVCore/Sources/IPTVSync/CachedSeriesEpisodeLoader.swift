import Foundation
import IPTVModels
import IPTVProviders

/// Ergebnis des Serien-Abrufs mit Herkunft: `storedAt == nil` heißt frisch vom Anbieter, sonst
/// stammt die Liste aus dem lokalen Speicher und ist von diesem Zeitpunkt.
public struct SeriesInfoLoadResult: Sendable, Equatable {
    public let info: XtreamSeriesInfo
    public let storedAt: Date?

    /// Öffentlich für den DEBUG-Prüfstand der App (B-908 P4d-2), der die Ladenaht der Serienseite netzfrei bedient.
    public init(info: XtreamSeriesInfo, storedAt: Date?) {
        self.info = info
        self.storedAt = storedAt
    }
}

/// Dekorator um `SeriesEpisodeLoader` (B-823): **Netz zuerst.** Ein Erfolg wird gespeichert; nur
/// bei `SeriesLoadError.network(_)` mit echtem Verbindungs-/Zeitfehler greift der Speicher
/// (Nutzerentscheid 2026-10-17, E1; `.badServerResponse` ist keiner).
/// `missingCredential`, `invalidSource` und `badResponse` (Panel lehnt ab, abgelaufenes Konto)
/// bleiben Fehler — eine alte Liste würde dort etwas vorspiegeln, das nicht mehr gilt. Ohne
/// Treffer (oder bei über 30 Tagen, E2) bleibt der ursprüngliche Netzfehler.
///
/// Ein Schreibfehler verliert nur den Eintrag, nie die frische Antwort; ein Lesefehler zählt als
/// Fehltreffer.
///
/// **ADR 0002 — bewusst KEIN Logger in diesem Typ.**
public struct CachedSeriesEpisodeLoader: Sendable {
    private let base: SeriesEpisodeLoader
    private let cache: SeriesEpisodeListCache
    private let maxAge: TimeInterval

    public init(
        base: SeriesEpisodeLoader, cache: SeriesEpisodeListCache,
        maxAge: TimeInterval = SeriesEpisodeListCache.defaultMaxAge
    ) {
        self.base = base
        self.cache = cache
        self.maxAge = maxAge
    }

    /// Nur echte Verbindungs- und Zeitfehler. Der Transport macht aus jedem HTTP-Nicht-2xx
    /// (401/403/5xx) ein `URLError(.badServerResponse)` – das ist eine Antwort des Panels, kein
    /// Verbindungsausfall, und darf keine alte Liste unter „Keine Verbindung“ zeigen.
    static let fallbackCodes: Set<URLError.Code> = [
        .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
        .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed
    ]

    static func isConnectionFailure(_ error: SeriesLoadError) -> Bool {
        guard case let .network(code?) = error else { return false }
        return fallbackCodes.contains(code)
    }

    public func loadSeriesInfo(seriesID: String, source: SourceSnapshot) async throws -> SeriesInfoLoadResult {
        // Der Start dieses Abrufs: Der jüngere Ladeauftrag gewinnt im Speicher, nicht die später eintreffende Antwort.
        let requestedAt = Date()
        do {
            let info = try await base.loadSeriesInfo(seriesID: seriesID, source: source)
            try? await cache.store(info, sourceID: source.id, seriesID: seriesID, requestedAt: requestedAt)
            return SeriesInfoLoadResult(info: info, storedAt: nil)
        } catch let error as SeriesLoadError {
            guard Self.isConnectionFailure(error), !Task.isCancelled,
                  let stored = try? await cache.cached(
                      sourceID: source.id, seriesID: seriesID, maxAge: maxAge
                  )
            else { throw error }
            return SeriesInfoLoadResult(info: stored.info, storedAt: stored.fetchedAt)
        }
    }
}
