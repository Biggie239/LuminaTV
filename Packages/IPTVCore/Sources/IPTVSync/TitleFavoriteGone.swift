import Foundation
import SwiftData
import IPTVModels

/// **Die Anker einer entfernten Fassung** (B-908 P6-7a, Plan §30.q.1): Favoritenzeilen, deren Anker **keine Katalogzeile**
/// mehr führt, aber die Kennung des Titels tragen. Der Anbieter hat „Dune 4K“ aus dem Katalog genommen, der Stern liegt
/// noch dort; für den Titel „Dune“ zählt er weiter.
///
/// **Ein fremder Wert.** Die Menge entsteht nur in `TitleFavoriteGoneRead` (Quelltext-Wächter: außer `.none` kein
/// Initialisierer außerhalb dieser Datei), in der Klammer ihres Aufrufers, und trägt Quelle, Art, Kennung und Generation
/// dieser Klammer. Sie wirkt nur auf ein Deck gleicher Kennung und Generation (`applies(to:)`).
///
/// **Der Schutz unter Sperre sitzt nicht in der Regel**, sondern an drei Stellen: der Leser liefert unter `.enforced` und
/// `.lockEverything` `.none` (ohne Abfrage), es gibt keinen anderen Weg zu einem Wert, und jeder Halter trägt eine Erfassung
/// mit Sperrzähler. `TitleFavoriteMembership` hat keinen Sperr-Eingang.
public struct TitleFavoriteGone: Sendable, Equatable {
    public let sourceID: UUID?
    public let kind: ChannelKind?
    public let titleKey: String?
    public let generation: UUID?
    /// Stream-Anker ohne Katalogzeile (Film, Xtream-Serie).
    public let streams: Set<String>
    /// Verzeichnis-Anker ohne Verzeichniszeile (M3U-Serie).
    public let directories: Set<SeriesDirectoryRef>

    /// Keine Aussage: gehört zu keinem Deck.
    public static let none = TitleFavoriteGone(
        sourceID: nil, kind: nil, titleKey: nil, generation: nil, streams: [], directories: []
    )

    public var isEmpty: Bool { streams.isEmpty && directories.isEmpty }

    fileprivate init(
        sourceID: UUID?, kind: ChannelKind?, titleKey: String?, generation: UUID?,
        streams: Set<String>, directories: Set<SeriesDirectoryRef>
    ) {
        self.sourceID = sourceID
        self.kind = kind
        self.titleKey = titleKey
        self.generation = generation
        self.streams = streams
        self.directories = directories
    }

    /// Ob die Menge zu genau diesem Deck gehört: Quelle, Art, Kennung und Generation gleich. `.none` gehört zu keinem.
    public func applies(to deck: TitleFavoriteDeck) -> Bool {
        guard let sourceID, let kind, let titleKey else { return false }
        return sourceID == deck.sourceID && kind == deck.kind && titleKey == deck.titleKey && generation == deck.generation
    }

    var anchors: Set<TitleFavoriteAnchor> {
        Set(streams.map(TitleFavoriteAnchor.stream)).union(directories.map(TitleFavoriteAnchor.directory))
    }
}

/// **Der einzige Leser der entfernten Anker** (B-908 P6-7a, Plan §30.q.1 A). Er läuft **in der Klammer des Aufrufers**
/// (`LockedRead`), nie in einer eigenen, und baut keine zweite Zurechnungsregel: Kandidaten sind **alle** Favoritenzeilen
/// von Quelle und Art (kein Prädikat auf die Kennung), der Vorfilter ist `TitleFavoriteMembership.storedKeyClaimsGone`, die
/// Ankerform bestimmt `TitleFavoriteMembership.anchor(of:in:)`.
///
/// - **Fehlt = entfernt.** Ein Stream-Anker ohne Katalogzeile in der Generation der Klammer (`TitleAnchorCatalog.resolve`, in
///   Blöcken zu 50); ein Verzeichnis-Anker ohne Verzeichniszeile (`SeriesFetch.byIdentity`). Eine vorhandene, aber gesperrte
///   oder ausgeblendete Fassung ist **nicht** entfernt (F-12: wandert eine M3U-Serie in eine andere Gruppe, ist die alte
///   Identität entfernt, solange keine Zeile sie führt).
/// - **Eigener Stand bei Zweifel.** Gehört die Klammer nicht zur Generation des Decks, ist der Stempel der Art nicht
///   aktuell oder wechselt während der Lesung, oder läuft die Verzeichnis-Heilung noch, ist das Ergebnis `.none`; ein Lesefehler
///   wirft (der Aufrufer behandelt ihn wie jeden Wurf der Klammer).
enum TitleFavoriteGoneRead {
    /// Höchstens so viele Stream-Kennungen je Abruf (wie `TitleAnchorCatalog`).
    static let blockSize = TitleAnchorCatalog.chunkSize

