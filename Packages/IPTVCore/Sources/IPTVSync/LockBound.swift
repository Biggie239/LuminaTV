import Foundation

/// **Ein Zustand mit der Lese-Epoche, unter der er gelesen wurde** (B-876 PR 7b): die zweite
/// Hälfte des Lesemodells für Flächen, die Kategorien halten (Auswahllisten der Startseite). Wie
/// `HomeRailData` gilt er nur unter der Epoche, für die er gelesen wurde; sonst zeigt die Fläche
/// **synchron** den neutralen Zustand — vor jedem `await` des Neuladens, ohne alten Namen und ohne
/// bedienbare alte Zeile.
///
/// Ohne greifende Sperre ist die Epoche konstant und jeder Zustand zulässig: unverändertes Verhalten.
public struct LockBound<State: Sendable & Equatable>: Sendable, Equatable {
    public private(set) var state: State
    /// `nil` = noch nie unter einer Epoche gelesen.
    public private(set) var epoch: ContentLockEpoch?

    public init(_ state: State) {
        self.state = state
        self.epoch = nil
    }

    /// Ob der gehaltene Zustand unter einer **greifenden** Sperre gelesen wurde. Das ist die Herkunft des
    /// Gezeigten, nicht der jetzige Stand: Nach dem Entsperren bleibt es wahr, bis eine frische Lesung
    /// unter offenem Stand den Zustand ersetzt hat. Sie entscheidet, ob beim Schreiben unsichtbare
    /// gespeicherte Werte erhalten bleiben müssen.
    public var wasReadUnderEnforcingLock: Bool { epoch?.snapshot.isEnforcing ?? false }

    /// Was die Fläche zeigen darf: der Zustand, wenn er unter `current` zulässig ist, sonst `neutral`.
    public func shown(under current: ContentLockEpoch, neutral: State) -> State {
        current.permitsData(builtFor: epoch) ? state : neutral
    }

    /// **Start eines Ladelaufs.** Der Komfort (`keepingContent`: sichtbarer Inhalt bleibt während des
    /// Abgleichs stehen) gilt nur innerhalb **derselben erlaubten** Epoche; sonst wird sofort neutral.
    public mutating func start(
        under current: ContentLockEpoch, neutral: State, keepingContent: (State) -> State
    ) {
        if current.permitsData(builtFor: epoch) {
            state = keepingContent(state)
        } else {
            state = neutral
            epoch = nil
        }
    }

    /// **Abschluss eines Ladelaufs**, der unter `captured` begann. Ein Ergebnis, dessen Epoche nicht mehr
    /// gilt (Wieder-Sperren, Import, später Tick-Lauf), wird verworfen — der Zustand bleibt, wie er ist
    /// (und wird, wenn selbst unzulässig, weiter neutral gezeigt). Sonst übernimmt `merge` das Ergebnis
    /// gegen den **zulässigen** bisherigen Zustand (ein Fehlschlag behält nur zulässigen Inhalt).
    public mutating func finish(
        loaded: State, captured: ContentLockEpoch, under current: ContentLockEpoch, neutral: State,
        merge: (_ loaded: State, _ current: State) -> State
    ) {
        guard current.permitsData(builtFor: captured) else { return }
        let permitted = shown(under: current, neutral: neutral)
        let merged = merge(loaded, permitted)
        // Behält `merge` nur den alten Inhalt (Fehlschlag), bleibt auch dessen Herkunft die alte.
        let retainedOld = merged == permitted && loaded != merged
        state = merged
        if !retainedOld { epoch = captured }
    }
}

/// Die kanonische gespeicherte Liste der Entdecken-Auswahl (B-876 PR 7b).
///
/// Die sichtbare Auswahl ist nur eine **Projektion** des Gespeicherten. Unter greifender Sperre fehlen
/// gesperrte Kategorien in `groups`; ein Umschalten darf sie nicht aus dem Speicher löschen. Deshalb
/// werden bei `preservesHidden` alle gespeicherten Einträge behalten, die nicht sichtbar sind — ohne
/// ihre Namen zu zeigen. Ohne greifende Sperre ist es genau die bisherige Projektion.
public enum DiscoverGroupSelectionCanonical {
    public static func titles(
        groups: [ChannelGroupSummary], stored: DiscoverGroupSelectionListState, preservesHidden: Bool,
        limit: Int = DiscoverRailLimit.perKind
    ) -> [String?] {
        let shown = DiscoverGroupSelectionPresentation.selected(groups: groups, stored: stored, limit: limit)
            .map(\.groupTitle)
        guard preservesHidden, case .selected(let raw) = stored else { return shown }
        let visible = Set(groups.map(\.groupTitle))
        var seen = Set<String?>()
        return raw.filter { title in
            guard seen.insert(title).inserted else { return false }
            return !visible.contains(title) || shown.contains { $0 == title }
        }
    }
}
