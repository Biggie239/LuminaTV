import Foundation
import SwiftData
import IPTVModels

extension RecentAdditionsScanner {
    /// **Der Scan mit Sperr-Urteil** (B-876 PR 7a, Schicht B): Das Urteil fällt in derselben
    /// Konsistenz-Klammer wie der Scan und wird **vor dem Deckel** angewandt — Gesperrtes verdrängt
    /// also keinen sichtbaren Kandidaten, und kein Name und kein Bild einer gesperrten Kategorie
    /// verlässt den Aktor. Zurück kommt die Generation der Klammer (`RecentAdditionsRead`).
    ///
    /// Ohne greifende Sperre (`.off`, `.unlocked`, leere Liste) gibt es keine zusätzliche Abfrage;
    /// „alles gesperrt" liest nichts und liefert leer.
    public func recentAdditionsRead(
        kind: ChannelKind,
        sourceID: UUID,
        now: Date = .now,
        limit: Int = defaultCandidateLimit,
        scanCap: Int = defaultScanCap,
        perLanguageLimit: Int = 0,
        languageCode: @escaping @Sendable (String?) -> String? = { _ in nil },
        includeGroup: @escaping @Sendable (String?) -> Bool = { _ in true },
        locks: ContentLockSnapshot,
        titleMode: TitleListMode? = nil
    ) throws -> RecentAdditionsRead {
        try recentAdditionsRead(
            kind: kind, sourceID: sourceID, now: now, limit: limit, scanCap: scanCap,
            perLanguageLimit: perLanguageLimit, languageCode: languageCode,
            includeGroup: includeGroup, locks: locks, titleMode: titleMode, generationReader: nil
        )
    }

    /// Mit einspritzbarer Marker-Lesung (Testnaht, s. `ChannelFetch.readConsistently`).
    func recentAdditionsRead(
        kind: ChannelKind,
        sourceID: UUID,
        now: Date = .now,
        limit: Int = defaultCandidateLimit,
        scanCap: Int = defaultScanCap,
        perLanguageLimit: Int = 0,
        languageCode: @escaping @Sendable (String?) -> String? = { _ in nil },
        includeGroup: @escaping @Sendable (String?) -> Bool = { _ in true },
        locks: ContentLockSnapshot,
        titleMode: TitleListMode? = nil,
        generationReader: ChannelFetch.GenerationReader?
    ) throws -> RecentAdditionsRead {
        guard limit > 0 else { return RecentAdditionsRead(additions: .movies([]), generation: nil) }
        if case .lockEverything = locks {
            return RecentAdditionsRead(additions: .movies([]), generation: nil)
        }
        let request = ScanRequest(
            limit: limit, scanCap: scanCap,
            perLanguageLimit: perLanguageLimit, languageCode: languageCode,
            includeGroup: includeGroup, locks: locks, generationReader: generationReader, titleMode: titleMode
        )
        switch kind {
        case .vod:
            let read = try channelSnapshots(sourceID: sourceID, kind: .vod, now: now, request: request)
            return RecentAdditionsRead(additions: .movies(read.rows), generation: read.generation, bundleKeys: read.bundleKeys, titleKeysUnavailable: read.titleKeysUnavailable)
        case .series:
            let sourceKind = try ChannelFetch.sourceKind(sourceID: sourceID, in: modelContext)
            if sourceKind == .xtream {
                let read = try channelSnapshots(sourceID: sourceID, kind: .series, now: now, request: request)
                return RecentAdditionsRead(additions: .xtreamSeries(read.rows), generation: read.generation, bundleKeys: read.bundleKeys, titleKeysUnavailable: read.titleKeysUnavailable)
            }
            let read = try seriesSnapshots(sourceID: sourceID, now: now, request: request)
            return RecentAdditionsRead(additions: .m3uSeries(read.rows), generation: read.generation, bundleKeys: read.bundleKeys, titleKeysUnavailable: read.titleKeysUnavailable)
        case .live:
            return RecentAdditionsRead(additions: .movies([]), generation: nil)
        }
    }
}