    static func read(deck: TitleFavoriteDeck, scope: ChannelFetch.Scope, in context: ModelContext) throws -> TitleFavoriteGone {
        guard scope.activeGeneration == deck.generation, !deck.titleKey.isEmpty else { return .none }
        guard try isTrustworthy(deck, in: context) else { return .none }
        let sourceID = deck.sourceID
        let kindRaw = deck.kind.rawValue
        note(.favoriteRows)
        var descriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        let present = deck.anchors
        var streamIDs: [String] = []
        var refs: [SeriesDirectoryRef] = []
        var seen = Set<TitleFavoriteAnchor>()
        for row in try context.fetch(descriptor) where TitleFavoriteMembership.storedKeyClaimsGone(row.titleKey, titleKey: deck.titleKey) {
            guard let anchor = TitleFavoriteMembership.anchor(of: row, in: deck), !present.contains(anchor),
                  seen.insert(anchor).inserted else { continue }
            switch anchor {
            case .stream(let streamID): streamIDs.append(streamID)
            case .directory(let ref): refs.append(ref)
            }
        }
        let streams = try goneStreams(streamIDs, scope: scope, in: context)
        let directories = try goneDirectories(refs, scope: scope, in: context)
        guard try isTrustworthy(deck, in: context) else { return .none }
        return TitleFavoriteGone(
            sourceID: sourceID, kind: deck.kind, titleKey: deck.titleKey, generation: scope.activeGeneration,
            streams: streams, directories: directories
        )
    }

