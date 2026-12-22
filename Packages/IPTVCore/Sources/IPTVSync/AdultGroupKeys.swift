import Foundation
import IPTVModels

/// Die Erkennung der Erwachsenen-Kategorien (B-876) auf **bereits gelesenen** Gruppenzeilen — der
/// gemeinsame Rechenschritt von `GenerationLockFilter`, den Kategorielisten und der
/// Verwaltungsliste. Es gibt keinen klammerlosen Leser mehr (B-876 PR 7a): Wer die Schlüssel
/// braucht, liest die Zeilen selbst in seiner Konsistenz-Klammer und bildet sie daraus. Es gibt
/// keinen Zwischenspeicher, der veralten oder ein Rennen gegen einen Import bilden könnte.
///
/// **Je Kategorie, nicht je Titel.** `CachedChannelGroup` hält eine Zeile je Kategorie, nicht je
/// Kanal; die Abfrage bleibt klein (Regel 7).
enum AdultGroupKeys {
    /// Dieselbe Erkennung auf **bereits gelesenen** Gruppenzeilen — die Kategorielisten bilden die
    /// Schlüssel so aus der Abfrage, die sie ohnehin machen (dieselbe Generation, kein zweiter Lesevorgang).
    static func adultKeys(from rows: [CachedChannelGroup], sourceID: UUID, kind: ChannelKind) -> Set<HiddenGroupKey> {
        var keys = Set<HiddenGroupKey>()
        for row in rows {
            let folded = row.groupTitle.flatMap { $0.isEmpty ? nil : $0 }
            let summary = ChannelGroupSummary(
                sourceID: sourceID, groupTitle: folded, channelCount: row.channelCount,
                adultChannelCount: row.adultChannelCount
            )
            guard AdultGroupClassifier.isAdult(summary) else { continue }
            keys.insert(HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: folded))
        }
        return keys
    }

    /// Erkennung für eine frisch geheilte Zusammenfassung (ohne Gruppenzeile).
    static func adultKeys(from summaries: [ChannelGroupSummary], kind: ChannelKind) -> Set<HiddenGroupKey> {
        var keys = Set<HiddenGroupKey>()
        for summary in summaries {
            let folded = summary.groupTitle.flatMap { $0.isEmpty ? nil : $0 }
            let normalized = ChannelGroupSummary(
                sourceID: summary.sourceID, groupTitle: folded, channelCount: summary.channelCount,
                adultChannelCount: summary.adultChannelCount
            )
            guard AdultGroupClassifier.isAdult(normalized) else { continue }
            keys.insert(HiddenGroupKey(sourceID: summary.sourceID, kind: kind, groupTitle: folded))
        }
        return keys
    }
}
