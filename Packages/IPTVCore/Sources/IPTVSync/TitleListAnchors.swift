import Foundation
import SwiftData
import IPTVModels

/// **Die Identität eines Titels in einer Liste aus dem Anker** (B-908 P6-1, Plan §30.b A). Eine Liste zeigt einen
/// Titel einmal, wenn mehrere Fassungen desselben Titels in ihr stehen. Welche Karten derselbe Titel sind, sagt
/// **nie die rohe `titleKey` einer Katalogzeile** (sie weiß nichts über die übrigen Zeilen ihres Streams), sondern
/// der Anker: `TitleAnchorCatalog.resolve` und die Zurechnungsregel `TitleMembership.titleKey`. Eine zweite
/// Zurechnungsregel gibt es nicht. Einzige Ausnahme sind M3U-Verzeichniszeilen: Sie haben keinen Stream-Anker, dort
/// gilt die Kennung der Verzeichniszeile unter dem Verzeichnis-Stempel (`directories`).
///
/// **Eine Identität bekommt nur ein Stream, der im freien Deck seines Titels stünde** (Plan Grundsatz 5):
/// - Betriebsart, Art und „alles gesperrt" entscheiden **vor der ersten Abfrage**: aus, `.live` und
///   `.lockEverything` heißen `.none` und kosten keinen Abruf.
/// - Der Kennungs-Stempel der Art wird **vor und nach** den Abrufen gelesen. Nicht aktuell oder abweichend heißt: keine
///   Identitäten (die Kennungsspalte kann halb gefüllt sein, solange `TitleKeyReheal` läuft).
/// - Der Anker muss **streng frei** sein (alle Zeilen des Streams vom Filter erlaubt) und eine eindeutige, nicht
///   leere Kennung tragen. Ein Anker **ohne Katalogzeile** bekommt nie eine Identität, auch ohne greifende Sperre
///   (Plan Abweichung 6): die Liste wertet nichts, was die Detailseite nicht kennt. Deshalb geht die Zurechnung immer
///   mit `enforcing: true` in die Regel.
/// - Die gespeicherte Kennung der Zeile muss zur Kennung des Ankers passen (K1); eine fremde Kennung heißt keine
///   Identität.
///
/// Es gibt **keinen Gesamtdeckel** in diesen Funktionen; jeder Aufrufer nennt seinen eigenen.
public enum TitleListAnchors {
    /// Wer die Sichtbarkeit der Zeile schon geprüft hat.
    public enum Listing: Sendable {
        /// Der Aufrufer hat die Zeile durch seine eigene Sichtbarkeit gefiltert (Suche, Weiterschauen, Bühne, Top Shelf).
        case rowsAreListed
        /// Nur Favoriten: Mindestens eine Zeile des Streams muss die Sichtbarkeitsregel des Decks bestehen
        /// (Ausblendung, `##`, Promo). Die Ausblendungen liest die Funktion in ihrer Klammer.
        case requireListedRow
    }

    /// Eine Zeile, für die eine Identität gesucht wird: ihr Stream und die gespeicherte Kennung der Zeile.
    public struct Row: Sendable, Equatable {
        public let streamID: String
        public let storedTitleKey: String?

        public init(streamID: String, storedTitleKey: String?) {
            self.streamID = streamID
            self.storedTitleKey = storedTitleKey
        }
    }

    /// Das Ergebnis einer eigenen Klammer.
    public struct Reading: Sendable, Equatable {
        /// Je Stream-Kennung die Identität; fehlt sie, ist die Zeile eine eigene Karte auf dem Basisweg.
        public let identities: [String: TitleListIdentity]
        /// Die Generation der Klammer, aus der die Identitäten stammen.
        public let generation: UUID?
        /// Nur bei `.requireListedRow`: die in der Klammer gelesene Menge ausgeblendeter Kategorien.
        public let hiddenMark: Set<HiddenGroupKey>?

        public static let none = Reading(identities: [:], generation: nil, hiddenMark: nil)
    }

    /// Höchstens so viele Stream-Kennungen je Abruf (`TitleAnchorCatalog.chunkSize`).
    static let blockSize = TitleAnchorCatalog.chunkSize

    /// **Zählnaht je Abruf** (nur Tests): `read` ist ein Haken vor jedem Abruf der Auflösung, der Zeilenliste und
    /// jedem Verzeichnis-Block. `directoryWindow` ist eine eigene Eingriffsnaht (zählt keine Abrufe): Sie löst
    /// einmal je Verzeichnis-Durchlauf der Suche aus, sobald der Verzeichnis-Stempel aktuell war und bevor die
    /// Favoriten gelesen werden. Ohne Wert kostet die Naht nichts. Ein Test kann an ihr auch mitten im Lauf eingreifen.
    struct Probe: Sendable {
        var read: (@Sendable () -> Void)?
        var directoryWindow: (@Sendable () -> Void)?
        @TaskLocal static var current: Probe?
    }

    // MARK: - Eigene Klammer

