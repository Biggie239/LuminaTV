import Foundation
import IPTVModels

/// Geräte-lokaler Auswahlzustand einer Entdecken-Gruppe. `.unset` unterscheidet eine noch nie
/// getroffene Wahl von `.selected(groupTitle: nil)` für den „Ohne Gruppe"-Bucket.
public enum DiscoverGroupSelectionState: Sendable, Equatable, Codable {
    case unset
    case selected(groupTitle: String?)
}

/// Stabiler UserDefaults-Schlüssel je Quelle und Inhaltstyp. UUID und `ChannelKind.rawValue`
/// bilden feste, getrennte Komponenten; Gruppentitel werden nie in den Schlüssel eingebettet.
public struct DiscoverGroupSelectionStorageKey: Sendable, Equatable, Hashable {
    public let rawValue: String

    public init(sourceID: UUID, kind: ChannelKind) {
        rawValue = "discoverGroupSelection.\(sourceID.uuidString.lowercased()).\(kind.rawValue)"
    }
}

/// Ergebnis der reinen Entdecken-Auswahl. `shouldPersist` ist nur gesetzt, wenn eine initiale
/// oder veraltete Wahl durch einen vorhandenen Fallback ersetzt wurde.
public struct DiscoverGroupSelectionResolution: Sendable, Equatable {
    public let selected: ChannelGroupSummary?
    public let shouldPersist: Bool

    public init(selected: ChannelGroupSummary?, shouldPersist: Bool) {
        self.selected = selected
        self.shouldPersist = shouldPersist
    }
}

/// Wählt für eine bereits auf Quelle und Inhaltstyp begrenzte Gruppenliste die Entdecken-Gruppe.
public enum DiscoverGroupSelectionResolver {
    public static func resolve(
        available: [ChannelGroupSummary],
        stored: DiscoverGroupSelectionState
    ) -> DiscoverGroupSelectionResolution {
        resolve(
            available: available,
            stored: stored,
            localizedComparison: { $0.localizedStandardCompare($1) }
        )
    }

    /// Test-Seam für den seltenen `.orderedSame`-Fall einer lokalisierten natürlichen Sortierung.
    static func resolve(
        available: [ChannelGroupSummary],
        stored: DiscoverGroupSelectionState,
        localizedComparison: (String, String) -> ComparisonResult
    ) -> DiscoverGroupSelectionResolution {
        guard !available.isEmpty else {
            return DiscoverGroupSelectionResolution(selected: nil, shouldPersist: false)
        }

        if case let .selected(groupTitle) = stored,
            let selected = available.first(where: { $0.groupTitle == groupTitle }) {
            return DiscoverGroupSelectionResolution(selected: selected, shouldPersist: false)
        }

        let fallback = largestGroup(in: available, localizedComparison: localizedComparison)
        return DiscoverGroupSelectionResolution(selected: fallback, shouldPersist: fallback != nil)
    }

    /// Der Fallback-Gewinner nach der unten beschriebenen Ordnung.
    ///
    /// Aus `resolve` herausgezogen (B-786 Teil 1), weil `resolveList` in
    /// `DiscoverGroupSelectionList.swift` **denselben** Fallback braucht — eine Liste, deren
    /// Einträge alle weggefallen sind, muss dieselbe Gruppe einsetzen wie eine nie getroffene
    /// Wahl. Zwei Kopien dieser Ordnung würden garantiert auseinanderlaufen.
    /// Reine Umstellung, kein Verhaltensunterschied.
    static func largestGroup(
        in available: [ChannelGroupSummary],
        localizedComparison: (String, String) -> ComparisonResult
    ) -> ChannelGroupSummary? {
        // Eine Erwachsenen-Kategorie wird nie von selbst zur Startkategorie — bei einem der
        // Testanbieter war sie mit rund 15.000 Titeln die größte und stand nach dem ersten
        // Import auf der Bühne (Gerätebefund 2026-10-13). Besteht die Quelle nur aus solchen
        // Kategorien, bleibt es bei der bisherigen Ordnung; von Hand wählbar bleibt alles.
        let unsuspicious = available.filter { !AdultGroupClassifier.isAdult($0) }
        return (unsuspicious.isEmpty ? available : unsuspicious)
            .max { isOrderedBefore($0, $1, localizedComparison: localizedComparison) }
    }

    /// `max(by:)`-Ordnung wie Home bisher: Anzahl absteigend, dann alphabetisch früher,
    /// benannte Gruppen vor „Ohne Gruppe".
    private static func isOrderedBefore(
        _ lhs: ChannelGroupSummary,
        _ rhs: ChannelGroupSummary,
        localizedComparison: (String, String) -> ComparisonResult
    ) -> Bool {
        if lhs.channelCount != rhs.channelCount { return lhs.channelCount < rhs.channelCount }
        switch (lhs.groupTitle, rhs.groupTitle) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (left?, right?):
            switch localizedComparison(left, right) {
            case .orderedAscending: return false
            case .orderedDescending: return true
            case .orderedSame: return left > right
            }
        }
    }
}
