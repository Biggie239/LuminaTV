import Foundation
import IPTVModels

extension Array where Element == ChannelGroupSummary {
    /// Setzt `isRecognized` aus der **bereits gebildeten** Schlüsselmenge der Gruppenabfrage (B-906
    /// PR C): alle Gruppenzeilen vor der Deduplizierung, `nil` und `""` gefaltet. Dieselbe Menge, nach
    /// der Lesefilter und Übersicht urteilen — die Kontextmenüs der Tabs leiten nichts selbst ab.
    func recognized(kind: ChannelKind, adultKeys: Set<HiddenGroupKey>) -> [ChannelGroupSummary] {
        let folded = Set(adultKeys.map(ContentLockRules.folded))
        return map { summary in
            let key = ContentLockRules.folded(
                HiddenGroupKey(sourceID: summary.sourceID, kind: kind, groupTitle: summary.groupTitle)
            )
            return ChannelGroupSummary(
                sourceID: summary.sourceID, groupTitle: summary.groupTitle, channelCount: summary.channelCount,
                adultChannelCount: summary.adultChannelCount, isFavorite: summary.isFavorite,
                isLocked: summary.isLocked, isRecognized: folded.contains(key)
            )
        }
    }
}
