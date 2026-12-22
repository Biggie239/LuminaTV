import Foundation
import IPTVModels

/// Setzt die Zeilen der Übersicht „Inhalt" zusammen (B-906, Plan 4.2). Reine Funktion: kein
/// Speicher, keine Uhr. Aktor-Lesung und Sammel-Schreiben nutzen genau diese eine Stelle, damit
/// „was die Liste zeigt" und „was die Sammelknöpfe anfassen" nie auseinanderlaufen.
enum ContentOverviewComposer {
    struct Composition: Equatable {
        /// Alle sichtbaren Zeilen, sortiert (noch kein Fenster).
        let rows: [ContentOverviewRow]
        let hiddenCount: Int
        let staleLockedGroups: [HiddenGroupKey]
    }

    /// Was gelesen wurde: Gruppenzeilen EINER Quelle und Art (Duplikate und leere Titel sind erlaubt),
    /// Ausblende-Schlüssel (Duplikate fallen zusammen, leerer Titel = `nil`) und die
    /// Erwachsenen-Schlüssel aus denselben Gruppenzeilen.
    struct Input {
        let sourceID: UUID
        let kind: ChannelKind
        let groups: [ChannelGroupSummary]
        let hiddenKeys: Set<HiddenGroupKey>
        let adultKeys: Set<HiddenGroupKey>
    }

    static func compose(_ input: Input, scope: ContentLockScope) -> Composition {
        let (sourceID, kind, groups) = (input.sourceID, input.kind, input.groups)
        // „Alles gesperrt": nichts wird gezeigt, nichts verraten.
        if case .lockEverything = scope.snapshot {
            return Composition(rows: [], hiddenCount: 0, staleLockedGroups: [])
        }

        let hidden = Set(input.hiddenKeys.map(ContentLockRules.folded))
        let adult = Set(input.adultKeys.map(ContentLockRules.folded))

        // Gefaltet und dedupliziert: erste Zeile je Titel gewinnt (echte Duplikate tragen gleiche Zahlen).
        var seen = Set<String?>()
        var unique: [ChannelGroupSummary] = []
        for group in groups {
            guard seen.insert(foldedTitle(group.groupTitle)).inserted else { continue }
            unique.append(group)
        }

        let visible = unique.filter { ChannelGroupVisibility.isVisibleGroupTitle(foldedTitle($0.groupTitle)) }
        let sorted = visible.sorted { isOrderedBefore(foldedTitle($0.groupTitle), foldedTitle($1.groupTitle)) }

        var rows: [ContentOverviewRow] = []
        rows.reserveCapacity(sorted.count)
        for group in sorted {
            let key = HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: foldedTitle(group.groupTitle))
            guard let row = makeRow(
                key: key, count: group.channelCount, isHidden: hidden.contains(key),
                isAdult: adult.contains(key), scope: scope
            ) else { continue }
            rows.append(row)
        }

        var stale: [HiddenGroupKey] = []
        // Nur in offener Sitzung, und nie aus Unwissen: ohne Gruppenzeilen ist nichts bekannt.
        if case .unlocked = scope.snapshot, let list = scope.marking, !unique.isEmpty {
            let known = seen
            let missing = Set(list.lockedGroups.map(ContentLockRules.folded).filter {
                $0.sourceID == sourceID && $0.kind == kind && !known.contains($0.groupTitle)
            })
            stale = missing.sorted { isOrderedBefore($0.groupTitle, $1.groupTitle) }
        }
        return Composition(rows: rows, hiddenCount: rows.filter(\.isHidden).count, staleLockedGroups: stale)
    }

    /// `nil` heißt: Die Zeile fehlt unter diesem Sperrstand.
    private static func makeRow(
        key: HiddenGroupKey, count: Int, isHidden: Bool, isAdult: Bool, scope: ContentLockScope
    ) -> ContentOverviewRow? {
        switch scope.snapshot {
        case .lockEverything:
            return nil
        case .enforced:
            // Gesperrte und erkannte Zeilen fehlen; was bleibt, trägt kein Schloss-Wort
            // (auch „freigegeben" verriete, dass es Erkanntes gibt).
            let allowed = ContentLockRules.allows(
                group: key, snapshot: scope.snapshot, adultKeys: isAdult ? [key] : []
            )
            guard allowed else { return nil }
            // Vor der PIN keine Zahl: Sie müsste einzeln gesperrte Sender mitzählen oder verbergen.
            return ContentOverviewRow(key: key, channelCount: nil, isHidden: isHidden, lockState: .none)
        case .off, .unlocked:
            // Ohne Jugendschutz oder ohne greifende Liste: nichts ist gesperrt.
            guard let list = scope.marking else {
                return ContentOverviewRow(key: key, channelCount: count, isHidden: isHidden, lockState: .none)
            }
            let recognized = list.locksRecognizedAdult && isAdult
            let state: ContentOverviewRow.LockState
            if list.lockedGroups.map(ContentLockRules.folded).contains(key) {
                state = .locked
            } else if recognized {
                let released = list.exemptGroups.map(ContentLockRules.folded).contains(key)
                state = released ? .recognizedReleased : .recognized
            } else {
                state = .none
            }
            return ContentOverviewRow(
                key: key, channelCount: count, isHidden: isHidden, lockState: state, isRecognized: recognized
            )
        }
    }

    static func foldedTitle(_ title: String?) -> String? {
        title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// „Ohne Gruppe" zuerst, danach `localizedStandardCompare`; gleiche Vergleichswerte entscheidet
    /// der Rohtitel, damit das Fenster über Seiten hinweg stabil bleibt.
    static func isOrderedBefore(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (left?, right?):
            switch left.localizedStandardCompare(right) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return left < right
            }
        }
    }
}
