import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// B-876 PR 7b (Schicht B): Weiterschauen unter greifender Sperre.
///
/// Pass 1 und der gebündelte Kanal-Join (`continueCandidates`) sind das Ergebnis **vor** der Emission.
/// Der Nachschlag fällt das Sperr-Urteil in seiner eigenen Klammer; eine gesperrte Zeile fehlt dort.
/// Was danach ohne Zeile dasteht, ist entweder eine Xtream-Folge (trägt im Katalog nur ihre Serie) oder
/// eine Folge, deren Zeile gesperrt ist — beides unterscheidet nur der `ContentLockResolver`, der die
/// Zeilen der Folge und notfalls ihre Serie **in einer Klammer** liest (eindeutig oder gesperrt;
/// fehlt alles, ist sie gesperrt).
struct ContinueCandidates {
    let candidates: [(row: WatchProgress, key: ChannelLookupKey)]
    let lookup: ChannelLookupResult
    let sourceHiddenSeriesTitles: Set<HomeContent.SeriesProgressTitleKey>
}

extension HomeContent {
    /// Ob eine Folge unter greifender Sperre ausfällt: Sie hat keine (erlaubte) Katalogzeile, und das
    /// Urteil des Aufbaus lässt sie nicht zu. Ohne Gate (keine greifende Sperre) nie.
    static func isBlockedWithoutRow(
        _ row: WatchProgress, _ lookupKey: ChannelLookupKey, hasRow: Bool, gate: ((ProgressKey) -> Bool)?
    ) -> Bool {
        guard !hasRow, let gate else { return false }
        return !gate(ProgressKey(
            streamID: row.streamID, sourceID: lookupKey.sourceID, kindRawValue: row.kind.rawValue
        ))
    }

    /// Die Schlüssel des Kanal-Joins: alles außer Serienfortschritt von Quellen, deren Folgen keine
    /// eigenen Katalogzeilen sind (`hasEpisodeRows` falsch = Xtream und alle Nicht-M3U-Quellen).
    static func catalogJoinKeys(
        _ candidates: [(row: WatchProgress, key: ChannelLookupKey)], hasEpisodeRows: (UUID) -> Bool
    ) -> [ChannelLookupKey] {
        candidates.filter { $0.row.kind != .series || hasEpisodeRows($0.key.sourceID) }.map(\.key)
    }

    /// Das Sperr-Ziel einer Folge ohne Katalogzeile (Xtream): nie über die Folgen-Kennung, sondern über
    /// den Serientitel, eindeutig oder gesperrt.
    static func episodeLockTarget(row: WatchProgress, sourceID: UUID) -> ContentLockTarget {
        .playable(
            sourceID: sourceID, kind: .series, streamID: row.streamID, groupTitle: nil,
            seriesTitle: row.episodeSeriesTitle, allowsMissingRow: false,
            isXtreamEpisode: true, resolvesSeriesByTitle: true
        )
    }

    /// Die Folgen, die der Aufbau dem Resolver vorlegt: genau die, die `continueWatchingEntries` ohne
    /// erlaubte Katalogzeile emittieren würde. Je Schlüssel einmal.
    func unresolvedEpisodeTargets(in prepared: ContinueCandidates) -> [(key: ProgressKey, target: ContentLockTarget)] {
        var seen = Set<ProgressKey>()
        var result: [(key: ProgressKey, target: ContentLockTarget)] = []
        for (row, lookupKey) in prepared.candidates {
            // M3U-Folgen mit gesperrter eigener Zeile fehlen im Join und laufen ebenfalls hier durch;
            // Xtream-Folgen sind nie im Join (s. `catalogJoinKeys`).
            guard row.kind == .series, prepared.lookup.visible[lookupKey] == nil,
                  !prepared.lookup.sourceHiddenKeys.contains(lookupKey),
                  shouldEmitContinueWatchingEpisode(row: row, cachedChannel: nil, sourceID: lookupKey.sourceID)
            else { continue }
            let key = ProgressKey(
                streamID: row.streamID, sourceID: lookupKey.sourceID, kindRawValue: row.kind.rawValue
            )
            guard seen.insert(key).inserted else { continue }
            result.append((key, Self.episodeLockTarget(row: row, sourceID: lookupKey.sourceID)))
        }
        return result
    }

    /// Das Urteil über die vorgelegten Folgen. Ein abgebrochener Lauf liefert `nil` (nichts gilt als
    /// erlaubt); der Resolver entsteht abseits des Hauptakteurs.
    func resolveContinueEpisodes(
        _ targets: [(key: ProgressKey, target: ContentLockTarget)], snapshot: ContentLockSnapshot
    ) async -> Set<ProgressKey>? {
        guard !targets.isEmpty else { return [] }
        let resolver = await ContentLockResolver.makeBackground(modelContainer: modelContext.container)
        var allowed = Set<ProgressKey>()
        for (key, target) in targets {
            guard !Task.isCancelled else { return nil }
            if await resolver.verdict(for: target, snapshot: snapshot) == .allowed { allowed.insert(key) }
        }
        return Task.isCancelled ? nil : allowed
    }
}
