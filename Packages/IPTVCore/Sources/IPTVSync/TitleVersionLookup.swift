import Foundation
import SwiftData
import IPTVModels

/// **Die Fassungen eines Titels** (B-908, Plan 4.1 und Abschnitt 7) — der einzige Lesezugang, der
/// über die Titel-Kennung gruppiert. Alles in **einer** `LockedRead.run`-Klammer: Zeilen und
/// Sperr-Urteil stammen aus derselben Lesung und derselben Generation.
///
/// **Reihenfolge der Filter** (Plan 4.1): Sperre, ausgeblendete Kategorie, `##`-Kategorie,
/// Promo-Titel — über dieselben Helfer wie die Suche (`ContentLockSnapshot`/`GenerationLockFilter`,
/// `HiddenGroupKey`, `ChannelGroupVisibility`, `ChannelTitleFilter`). Je Stream-Kennung erscheint
/// eine Fassung (die erste erlaubte Zeile in Playlist-Reihenfolge); Deckel `versionCap`.
///
/// **Eine Zeilenliste (B-908 §20, Nutzerentscheid D1).** Die Liste urteilt **je Zeile** über die
/// eigene Kategorie und die eigene Einzelsperre, mit dem Filter der Klammer — wie das Raster, die
/// Suche und die Trend-Fassungen. Das Eintrags-Urteil „gesperrt, sobald **eine** Zeile der
/// Stream-Kennung gesperrt ist" liegt beim Tor (`ContentLockResolver`) und nicht hier.
///
/// **Schutzbedingung:** Jede gelieferte Zeile stammt aus der Generation der Klammer, und das Urteil
/// über genau diese Zeile fiel mit dem Filter derselben Klammer. Ausgegeben werden nur Felder der
/// **erlaubten** Zeile; Name, Bild oder Kategorie einer gesperrten Zeile derselben Stream-Kennung
/// werden nie gelesen. Eine Fassung, deren eigene Zeile erlaubt ist, deren Stream aber zusätzlich in
/// einer gesperrten Kategorie derselben Art steht, erscheint also in der Liste — beim Öffnen sperrt
/// das Tor genau dieses Ziel. Dieselbe Adresse in einer anderen Art bleibt wie überall sonst
/// sichtbar (Sperren gelten je Art, Nutzerentscheid D2).
///
/// **Verbraucher:** Die Liste dient nur der **Anzeige und Auswahl**. „In der Liste" heißt nie „für
/// Änderungen frei": Titelweite Schreibaktionen (§19 K3, Grenzliste 23–24) und Zählungen, die auf
/// gesperrte Inhalte schließen ließen, brauchen weiter das strenge Eintrags-Urteil des Resolvers.
///
/// **Alphabet der Eingaben des Urteils** (§20.3, mit den Präzisierungen A6):
/// - **E1** Sperrstand (`locks`), vom Aufrufer unter `LockBound` zu halten.
/// - **E3** Generationsmarker der Art — gelesen über die eine Zeilenwahl `SourceMetaSelection`
///   (B-939: jüngste Meta-Zeile mit Marker der Art, sonst jüngste; bei Gleichstand kleinste
///   Marker-UUID; `ChannelFetch.activeGeneration`). Er ändert sich auch durch das **Anlegen** einer
///   Meta-Zeile und durch die Zusammenführung doppelter Zeilen (`consolidatedSourceMeta`) nur dann
///   nicht, wenn sie dieselbe Wahl trifft — das tut sie. Die Klammer (Marker vorher gleich nachher,
///   höchstens dreimal) trägt; beide Leser nutzen dieselbe Wahl, die Reihenfolge ist ohne Belang.
/// - **E4** Stempel der Titel-Kennung (gleiche Meta-Zeile): bestimmt „leer oder gruppiert".
/// - **E6** Kandidatenzeilen der aktiven Generation (`byTitleKeys`).
/// - **E7** Gruppenzeilen der aktiven Generation für die Erwachsenen-Erkennung — das **Mehrheitsurteil**
///   (`adultChannelCount * 2 > channelCount`) und der Schalter `alsoExcludesRecognizedAdult` des
///   Filters (hier aus). Die Heiler tauschen sie in einem Speichervorgang aus (F1a), Quellenlöschung
///   und Reset räumen erst Marker und Zeilen, dann Gruppen (A1).
/// - **E9** ausgeblendete Kategorien (Parameter), `##`-Kategorie, Promo-Titel: Sichtbarkeit, kein
///   Sperr-Urteil.
/// - **Keine Eingabe dieser Liste mehr:** der Quellentyp (E5), das Importfenster (E10, Nutzerentscheid
///   D3: kein „während eines Imports leer"), der Reset (E11: er löscht Marker und Zeilen vor den
///   Gruppen, also nur weniger Zeilen) und die Zweitzeilen anderer Arten (E12, Entscheid D2).
///
/// **„Alles gesperrt"** (`.lockEverything`) liefert leer, ohne Abfrage. Ist der Kennungs-Stempel der
/// Quelle für die Art nicht aktuell, gilt sie als nicht zusammengefasst: leer.
public enum TitleVersionLookup {
    /// Welcher Titel gesucht wird: (Quelle, Art, Kennung) — die Identität eines Titels (Plan 3.1).
    /// Ein Wert statt dreier benachbarter Parameter, die sich an der Aufrufstelle vertauschen ließen.
    public struct Scope: Sendable, Equatable {
        public let sourceID: UUID
        public let kind: ChannelKind
        public let titleKey: String