    /// Die Identitäten der Zeilen in **einer eigenen** Klammer (Startseite, Top Shelf).
    public static func channels( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, rows: [Row], sourceID: UUID, kind: ChannelKind,
        locks: ContentLockSnapshot, mode: TitleListMode, listing: Listing
    ) throws -> Reading {
        try channels(
            in: context, rows: rows, sourceID: sourceID, kind: kind, locks: locks, mode: mode,
            listing: listing, generationReader: nil
        )
    }

    /// Mit einspritzbarer Marker-Lesung (Testnaht, s. `ChannelFetch.readConsistently`).
    static func channels( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, rows: [Row], sourceID: UUID, kind: ChannelKind,
        locks: ContentLockSnapshot, mode: TitleListMode, listing: Listing,
        generationReader: ChannelFetch.GenerationReader?
    ) throws -> Reading {
        // Die Wächter, in dieser Reihenfolge, alle vor der ersten Abfrage.
        guard mode.isGrouping else { return .none }
        guard kind != .live else { return .none }
        if case .lockEverything = locks { return .none }
        let read = LockedRead(sourceID: sourceID, kind: kind, locks: locks, generationReader: generationReader)
        return try read.run(in: context) { generation, filter in
            guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context) else {
                return .none
            }
            let hiddenMark = listing == .requireListedRow
                ? try TitleListHiddenMark.read(in: context, sourceIDs: [sourceID]) : nil
            let scope = ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
            let keys = try identities(rows: rows, scope: scope, filter: filter, hiddenKeys: hiddenMark, in: context)
            // Wich der Stempel mitten in der Lesung ab, war die Kennung nicht stabil.
            guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context) else {
                return .none
            }
            let identities = keys.compactMapValues {
                TitleListIdentity(sourceID: sourceID, kind: kind, titleKey: $0)
            }
            return Reading(identities: identities, generation: generation, hiddenMark: hiddenMark)
        }
    }

    // MARK: - In der Klammer des Aufrufers

    /// Die Kennungen der Zeilen **in der Klammer des Aufrufers** (Sucher, Scan, Favoriten-Listing). Generation und
    /// Filter stammen aus ihr; die Funktion öffnet keine eigene Klammer und liest den Stempel nicht — das gehört dem
    /// Aufrufer. Je Block von 50 Streams ein Abruf der Auflösung.
    ///
    /// `hiddenKeys == nil` heißt `.rowsAreListed`. Mit Menge (`.requireListedRow`) kommt je Block ein zweiter Abruf
    /// hinzu: die Zeilen der Streams, von denen mindestens eine die Sichtbarkeitsregel des Decks bestehen muss.
    static func identities(
        rows: [Row], scope: ChannelFetch.Scope, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>?, in context: ModelContext
    ) throws -> [String: String] {
        var unique: [String] = []
        var seen = Set<String>()
        for row in rows where seen.insert(row.streamID).inserted { unique.append(row.streamID) }
        var anchors: [String: TitleStreamAnchor] = [:]
        var listed = Set<String>()
        var index = 0
        while index < unique.count {
            try Task.checkCancellation()
            let block = Array(unique[index..<min(index + blockSize, unique.count)])
            #if DEBUG
            Probe.current?.read?()
            #endif
            anchors.merge(
                try TitleAnchorCatalog.resolve(streamIDs: block, scope: scope, filter: filter, in: context)
            ) { _, new in new }
            if let hiddenKeys {
                #if DEBUG
                Probe.current?.read?()
                #endif
                for row in try ChannelFetch.rowsByStreamIDs(chunk: block, scope: scope, fetch: { try context.fetch($0) })
                where TitleVersionLookup.isVisible(
                    name: row.name, groupTitle: row.groupTitle, sourceID: scope.sourceID, kind: scope.kind,
                    hiddenKeys: hiddenKeys
                ) {
                    listed.insert(row.streamID)
                }
            }
            index += blockSize
        }
        return memberKeys(rows: rows, anchors: anchors, requiresListing: hiddenKeys != nil, listed: listed)
    }

    /// Die Zurechnung je Zeile. Widersprechen sich zwei Zeilen desselben Streams, bekommt der Stream keine Kennung.
    private static func memberKeys(
        rows: [Row], anchors: [String: TitleStreamAnchor], requiresListing: Bool, listed: Set<String>
    ) -> [String: String] {
        var result: [String: String] = [:]
        var dropped = Set<String>()
        for row in rows where !dropped.contains(row.streamID) {
            var key: String?
            if let anchor = anchors[row.streamID], !requiresListing || listed.contains(row.streamID) {
                key = TitleMembership.titleKey(
                    rowKey: row.storedTitleKey, anchor: .present(key: anchor.titleKey, free: anchor.isFree),
                    enforcing: true
                )
            }
            guard let key, !key.isEmpty, result[row.streamID].map({ $0 == key }) ?? true else {
                dropped.insert(row.streamID)
                result[row.streamID] = nil
                continue
            }
            result[row.streamID] = key
        }
        return result
    }

    // MARK: - M3U-Verzeichnis

    /// Das Ergebnis einer eigenen Klammer für das M3U-Verzeichnis (Gegenstück zu `Reading`).
    public struct DirectoryReading: Sendable, Equatable {
        /// Je Verzeichniszeile die Identität; fehlt sie, ist die Zeile eine eigene Karte auf dem Basisweg.
        public let identities: [SeriesDirectoryRef: TitleListIdentity]
        /// Die Generation der Klammer, aus der die Identitäten stammen.
        public let generation: UUID?
        /// Nur bei `.requireListedRow`: die in der Klammer gelesene Menge ausgeblendeter Kategorien.
        public let hiddenMark: Set<HiddenGroupKey>?

        public static let none = DirectoryReading(identities: [:], generation: nil, hiddenMark: nil)
    }

    /// Die Identitäten von Verzeichniszeilen (M3U-Serien) unter dem **Verzeichnis-Stempel**, in einer eigenen Klammer.
    /// Die Kennung ist die der Verzeichniszeile; ohne Zeile, mit gesperrter Gruppe, bei leerer Kennung (und mit
    /// `.requireListedRow` bei nicht sichtbarer Zeile) gibt es keine Identität. Der Stempel wird vor und nach den
    /// Abrufen gelesen. Die Zeilen kommen in Blöcken zu 50 Serien-Kennungen, ein Abruf je Block. Mit
    /// `.requireListedRow` trägt das Ergebnis die in der Klammer gelesene Ausblendungsmenge als Lesemarke.
    public static func directories( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, refs: [SeriesDirectoryRef], sourceID: UUID,
        locks: ContentLockSnapshot, mode: TitleListMode, listing: Listing
    ) throws -> DirectoryReading {
        guard mode.isGrouping else { return .none }
        if case .lockEverything = locks { return .none }
        let read = LockedRead(sourceID: sourceID, kind: .series, locks: locks)
        return try read.run(in: context) { generation, filter in
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context) else {
                return .none
            }
            let hiddenKeys = listing == .requireListedRow
                ? try TitleListHiddenMark.read(in: context, sourceIDs: [sourceID]) : nil
            let result = try directoryIdentities(
                refs: Set(refs), sourceID: sourceID, generation: generation, filter: filter, hiddenKeys: hiddenKeys, in: context
            )
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context) else {
                return .none
            }
            return DirectoryReading(identities: result, generation: generation, hiddenMark: hiddenKeys)
        }
    }

    /// **Die Identitäten von Verzeichniszeilen in der Klammer des Aufrufers** (Generation und Filter stammen aus ihr; Stempel prüft der
    /// Aufrufer): Die Kennung ist die der Verzeichniszeile; ohne Zeile, mit gesperrter Gruppe, bei leerer Kennung (und mit Ausblendungsmenge
    /// bei nicht sichtbarer Zeile) gibt es keine Identität. Die Zeilen kommen in Blöcken zu 50 Serien-Kennungen, ein Abruf je Block. Der eine
    /// Leser für `directories` und die Gruppenlesung (B-908 G1b).
    static func directoryIdentities( // swiftlint:disable:this function_parameter_count
        refs: Set<SeriesDirectoryRef>, sourceID: UUID, generation: UUID?, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>?, in context: ModelContext
    ) throws -> [SeriesDirectoryRef: TitleListIdentity] {
        let wanted = Array(refs.filter { $0.sourceID == sourceID })
        var result: [SeriesDirectoryRef: TitleListIdentity] = [:]
        var index = 0
        while index < wanted.count {
            try Task.checkCancellation()
            let block = Array(wanted[index..<min(index + blockSize, wanted.count)])
            index += blockSize
            #if DEBUG
            Probe.current?.read?()
            #endif
            let rows = try context.fetch(directoryBlock(
                keys: Array(Set(block.map(\.seriesKey))), sourceID: sourceID, generation: generation
            ))
            for row in rows {
                let ref = SeriesDirectoryRef(sourceID: sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey)
                guard block.contains(ref), result[ref] == nil, filter.allows(groupTitle: ref.groupTitle),
                      hiddenKeys.map({ TitleVersionLookup.isVisible(
                          name: row.displayTitle, groupTitle: row.groupTitle, sourceID: sourceID,
                          kind: .series, hiddenKeys: $0
                      ) }) ?? true,
                      let identity = TitleListIdentity(sourceID: sourceID, kind: .series, titleKey: row.titleKey)
                else { continue }
                result[ref] = identity
            }
        }
        return result
    }

    /// Ein Abruf je Block: die Verzeichniszeilen der Serien-Kennungen in der sichtbaren Generation. Die Gruppe ordnet
    /// der Aufrufer in Swift zu (`SeriesDirectoryRef` faltet leere Gruppen).
    static func directoryBlock(
        keys: [String], sourceID: UUID, generation: UUID?
    ) -> FetchDescriptor<CachedSeries> {
        var descriptor = FetchDescriptor<CachedSeries>(predicate: #Predicate<CachedSeries> {
            $0.sourceID == sourceID && $0.generation == generation && keys.contains($0.seriesKey)
        })
        descriptor.includePendingChanges = false
        return descriptor
    }
}
