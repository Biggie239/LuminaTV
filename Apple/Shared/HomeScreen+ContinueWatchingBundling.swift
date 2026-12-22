import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

// B-511: Serien-Bündelung der Weiterschauen-Reihe — Identitäts-Ableitung und Serien-weites
// Entfernen.
// Eigene Datei: `HomeScreen+ContinueWatching.swift` liegt bereits über der 400-Zeilen-Grenze.
extension HomeContent {
    /// Serien-Identität eines Weiterschauen-Eintrags — `nil` für Filme/Live und Episoden ohne
    /// Ableitung (die bleiben einzelne Karten). M3U bevorzugt die B-463-Identität aus dem
    /// gejointen Kanal (Gruppe + Serienschlüssel, variantensicher); Xtream nutzt den
    /// Snapshot-Serientitel — dieselbe Identität wie das Tap-Routing
    /// (`openSeriesDetailFromContinueWatching`), inklusive dessen dokumentierter Grenze bei
    /// gleichnamigen Serien einer Quelle.
    func seriesIdentity(row: WatchProgress, channel: CachedChannel?) -> ContinueWatchingSeriesIdentity? {
        guard row.kind == .series, let sourceID = row.sourceID else { return nil }
        if let channel, let seriesKey = channel.seriesKey {
            return ContinueWatchingSeriesIdentity(
                sourceID: sourceID,
                groupTitle: foldedGroupTitle(channel.groupTitle),
                seriesKey: seriesKey
            )
        }
        if let title = row.episodeSeriesTitle, !title.isEmpty {
            return ContinueWatchingSeriesIdentity(sourceID: sourceID, groupTitle: nil, seriesKey: title)
        }
        return nil
    }

    /// **Die Bündel-Identität einer Serienzeile der Emission** (B-908 P6-4b, Plan §30.b D 6): die Titel-Identität aus dem
    /// Anker (Elternserie, Vereinigung oder Verzeichnis), sonst die heutige Serien-Identität. Sie ersetzt im Blocklauf
    /// `seriesIdentity`; **`seriesIdentity` wählt weiter allein die Geschwister beim Entfernen** (die Leseregel unterdrückt
    /// fremde Fassungen, geschrieben wird nur die eigene Gruppe wie in der Basis).
    static func titleBundleIdentity(anchored: TitleListIdentity?, fallback: ContinueWatchingSeriesIdentity?) -> AnyHashable? {
        if let anchored { return AnyHashable(anchored) }
        return fallback.map { AnyHashable($0) }
    }

    /// Versteckt ALLE offenen Episoden der Serie hinter der getippten Zeile (B-511) — je Zeile
    /// der bestehende synced Marker (kein Löschen, Re-Play holt zurück). Ohne ableitbare
    /// Identität wird nur die getippte Zeile versteckt (Verhalten wie vor B-511). Die
    /// Geschwister werden zur Entfern-Zeit über dieselbe Identitätsregel bestimmt wie die
    /// Anzeige-Bündelung: ein gebündelter Kanal-Join über die (kleine) Serien-Teilmenge der
    /// Fortschrittsliste — kein Zusatz-Zustand an den Karten.
    /// Wert-Ziel einer zu versteckenden Fortschrittszeile — VOR dem Task extrahiert
    /// (keine `@Model`-Objekte über die Task-Grenze).
    private struct HideTarget: Sendable {
        let streamID: String
        let sourceID: UUID
        let kind: ChannelKind
    }

    func hideSeriesFromContinueWatching(_ row: WatchProgress, onFailure: (@MainActor () -> Void)? = nil) {
        guard let sourceID = row.sourceID else { onFailure?(); return }
        let siblings = bundledSiblingTargets(of: row, sourceID: sourceID)
        let container = modelContext.container
        Task {
            let repository = WatchProgressRepository.make(modelContainer: container)
            var failed = false
            for target in siblings {
                do {
                    try await repository.setHiddenFromContinueWatching(
                        streamID: target.streamID, sourceID: target.sourceID, kind: target.kind
                    )
                } catch {
                    failed = true
                    logQuietFailure(error, "HomeScreen.hideSeriesFromContinueWatching")
                }
            }
            if failed { onFailure?() }
        }
    }

    /// Ziele der getippten Zeile plus aller offenen Geschwister derselben Serien-Identität.
    private func bundledSiblingTargets(of row: WatchProgress, sourceID: UUID) -> [HideTarget] {
        let tapped = HideTarget(streamID: row.streamID, sourceID: sourceID, kind: row.kind)
        // Serien-Zeilen derselben Quelle joinen (gebündelt, Muster `continueWatchingEntries`) —
        // die getippte Zeile braucht ihren Kanal für die M3U-Identität ebenfalls.
        let seriesRows = watchProgressRows.filter {
            $0.kind == .series && $0.sourceID == sourceID && !$0.finished
        }
        let keys = seriesRows.map {
            ChannelLookupKey(streamID: $0.streamID, sourceID: sourceID, kindRawValue: $0.kindRawValue)
        }
        let channels = channelIndex(keys: keys, locks: currentLockEpoch.snapshot)
        let tappedKey = ChannelLookupKey(
            streamID: row.streamID, sourceID: sourceID, kindRawValue: row.kindRawValue
        )
        guard let identity = seriesIdentity(row: row, channel: channels[tappedKey]) else {
            return [tapped]
        }
        var targets: [HideTarget] = []
        var seen = Set<String>()
        for sibling in seriesRows {
            let key = ChannelLookupKey(
                streamID: sibling.streamID, sourceID: sourceID, kindRawValue: sibling.kindRawValue
            )
            guard seriesIdentity(row: sibling, channel: channels[key]) == identity else { continue }
            guard seen.insert(sibling.streamID).inserted else { continue }
            targets.append(HideTarget(streamID: sibling.streamID, sourceID: sourceID, kind: sibling.kind))
        }
        return targets.isEmpty ? [tapped] : targets
    }
}
