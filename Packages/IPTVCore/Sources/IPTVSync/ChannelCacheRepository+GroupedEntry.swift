import Foundation
import SwiftData
import IPTVModels

/// **Die Kandidaten eines gruppierten Einstiegs, nach Art getrennt** (B-908 P4e-1, Plan §28.17 A8): Film,
/// Xtream-Serie und M3U-Verzeichnis sind drei Fälle mit je eigenem Deck-Leser und eigenem Anker — nie ein
/// gemeinsamer „Titel“.
public enum GroupedEntryCandidates: Sendable, Equatable {
    case film([CachedChannelSnapshot])
    case xtreamSeries([CachedChannelSnapshot])
    case directory([CachedSeriesSnapshot])
}

/// **Was der Leser des gruppierten Einstiegs liefert** (Plan §28.2, A8). Die Fälle:
/// - `.ungrouped`: kein Deck ohne positive Freigabe (Tor oder Schalter zu, kein Deck, ein Kandidat steht nicht im
///   Deck, Wurf-Ersatz). Der Aufrufer geht den Basisweg.
/// - `.entryExcluded`: der **erste Kandidat** ist nach dem strengen Urteil gesperrt. **Vertrag:** Der Aufrufer
///   behandelt es wie `.ungrouped` — er rechnet den Basisweg mit dem Sperrstand von jetzt neu. Das Ergebnis ist nie
///   eine Freigabe und nie ein Ziel; sichtbar wird nur, was der Basisweg selbst freigibt.
/// - `.channels`: das Deck einer Film- oder Xtream-Serien-Gruppe, die gemerkte Fassung (nur als Mitglied des Decks)
///   und die Stream-Kennungen mit fertigem Download (nur bei `wantsDownloads`, nur Filme).
/// - `.directory`: das Verzeichnis-Deck der M3U-Serie, die gemerkte Fassung nur als Mitglied des Decks.
public enum GroupedEntryResult: Sendable, Equatable {
    case ungrouped
    case entryExcluded
    case channels(TitleVersionDeck, remembered: String?, downloaded: Set<String>)
    case directory(SeriesDirectoryDeck, remembered: SeriesDirectoryRef?)
}

/// **Der Leser des gruppierten Einstiegs** (B-908 P4e-1, Plan §28.2): eine Trend-Karte oder ein Bühnenplatz öffnet
/// direkt die Detailseite der vorausgewählten Fassung. Der Leser **wiederverwendet** die Deck-Leser unverändert
/// und fügt nur die gemerkte Zeile und (nur Filme, nur offline) die fertigen Downloads hinzu.
///
/// Reihenfolge:
/// 1. Tor und Schalter vor jedem Zugriff: zu heißt `.ungrouped` ohne einen einzigen Datenbankzugriff.
/// 2. Das Deck des **ersten** Kandidaten über den Deck- bzw. Verzeichnis-Leser.
/// 3. Steht ein Kandidat nicht im Deck (andere Kennung, Zweitzeile in gesperrter Kategorie, andere Quelle, andere
///    Art), ist das Ergebnis `.ungrouped` — die Kennung „dieselbe aktuelle“ ist so ohne neue Regel belegt (F-4).
/// 4. Die gemerkte Zeile (ein Abruf). **Sie verlässt den Leser nur, wenn ihr Anker im Deck steht**: Eine inzwischen
///    gesperrte gemerkte Fassung ist im Ergebnis nicht zu erkennen (Grenzliste Zeile 1 und 9).
/// 5. Nur bei `wantsDownloads` und nur für Filme: fertige Downloads der Deck-Fassungen (ein Abruf, höchstens
///    `TitleVersionLookup.versionCap` Kennungen).
extension ChannelCacheRepository {
    public func groupedEntry(
        candidates: GroupedEntryCandidates, locks: ContentLockSnapshot, userEnabled: Bool, wantsDownloads: Bool
    ) throws -> GroupedEntryResult {
        try groupedEntry(
            candidates: candidates, locks: locks, userEnabled: userEnabled, wantsDownloads: wantsDownloads,
            probe: GroupedEntryProbe()
        )
    }

    /// Prüfnähte (nur Tests): die der Deck-Leser und je ein Haken vor der gemerkten Zeile und den Downloads.
    struct GroupedEntryProbe {
        var deck = DeckReadProbe()
        var beforeRememberedRead: (@Sendable () -> Void)?
        var beforeDownloadsRead: (@Sendable () -> Void)?
    }

