import Foundation

/// Ergebnis von `ContentLockRules.effectiveExcludedGroups`: eine Menge von Kategorien oder
/// „alles". Ein `Set` allein könnte „alles" nicht ausdrücken, und ein leeres Set für diesen Fall
/// wäre fail-open.
///
/// **Nur noch innerhalb des Pakets** (B-876 PR 7a): Eine Ausschlussmenge, die ihr Paket verlässt,
/// ist von ihrer Generation getrennt und ließe sich auf Zeilen aus einer anderen Lesung anwenden.
/// Die App bekommt nur fertig gefilterte Zeilen.
enum ContentLockExclusion: Equatable {
    case groups(Set<HiddenGroupKey>)
    case everything
}

/// Reine Regeln der Sperre (B-876) — kein Speicher, keine Uhr.
///
/// **Wirksame Menge im gesperrten Zustand:** gesperrte Kategorien plus erkannte minus
/// freigegebene. Eine Freigabe hebt nur die Erkennung auf; eine ausdrücklich gesperrte Kategorie
/// bleibt gesperrt, auch wenn sie freigegeben steht. Die Einzelsperre eines Senders gilt
/// unabhängig von seiner Kategorie.
public enum ContentLockRules {
    /// Ein leerer Gruppentitel ist derselbe Eimer wie `nil` (wie `CatalogSearcher.isVisibleEntry`
    /// und `adultGroupKeys`); der Schlüssel wird deshalb vor jedem Vergleich gefaltet.
    static func folded(_ key: HiddenGroupKey) -> HiddenGroupKey {
        guard let title = key.groupTitle, title.isEmpty else { return key }
        return HiddenGroupKey(sourceID: key.sourceID, kind: key.kind, groupTitle: nil)
    }

    /// `adultKeys` sind die Erwachsenen-Kategorien derselben Lesegeneration (vom Aufrufer
    /// gebildet, kein Cache hier).
    static func effectiveExcludedGroups(
        snapshot: ContentLockSnapshot, adultKeys: Set<HiddenGroupKey>
    ) -> ContentLockExclusion {
        switch snapshot {
        case .off, .unlocked:
            return .groups([])
        case .lockEverything:
            return .everything
        case .enforced(let list):
            let locked = Set(list.lockedGroups.map(folded))
            guard list.locksRecognizedAdult else { return .groups(locked) }
            let exempt = Set(list.exemptGroups.map(folded))
            let recognized = Set(adultKeys.map(folded)).subtracting(exempt)
            return .groups(locked.union(recognized))
        }
    }

    static func allows(
        group: HiddenGroupKey, snapshot: ContentLockSnapshot, adultKeys: Set<HiddenGroupKey>
    ) -> Bool {
        switch effectiveExcludedGroups(snapshot: snapshot, adultKeys: adultKeys) {
        case .everything: return false
        case .groups(let excluded): return !excluded.contains(folded(group))
        }
    }

    /// Ein Sender ist erlaubt, wenn seine Kategorie erlaubt ist und er nicht einzeln gesperrt ist.
    static func allows(
        channel: LockedChannelKey, groupTitle: String?, snapshot: ContentLockSnapshot,
        adultKeys: Set<HiddenGroupKey>
    ) -> Bool {
        let group = HiddenGroupKey(
            sourceID: channel.sourceID, kind: channel.kind, groupTitle: groupTitle
        )
        guard allows(group: group, snapshot: snapshot, adultKeys: adultKeys) else { return false }
        if case .enforced(let list) = snapshot { return !list.lockedChannels.contains(channel) }
        return true
    }

    /// Zapp-Ziele und Senderblatt: Hier ist die Kategorie bereits entschieden (der Player steht
    /// in einer erlaubten Gruppe, sonst stünde er hinter dem Tor); übrig bleibt die Einzelsperre.
    /// „Alles gesperrt" lässt keinen Sender zu.
    public static func allowsZapTarget(_ channel: LockedChannelKey, snapshot: ContentLockSnapshot) -> Bool {
        allowsListed(channel, snapshot: snapshot)
    }

    /// Senderlisten und Raster (B-876, Schicht B): Die Kategorie ist durch das Tor der Gruppenansicht
    /// bereits entschieden; die Seite wird roh gelesen und danach per Mengenprüfung gefiltert
    /// (Muster `ChannelTitleFilter`). Übrig bleibt die Einzelsperre.
    public static func allowsListed(_ channel: LockedChannelKey, snapshot: ContentLockSnapshot) -> Bool {
        switch snapshot {
        case .off, .unlocked: return true
        case .lockEverything: return false
        case .enforced(let list): return !list.lockedChannels.contains(channel)
        }
    }
}
