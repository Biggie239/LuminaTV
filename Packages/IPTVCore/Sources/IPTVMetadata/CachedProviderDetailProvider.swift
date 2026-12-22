import Foundation
import IPTVSync

/// Dekorator um einen `MetadataProvider` (heute `XtreamVODMetadataProvider`): cache-first aus
/// `ProviderDetailCache` (30 Tage), sonst ein gedrosselter Abruf über `ProviderDetailThrottle`.
/// B-822, Plan 3.5.
///
/// Nur Erfolge werden gespeichert. Jeder Fehler (inkl. 429/Timeout) wird unverändert
/// weitergereicht und nie als „keine Beschreibung" abgelegt. Ein Lesefehler des Caches ist kein
/// Abbruchgrund: Dann zählt der Abruf, als gäbe es keinen Treffer; ein Schreibfehler verliert nur
/// den Cache-Eintrag, nicht die Antwort.
///
/// **ADR 0002 — bewusst KEIN Logger in diesem Typ.**
public struct CachedProviderDetailProvider: MetadataProvider {
    private let base: any MetadataProvider
    private let cache: ProviderDetailCache
    private let throttle: ProviderDetailThrottle
    private let maxAge: TimeInterval

    public init(
        base: any MetadataProvider,
        cache: ProviderDetailCache,
        throttle: ProviderDetailThrottle,
        maxAge: TimeInterval = ProviderDetailCache.defaultMaxAge
    ) {
        self.base = base
        self.cache = cache
        self.throttle = throttle
        self.maxAge = maxAge
    }

    public func metadata(for streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
        let sourceID = source.id
        let entry = try? await cache.entry(sourceID: sourceID, streamID: streamID, maxAge: maxAge)
        if let entry, entry.isFresh, entry.isComplete { return entry.metadata }
        guard let entry, !entry.isComplete else {
            return try await fetch(streamID: streamID, source: source)
        }
        // B-856/B-889: Eine Zeile von vor Besetzung und Regie oder vor dem Anbieter-Querbild wird
        // einmal nachgefragt, auch wenn sie abgelaufen ist. Scheitert das (offline, Drosselung),
        // bleibt ihr Stand die Antwort.
        return (try? await fetch(streamID: streamID, source: source)) ?? entry.metadata
    }

    private func fetch(streamID: String, source: SourceSnapshot) async throws -> ItemMetadata {
        let sourceID = source.id
        let base = base
        let cache = cache
        return try await throttle.run(sourceID: sourceID, streamID: streamID) {
            let fetched = try await base.metadata(for: streamID, source: source)
            // Cache-Schreibfehler verlieren nur den Eintrag, nie die frische Antwort.
            try? await cache.store(fetched, sourceID: sourceID, streamID: streamID)
            return fetched
        }
    }
}