    func groupedEntry(
        candidates: GroupedEntryCandidates, locks: ContentLockSnapshot, userEnabled: Bool, wantsDownloads: Bool,
        probe: GroupedEntryProbe
    ) throws -> GroupedEntryResult {
        guard TitleGroupingReadGate.isOpen, userEnabled else { return .ungrouped }
        switch candidates {
        case .film(let rows):
            return try channelsEntry(
                rows, kind: .vod, locks: locks, wantsDownloads: wantsDownloads, probe: probe
            )
        case .xtreamSeries(let rows):
            return try channelsEntry(rows, kind: .series, locks: locks, wantsDownloads: false, probe: probe)
        case .directory(let rows):
            return try directoryEntry(rows, locks: locks, probe: probe)
        }
    }

    private func channelsEntry(
        _ rows: [CachedChannelSnapshot], kind: ChannelKind, locks: ContentLockSnapshot, wantsDownloads: Bool,
        probe: GroupedEntryProbe
    ) throws -> GroupedEntryResult {
        guard let first = rows.first, let sourceID = first.sourceID,
              rows.allSatisfy({ $0.sourceID == sourceID && $0.kind == kind })
        else { return .ungrouped }
        let entry: TitleEntryRef = kind == .vod
            ? .film(sourceID: sourceID, streamID: first.streamID)
            : .series(sourceID: sourceID, streamID: first.streamID)
        let result = try titleVersionDeck(entry: entry, locks: locks, userEnabled: true, probe: probe.deck)
        switch result {
        case .ungrouped: return .ungrouped
        case .entryExcluded: return .entryExcluded
        case .deck(let deck):
            let members = Set(deck.versions.map(\.streamID))
            guard rows.allSatisfy({ members.contains($0.streamID) }) else { return .ungrouped }
            probe.beforeRememberedRead?()
            let remembered: String?
            if case .stream(let streamID)? = try TitleVersionChoiceStore.latest(scope: deck.scope, in: modelContext)?.anchor,
               members.contains(streamID) {
                remembered = streamID
            } else {
                remembered = nil
            }
            var downloaded: Set<String> = []
            if wantsDownloads, kind == .vod {
                probe.beforeDownloadsRead?()
                downloaded = try finishedDownloads(sourceID: sourceID, streamIDs: members)
            }
            return .channels(deck, remembered: remembered, downloaded: downloaded)
        }
    }

    private func directoryEntry(
        _ rows: [CachedSeriesSnapshot], locks: ContentLockSnapshot, probe: GroupedEntryProbe
    ) throws -> GroupedEntryResult {
        guard let first = rows.first, let entry = SeriesDirectoryRef(first), !first.titleKey.isEmpty else {
            return .ungrouped
        }
        let refs = rows.compactMap(SeriesDirectoryRef.init)
        guard refs.count == rows.count, refs.allSatisfy({ $0.sourceID == entry.sourceID }) else { return .ungrouped }
        let result = try seriesDirectoryDeck(
            entry: entry, titleKey: first.titleKey, locks: locks, userEnabled: true, probe: probe.deck
        )
        switch result {
        case .ungrouped: return .ungrouped
        case .entryExcluded: return .entryExcluded
        case .deck(let deck):
            let members = Set(deck.versions.compactMap(SeriesDirectoryRef.init))
            guard refs.allSatisfy(members.contains) else { return .ungrouped }
            probe.beforeRememberedRead?()
            let scope = TitleVersionLookup.Scope(sourceID: entry.sourceID, kind: .series, titleKey: deck.titleKey)
            var remembered: SeriesDirectoryRef?
            if case .series(let seriesKey, let groupTitle)? = try TitleVersionChoiceStore.latest(scope: scope, in: modelContext)?.anchor {
                let candidate = SeriesDirectoryRef(
                    sourceID: entry.sourceID, groupTitle: groupTitle, seriesKey: seriesKey
                )
                if members.contains(candidate) { remembered = candidate }
            }
            return .directory(deck, remembered: remembered)
        }
    }

    /// Stream-Kennungen mit fertigem Download (ein Abruf; die Zeilen sind höchstens `versionCap`).
    private func finishedDownloads(sourceID: UUID, streamIDs: Set<String>) throws -> Set<String> {
        let ids = Array(streamIDs)
        let kindRaw = ChannelKind.vod.rawValue
        let rows = try modelContext.fetch(FetchDescriptor<OfflineDownload>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && ids.contains($0.streamID)
            }
        ))
        return Set(rows.filter { row in
            row.attempts.contains { $0.attemptID == row.currentAttemptID && $0.status == .completed }
        }.map(\.streamID))
    }
}