        public init(sourceID: UUID, kind: ChannelKind, titleKey: String) {
            self.sourceID = sourceID
            self.kind = kind
            self.titleKey = titleKey
        }
    }

    /// Obergrenze der gelieferten Fassungen (Plan 4.1, wie der Trend-Abgleich).
    public static let versionCap = 24
    /// Seitengröße der gedeckelten Abfrage (`ChannelFetch.byTitleKeys`).
    static let pageSize = 100
    /// Höchstens so viele Zeilen werden insgesamt untersucht — auch wenn Sperre und Ausblendung
    /// jede Seite leerfiltern, endet die Suche (Regel 7).
    static let scanCap = 1000

    /// Die erlaubten Fassungen eines Films oder einer Xtream-Serie in Playlist-Reihenfolge. Die Art
    /// `.live` und eine leere Kennung liefern leer.
    public static func versions(
        in context: ModelContext, scope title: Scope,
        hiddenKeys: Set<HiddenGroupKey>, locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        try versions(
            in: context, scope: title, hiddenKeys: hiddenKeys, locks: locks, generationReader: nil
        )
    }

    /// Mit einspritzbarer Marker-Lesung (Testnaht, s. `ChannelFetch.readConsistently`).
    static func versions(
        in context: ModelContext, scope title: Scope,
        hiddenKeys: Set<HiddenGroupKey>, locks: ContentLockSnapshot,
        generationReader: ChannelFetch.GenerationReader?
    ) throws -> [CachedChannelSnapshot] {
        let (sourceID, kind, titleKey) = (title.sourceID, title.kind, title.titleKey)
        guard kind != .live, !titleKey.isEmpty else { return [] }
        // „Alles gesperrt": keine Abfrage.
        if case .lockEverything = locks { return [] }
        let read = LockedRead(
            sourceID: sourceID, kind: kind, locks: locks, generationReader: generationReader
        )
        return try read.run(in: context) { generation, filter in
            // Der Stempel gehört dem Aufrufer; der Rumpf liest nur Zeilen.
            guard try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context) else {
                return []
            }
            return try versionRows(
                in: context, scope: title, generation: generation, filter: filter, hiddenKeys: hiddenKeys
            )
        }
    }

    /// **Der Rumpf der Fassungsliste**, herausgezogen, damit der Deck-Leser (B-908 P4a) ihn **in seiner
    /// eigenen** `LockedRead`-Klammer wiederverwendet: dieselben Zeilen, derselbe Filter, dieselbe
    /// Generation. Verhalten unverändert; der Aufrufer hält die Klammer (`generation` und `filter`
    /// stammen aus ihr) und prüft Art, Kennung und den Kennungs-Stempel — der Rumpf liest nur Zeilen.
    /// Seit P6-7c-1a der Einzelaufruf des Bündels (siehe unten).
    static func versionRows(
        in context: ModelContext, scope title: Scope, generation: UUID?, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>
    ) throws -> [CachedChannelSnapshot] {
        try versionRows(
            in: context, sourceID: title.sourceID, kind: title.kind, titleKeys: [title.titleKey],
            generation: generation, filter: filter, hiddenKeys: hiddenKeys
        )[title.titleKey] ?? []
    }

    /// **Das Bündel** (B-908 P6-7c-1a, Plan §30.q.1 C, Entscheid „gebündelter Deck-Leser“): die Fassungen **mehrerer** Kennungen in
    /// der Klammer des Aufrufers. Je Kennung genau die Einzelabfrage über den Index (`byTitleKeys` mit **einer** Kennung — ein `IN`
    /// mit mehreren Werten wählte ohne Statistik den Generationsstreifen, B-934); gebündelt sind Klammer, Stempel, Ausblendungen
    /// und die Auflösung der Anker des Aufrufers, nicht die Abfrage. Der Einzelaufruf (`versionRows(scope:)`) ruft das Bündel mit
    /// genau einer Kennung; es gibt nur diese eine Rechnung. Leere und doppelte Kennungen fallen weg.
    static func versionRows( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, sourceID: UUID, kind: ChannelKind, titleKeys: [String], generation: UUID?,
        filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>, onQuery: () -> Void = {}
    ) throws -> [String: [CachedChannelSnapshot]] {
        var result: [String: [CachedChannelSnapshot]] = [:]
        for titleKey in titleKeys where !titleKey.isEmpty && result[titleKey] == nil {
            result[titleKey] = try versionRows(
                in: context, sourceID: sourceID, kind: kind, titleKey: titleKey, generation: generation, filter: filter,
                hiddenKeys: hiddenKeys, onQuery: onQuery
            )
        }
        return result
    }

    private static func versionRows( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, sourceID: UUID, kind: ChannelKind, titleKey: String, generation: UUID?,
        filter: GenerationLockFilter, hiddenKeys: Set<HiddenGroupKey>, onQuery: () -> Void
    ) throws -> [CachedChannelSnapshot] {
        let scope = ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
        var result: [CachedChannelSnapshot] = []
        var seenStreamIDs = Set<String>()
        var offset = 0
        while result.count < versionCap, offset < scanCap {
            try Task.checkCancellation()
            onQuery()
            let rows = try context.fetch(ChannelFetch.byTitleKeys(
                chunk: [titleKey], scope: scope,
                page: ChannelFetch.Page(limit: pageSize, offset: offset)
            ))
            for row in rows where result.count < versionCap {
                // Das Urteil fällt über genau diese Zeile; die Kopie entsteht erst danach.
                guard isVisible(
                    name: row.name, groupTitle: row.groupTitle, sourceID: sourceID, kind: kind,
                    hiddenKeys: hiddenKeys
                ), filter.allows(streamID: row.streamID, groupTitle: folded(row.groupTitle)),
                      seenStreamIDs.insert(row.streamID).inserted
                else { continue }
                result.append(CachedChannelSnapshot(copying: row))
            }
            offset += rows.count
            if rows.count < pageSize { break }
        }
        return result
    }

    /// Die erlaubten Fassungen einer M3U-Serie (Verzeichniszeilen). Das Verzeichnis kennt nur die
    /// Kategorie-Sperre, keine Einzelsperre eines Streams, und keine Stream-Kennung, die in mehreren
    /// Zeilen steht. Jede Zeile ist eine Gruppe-Serie-Identität; das Urteil fällt je Zeile.
    public static func seriesDirectoryVersions(
        in context: ModelContext, scope title: Scope,
        hiddenKeys: Set<HiddenGroupKey>, locks: ContentLockSnapshot
    ) throws -> [CachedSeriesSnapshot] {
        let (sourceID, titleKey) = (title.sourceID, title.titleKey)
        guard !titleKey.isEmpty else { return [] }
        if case .lockEverything = locks { return [] }
        let read = LockedRead(sourceID: sourceID, kind: .series, locks: locks)
        return try read.run(in: context) { generation, filter in
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context) else {
                return []
            }
            return try directoryRows(
                in: context, scope: title, generation: generation, filter: filter, hiddenKeys: hiddenKeys
            )
        }
    }

    /// **Der Rumpf der Verzeichnis-Fassungsliste**, herausgezogen, damit der Verzeichnis-Deck-Leser (B-908 P4c-2)
    /// ihn in seiner eigenen `LockedRead`-Klammer wiederverwendet (Muster `versionRows`). Verhalten unverändert; der
    /// Aufrufer hält die Klammer und prüft den Stempel — der Rumpf liest nur Zeilen.
    static func directoryRows(
        in context: ModelContext, scope title: Scope, generation: UUID?, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>
    ) throws -> [CachedSeriesSnapshot] {
        try directoryRows(
            in: context, sourceID: title.sourceID, titleKeys: [title.titleKey], generation: generation, filter: filter,
            hiddenKeys: hiddenKeys
        )[title.titleKey] ?? []
    }

    /// Das Bündel der Verzeichniszeilen (wie `versionRows(titleKeys:)`: je Kennung eine indizierte Einzelabfrage in der Klammer
    /// des Aufrufers; der Einzelaufruf ruft es mit einer Kennung).
    static func directoryRows( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, sourceID: UUID, titleKeys: [String], generation: UUID?, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>, onQuery: () throws -> Void = {}
    ) throws -> [String: [CachedSeriesSnapshot]] {
        var result: [String: [CachedSeriesSnapshot]] = [:]
        for titleKey in titleKeys where !titleKey.isEmpty && result[titleKey] == nil {
            result[titleKey] = try directoryRows(
                in: context, sourceID: sourceID, titleKey: titleKey, generation: generation, filter: filter, hiddenKeys: hiddenKeys,
                onQuery: onQuery
            )
        }
        return result
    }

    private static func directoryRows( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, sourceID: UUID, titleKey: String, generation: UUID?, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>, onQuery: () throws -> Void
    ) throws -> [CachedSeriesSnapshot] {
        try visibleDirectoryRows(
            in: context, sourceID: sourceID, titleKey: titleKey, generation: generation, filter: filter, hiddenKeys: hiddenKeys,
            limit: versionCap, onQuery: onQuery
        ).map { row in
            CardBuildProbe.noteBuilt()
            return CachedSeriesSnapshot(
                sourceID: row.sourceID, groupTitle: row.groupTitle, seriesKey: row.seriesKey,
                displayTitle: row.displayTitle, sortKey: row.sortTitle, logoURL: row.logoURL,
                episodeCount: row.episodeCount, firstSeenAt: row.firstSeenAt, plot: row.plot,
                titleKey: row.titleKey
            )
        }
    }

    /// **Die sichtbaren Verzeichniszeilen einer Kennung als Zeilen** (ohne Karten): derselbe paginierte Filter wie die Fassungsliste —
    /// Playlist-Ordnung, Sichtbarkeit, Seitendeckel `scanCap`, `onQuery` vor **jeder** Seite —, nur bis `limit` sichtbare Zeilen. Der
    /// Existenzbeweis der Gruppenlesung braucht die erste (`limit: 1`), die Fassungsliste bis `versionCap`.
    static func visibleDirectoryRows( // swiftlint:disable:this function_parameter_count
        in context: ModelContext, sourceID: UUID, titleKey: String, generation: UUID?, filter: GenerationLockFilter,
        hiddenKeys: Set<HiddenGroupKey>, limit: Int, onQuery: () throws -> Void
    ) throws -> [CachedSeries] {
        let scope = SeriesFetch.Scope(sourceID: sourceID, activeGeneration: generation)
        var result: [CachedSeries] = []
        var offset = 0
        while result.count < limit, offset < scanCap {
            try Task.checkCancellation()
            try onQuery()
            let rows = try context.fetch(SeriesFetch.byTitleKeys(
                chunk: [titleKey], scope: scope,
                page: SeriesFetch.Page(limit: pageSize, offset: offset)
            ))
            for row in rows where result.count < limit {
                guard isVisible(
                    name: row.displayTitle, groupTitle: row.groupTitle, sourceID: sourceID,
                    kind: .series, hiddenKeys: hiddenKeys
                ), filter.allows(groupTitle: folded(row.groupTitle)) else { continue }
                result.append(row)
            }
            offset += rows.count
            if rows.count < pageSize { break }
        }
        return result
    }

    // MARK: - Bausteine

    /// Ein leerer Gruppentitel ist derselbe Eimer wie `nil` (wie `CatalogSearcher.isVisibleEntry`).
    private static func folded(_ groupTitle: String?) -> String? {
        groupTitle.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Anbieter-Ausblendung (`##`), vom Nutzer ausgeblendete Kategorie, Promo-Titel — dieselben
    /// Helfer und dieselbe Form wie `CatalogSearcher.isVisibleEntry`, ohne die Sperre.
    static func isVisible(
        name: String, groupTitle: String?, sourceID: UUID, kind: ChannelKind,
        hiddenKeys: Set<HiddenGroupKey>
    ) -> Bool {
        let group = folded(groupTitle)
        guard ChannelGroupVisibility.isVisibleGroupTitle(group) else { return false }
        guard !hiddenKeys.contains(HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: group)) else {
            return false
        }
        return ChannelTitleFilter.isVisibleChannelTitle(name)
    }
}

extension ChannelCacheRepository {
    /// Die freien Fassungen eines Titels auf dem Kontext dieses Aktors — dünner Einstieg für
    /// Aufrufer ohne eigenen `ModelContext`. Siehe `TitleVersionLookup`.
    public func titleVersions(
        scope: TitleVersionLookup.Scope, hiddenKeys: Set<HiddenGroupKey>, locks: ContentLockSnapshot
    ) throws -> [CachedChannelSnapshot] {
        try TitleVersionLookup.versions(
            in: modelContext, scope: scope, hiddenKeys: hiddenKeys, locks: locks
        )
    }
}
