import Foundation
import SwiftData
import IPTVModels

/// Das Sperr-Urteil **einer** Lese-Klammer (B-876 PR 7a, Schicht B).
///
/// **Die Regel dahinter:** Ein Urteil gehört zu den Zeilen, die in derselben
/// `ChannelFetch.readConsistently`-Klammer gelesen werden, und zu der Generation, die diese Klammer
/// übergibt. Der Filter entsteht deshalb nur mit genau dieser Generation (`make`) und verlässt die
/// Klammer nie — eine Ausschlussmenge, die von ihrer Generation getrennt weiterlebt, ließe sich auf
/// Zeilen aus einer anderen Lesung anwenden (zwei Fehler dieser Art an PR #680).
///
/// Es braucht dafür keine Transaktion: Der Beweis der Klammer (Marker vorher gleich nachher) deckt
/// Gruppenzeilen und Kanalzeilen gemeinsam.
///
/// **Kosten:** Ohne greifende Sperre und ohne den B-838-Schalter liest `make` nichts. Sonst ist es
/// eine Abfrage der Gruppentabelle (eine Zeile je Kategorie, nicht je Kanal) je Klammer — nie je
/// Zeile.
struct GenerationLockFilter: Sendable {
    private enum Mode: Sendable {
        case open
        case everything
        case filtered
    }

    private let mode: Mode
    private let sourceID: UUID
    private let kind: ChannelKind
    private let excludedGroups: Set<HiddenGroupKey>
    private let lockedChannels: Set<LockedChannelKey>

    /// Ohne Urteil: alles ist erlaubt.
    static func open(sourceID: UUID, kind: ChannelKind) -> GenerationLockFilter {
        GenerationLockFilter(mode: .open, sourceID: sourceID, kind: kind, excludedGroups: [], lockedChannels: [])
    }

    private init(
        mode: Mode, sourceID: UUID, kind: ChannelKind,
        excludedGroups: Set<HiddenGroupKey>, lockedChannels: Set<LockedChannelKey>
    ) {
        self.mode = mode
        self.sourceID = sourceID
        self.kind = kind
        self.excludedGroups = excludedGroups
        self.lockedChannels = lockedChannels
    }

    /// Aus **bereits gelesenen** Gruppenzeilen derselben Generation (die Zeilen dürfen leer sein,
    /// wenn die Erkennung nicht gebraucht wird).
    ///
    /// `alsoExcludesRecognizedAdult` ist der B-838-Schalter der Suche: Er wirkt als Vereinigung mit
    /// der Sperre — bei greifender Sperre gewinnt sie über einen ausgeschalteten Schalter, bei
    /// offener Sitzung gilt der Schalter wie bisher (er schließt auch freigegebene Kategorien aus).
    init(
        sourceID: UUID, kind: ChannelKind, groupRows: [CachedChannelGroup],
        locks: ContentLockSnapshot, alsoExcludesRecognizedAdult: Bool
    ) {
        if case .lockEverything = locks {
            self.init(mode: .everything, sourceID: sourceID, kind: kind, excludedGroups: [], lockedChannels: [])
            return
        }
        let adultKeys = AdultGroupKeys.adultKeys(from: groupRows, sourceID: sourceID, kind: kind)
        var excluded = Set<HiddenGroupKey>()
        var channels = Set<LockedChannelKey>()
        if alsoExcludesRecognizedAdult {
            excluded.formUnion(adultKeys.map(ContentLockRules.folded))
        }
        if case .enforced(let list) = locks {
            if case .groups(let groups) = ContentLockRules.effectiveExcludedGroups(
                snapshot: locks, adultKeys: adultKeys
            ) {
                excluded.formUnion(groups)
            }
            channels = list.lockedChannels
        }
        let isOpen = excluded.isEmpty && channels.isEmpty
        self.init(
            mode: isOpen ? .open : .filtered, sourceID: sourceID, kind: kind,
            excludedGroups: excluded, lockedChannels: channels
        )
    }

    /// Bildet den Filter **innerhalb** der Klammer, die `generation` übergibt (nur über
    /// `LockedRead.run`). Liest nur, wenn die Erkennung gebraucht wird; „alles gesperrt" lehnt ohne
    /// Lesung ab. Ein Lesefehler wirft — der Aufrufer behandelt ihn wie jeden anderen Wurf der Klammer
    /// (kein Ergebnis, nie „erlaubt").
    static func make(
        _ read: LockedRead, generation: UUID?, in context: ModelContext
    ) throws -> GenerationLockFilter {
        var rows: [CachedChannelGroup] = []
        switch read.locks {
        case .lockEverything:
            break
        case .off, .unlocked:
            if read.alsoExcludesRecognizedAdult { rows = try groupRows(read, generation, context) }
        case .enforced(let list):
            if read.alsoExcludesRecognizedAdult || list.locksRecognizedAdult {
                rows = try groupRows(read, generation, context)
            }
        }
        return GenerationLockFilter(
            sourceID: read.sourceID, kind: read.kind, groupRows: rows, locks: read.locks,
            alsoExcludesRecognizedAdult: read.alsoExcludesRecognizedAdult
        )
    }

    private static func groupRows(
        _ read: LockedRead, _ generation: UUID?, _ context: ModelContext
    ) throws -> [CachedChannelGroup] {
        try context.fetch(ChannelGroupFetch.ofSource(
            sourceID: read.sourceID, kind: read.kind, generation: generation
        ))
    }

    /// Eine Kategorie ist erlaubt. Ein leerer Titel ist derselbe Eimer wie `nil`.
    func allows(groupTitle: String?) -> Bool {
        switch mode {
        case .open: return true
        case .everything: return false
        case .filtered:
            let key = HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: groupTitle)
            return !excludedGroups.contains(ContentLockRules.folded(key))
        }
    }

    /// Eine Zeile ist erlaubt: ihre Kategorie ist erlaubt und der Sender nicht einzeln gesperrt.
    func allows(streamID: String, groupTitle: String?) -> Bool {
        guard allows(groupTitle: groupTitle) else { return false }
        guard mode == .filtered, !lockedChannels.isEmpty else { return true }
        return !lockedChannels.contains(LockedChannelKey(sourceID: sourceID, kind: kind, streamID: streamID))
    }
}

/// **Eine gesperrte Lesung einer (Quelle × Art)** (B-876 PR 7a): der einzige Weg, auf dem ein
/// Sperr-Urteil entsteht. `run` öffnet die Konsistenz-Klammer und bildet den Filter **darin**, aus
/// der Generation, die die Klammer übergibt — Zeilen und Urteil können nicht aus verschiedenen
/// Lesungen stammen, solange die Zeilen im Rumpf gelesen werden.
struct LockedRead: Sendable {
    let sourceID: UUID
    let kind: ChannelKind
    let locks: ContentLockSnapshot
    /// B-838: der Suchschalter, der als Vereinigung mit der Sperre wirkt.
    var alsoExcludesRecognizedAdult = false
    /// Testnaht der Marker-Lesung (`ChannelFetch.readConsistently`); `nil` = die echte Lesung.
    var generationReader: ChannelFetch.GenerationReader?

    func run<Result>(
        in context: ModelContext,
        _ body: (_ generation: UUID?, _ filter: GenerationLockFilter) throws -> Result
    ) throws -> Result {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: context, generationReader: generationReader
        ) { generation in
            try body(generation, GenerationLockFilter.make(self, generation: generation, in: context))
        }
    }
}