    /// Stream-Anker, für die der Katalog keine Zeile führt. Ein Abruf je Block; `resolve` nimmt nur, was da ist. Jeder Block kostet einen
    /// Abruf im `budget` der Lesung (`resolve` liest höchstens 50 Kennungen je Abruf, also genau einen).
    static func goneStreams(
        _ ids: [String], scope: ChannelFetch.Scope, budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> Set<String> {
        var gone = Set<String>()
        var index = 0
        while index < ids.count {
            try Task.checkCancellation()
            let block = Array(ids[index..<min(index + blockSize, ids.count)])
            index += blockSize
            try budget.charge(.anchorRound)
            note(.streamBlock)
            try failIfRequested(.streamBlock)
            let resolved = try TitleAnchorCatalog.resolve(
                streamIDs: block, scope: scope, filter: .open(sourceID: scope.sourceID, kind: scope.kind), in: context
            )
            gone.formUnion(block.filter { resolved[$0] == nil })
        }
        return gone
    }

    /// Ohne gereichtes Budget (bis die Gruppenlesung das ihre führt): ein frisches Budget für diesen einen Aufruf.
    static func goneStreams(_ ids: [String], scope: ChannelFetch.Scope, in context: ModelContext) throws -> Set<String> {
        var budget = TitleGoneBudget()
        return try goneStreams(ids, scope: scope, budget: &budget, in: context)
    }

    /// Verzeichnis-Anker, für die keine Verzeichniszeile der Generation steht (gleiche Gruppenfaltung wie überall). **Je Anker ein
    /// Abruf** über die Identität (`SeriesFetch.byIdentity`, Index `[sourceID, generation, groupTitle, …]`): Der Blockabruf über
    /// `seriesKey` hat keinen Index und läse den Streifen der Quelle (Messung G1a, Schritt 0: nicht tragend). Jeder Abruf kostet im `budget`.
    static func goneDirectories(
        _ refs: [SeriesDirectoryRef], scope: ChannelFetch.Scope, budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> Set<SeriesDirectoryRef> {
        var gone = Set<SeriesDirectoryRef>()
        let seriesScope = SeriesFetch.Scope(sourceID: scope.sourceID, activeGeneration: scope.activeGeneration)
        for ref in refs {
            try Task.checkCancellation()
            try budget.charge(.directoryBlock)
            note(.directoryLookup)
            try failIfRequested(.directoryLookup)
            var descriptor = SeriesFetch.byIdentity(scope: seriesScope, seriesKey: ref.seriesKey, groupTitle: ref.groupTitle)
            descriptor.includePendingChanges = false
            if try context.fetch(descriptor).isEmpty { gone.insert(ref) }
        }
        return gone
    }

    /// Ohne gereichtes Budget (bis die Gruppenlesung das ihre führt): ein frisches Budget für diesen einen Aufruf.
    static func goneDirectories(
        _ refs: [SeriesDirectoryRef], scope: ChannelFetch.Scope, in context: ModelContext
    ) throws -> Set<SeriesDirectoryRef> {
        var budget = TitleGoneBudget()
        return try goneDirectories(refs, scope: scope, budget: &budget, in: context)
    }

    /// **Die erste freie, gelistete Fassung je Kennung** (B-908 P6-7c-1a, Plan §30.q.1 C Punkt 4; seit G1a Plan §30.r.3): dieselbe Rechnung wie
    /// `readDeck` — sie liegt in `TitleFreeVersionScan` (Fassungen in Blöcken zu 50, Anker in Runden, Einzelweg nur für unbewiesene
    /// Kennungen) und wird hier nur gelesen: Eine Kennung ohne `present` hat keinen Eintrag (L-35). Alle Abrufe kosten im `budget`.
    static func firstFreeVersions( // swiftlint:disable:this function_parameter_count
        keys: [String], scope: ChannelFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> [String: CachedChannelSnapshot] {
        try TitleFreeVersionScan.scan(
            keys: keys, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, in: context
        ).compactMapValues { proof in
            if case .present(_, let snapshot) = proof { snapshot } else { nil }
        }
    }

    /// Ohne gereichtes Budget (bis die Gruppenlesung das ihre führt): ein frisches Budget für diesen einen Aufruf.
    static func firstFreeVersions(
        keys: [String], scope: ChannelFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        in context: ModelContext
    ) throws -> [String: CachedChannelSnapshot] {
        var budget = TitleGoneBudget()
        return try firstFreeVersions(keys: keys, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, in: context)
    }

    /// Das Gegenstück für das M3U-Verzeichnis: Die Fassungen sind die Verzeichniszeilen der Kennung (das Deck hat keine
    /// Anker-Auflösung); die erste in Playlist-Reihenfolge vertritt. Die Rechnung liegt in `TitleFreeVersionScan.scanDirectories`.
    static func firstFreeDirectories( // swiftlint:disable:this function_parameter_count
        keys: [String], scope: SeriesFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        budget: inout TitleGoneBudget, in context: ModelContext
    ) throws -> [String: CachedSeriesSnapshot] {
        try TitleFreeVersionScan.scanDirectories(
            keys: keys, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, in: context
        )
    }

    /// Ohne gereichtes Budget (bis die Gruppenlesung das ihre führt): ein frisches Budget für diesen einen Aufruf.
    static func firstFreeDirectories(
        keys: [String], scope: SeriesFetch.Scope, filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>,
        in context: ModelContext
    ) throws -> [String: CachedSeriesSnapshot] {
        var budget = TitleGoneBudget()
        return try firstFreeDirectories(keys: keys, scope: scope, filter: filter, hiddenKeys: hiddenKeys, budget: &budget, in: context)
    }

    /// Ob der Katalog der Art für Kennungen **und**, bei der M3U-Serie, für das Verzeichnis belastbar ist: Stempel aktuell
    /// und keine Verzeichnis-Heilung offen (F-9). Eine offene Heilung baut das Verzeichnis neu auf; ein Anker, den es heute
    /// nicht führt, wäre dann nicht „entfernt“, sondern noch nicht neu gebaut.
    private static func isTrustworthy(_ deck: TitleFavoriteDeck, in context: ModelContext) throws -> Bool {
        note(.stamp)
        switch deck {
        case .stream(let stream):
            return try ChannelFetch.hasCurrentTitleKeys(sourceID: stream.scope.sourceID, kind: stream.scope.kind, in: context)
        case .directory(let directory):
            let sourceID = directory.entry.sourceID
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context) else { return false }
            return try !directoryHealPending(sourceID: sourceID, in: context)
        }
    }

    /// Dieselbe Frage wie `ChannelCacheRepository.needsSeriesDirectoryHeal` (Stempel der Ableitung kleiner als
    /// `SeriesGrouping.derivationVersion`, fehlender Stempel gilt als 0), hier ohne den Aktor des Katalogs; ein Vertragstest
    /// hält beide gegeneinander.
    static func directoryHealPending(sourceID: UUID, in context: ModelContext) throws -> Bool {
        let descriptor = FetchDescriptor<CachedSeriesDerivation>(predicate: #Predicate { $0.sourceID == sourceID })
        return (try context.fetch(descriptor).first?.version ?? 0) < SeriesGrouping.derivationVersion
    }

    // MARK: - Zählnaht (nur Tests)

    /// Die Lesungen des Lesers, die die Zählnaht meldet. `versionKey` und `anchorResolve` zählen je **Kennung** bzw. je aufgelöster
    /// Zeile (nicht je Abruf); die Abrufe zählen `versionBlock`, `anchorRound`, `directoryBlock` und `singlePath` (G1a), `retry` die
    /// Wiederholung der Klammer (Gruppenlesung, G1b).
    enum Step: Sendable, Equatable {
        case stamp, favoriteRows, streamBlock, directoryLookup, versionKey, anchorResolve
        case versionBlock, anchorRound, directoryBlock, singlePath, retry
    }

    #if DEBUG
    struct Probe: Sendable {
        var read: (@Sendable (Step) -> Void)?
        /// Lässt den Teil an diesem Schritt scheitern (nur Tests, GL12).
        var failOn: Step?

        @TaskLocal static var current: Probe?
    }
    #endif

    /// Prüfnaht (nur Tests): wirft am verlangten Schritt, sonst nichts.
    static func failIfRequested(_ step: Step) throws {
        #if DEBUG
        if Probe.current?.failOn == step { throw GoneProbeFailure() }
        #endif
    }

    struct GoneProbeFailure: Error {}

    static func note(_ step: Step) {
        #if DEBUG
        Probe.current?.read?(step)
        #endif
    }
}
