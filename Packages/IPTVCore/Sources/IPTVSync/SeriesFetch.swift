import Foundation
import SwiftData
import IPTVModels

/// Die **einzige** Stelle, an der Abfragen über `CachedSeries` gebaut werden (B-612) — dritte
/// Schwesterdatei neben `ChannelFetch` und `ChannelGroupFetch`, nach demselben Muster.
///
/// **Sichtbarkeit `public`, anders als bei den Gruppen:** Zwei dieser Abfragen kommen aus der
/// App-Oberfläche und lesen auf dem `modelContext` der Ansicht. Diesen Kontext ins Paket zu
/// verlegen wäre ein Kontext- und Zeitverhaltens-Wechsel, also gerade nicht verhaltensneutral.
///
/// **Warum ein Bauer je Anwendungsfall:** dieselbe Begründung wie bei `ChannelFetch` —
/// zusammengelegte Optional-Vergleiche treiben den Typprüfer in „unable to type-check this
/// expression in reasonable time". Die Redundanz ist Absicht.
///
/// Ausgenommen sind die Löschwege (`deleteExistingSeries`): Sie bauen kein `FetchDescriptor`,
/// sondern ein `delete(model:where:)`, und räumen bewusst über alle Generationen hinweg.
public enum SeriesFetch {

    /// Quelle plus sichtbare Generation. Die Art ist bei dieser Tabelle immer `.series`, deshalb
    /// trägt der Ausschnitt sie nicht mit — der Marker wird entsprechend mit `.series` gelesen.
    public struct Scope {
        let sourceID: UUID
        let activeGeneration: UUID?

        public init(sourceID: UUID, activeGeneration: UUID?) {
            self.sourceID = sourceID
            self.activeGeneration = activeGeneration
        }
    }

    /// Seitenfenster wie `ChannelFetch.Page` — zwei benachbarte `Int` lassen sich an der
    /// Aufrufstelle vertauschen, ohne dass es der Compiler merkt.
    struct Page {
        let limit: Int
        let offset: Int
    }

    /// Gedeckeltes Serien-Fenster einer (Quelle, Gruppe)-Kombination — das Serien-Grid.
    /// `groupTitle: nil` trifft den „Ohne Gruppe"-Eimer inklusive des leeren Alt-Titels.
    static func groupPage(
        scope: Scope, groupTitle: String?, page: Page, sort: CatalogSortOrder,
        usesSortTitle: Bool
    ) -> FetchDescriptor<CachedSeries> {
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: groupPagePredicate(scope: scope, groupTitle: groupTitle),
            sortBy: ChannelCacheRepository.seriesSortDescriptors(
                for: sort, usesSortTitle: usesSortTitle
            )
        )
        descriptor.fetchLimit = page.limit
        descriptor.fetchOffset = page.offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Zwei Zweige nur für den Gruppentitel, Generation als **gebundene** Konstante in beide —
    /// exakt die Form, die sich in `ChannelFetch.groupPagePredicate` als die einzige erwiesen hat,
    /// die durch den Typprüfer geht UND den Index bedient (Begründung ausführlich dort).
    private static func groupPagePredicate(
        scope: Scope, groupTitle: String?
    ) -> Predicate<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        if let groupTitle {
            return #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.groupTitle == groupTitle
                    && $0.generation == generation
            }
        }
        let legacyEmpty: String? = ""
        return #Predicate<CachedSeries> {
            $0.sourceID == sourceID
                && ($0.groupTitle == nil || $0.groupTitle == legacyEmpty)
                && $0.generation == generation
        }
    }

    /// **Die eine Zeilenordnung der Titelkennungs-Abfragen des Verzeichnisses** (B-908 G1a): Position, Serienschlüssel, Gruppe.
    /// Derselbe Serienschlüssel kann in mehreren Gruppen mit gleicher Position stehen; `groupTitle` macht die Ordnung total, damit
    /// Block- und Einzelweg dieselbe Zeile zuerst liefern.
    static let titleKeyOrder: [SortDescriptor<CachedSeries>] = [
        SortDescriptor(\.importOrder), SortDescriptor(\.seriesKey), SortDescriptor(\.groupTitle)
    ]

    /// **Die Fassungen eines Titels im M3U-Serienverzeichnis** (B-908) — Gegenstück zu
    /// `ChannelFetch.byTitleKeys`, mit denselben zwei Grenzen (K10): leere Kennungen werden vor der
    /// Abfrage ausgeschlossen, und das Fenster (`page`) deckelt die Treffer bei stabiler Sortierung
    /// (Gruppe, Position). Der Index `[sourceID, titleKey]` bedient die Abfrage.
    static func byTitleKeys(
        chunk: [String], scope: Scope, page: Page
    ) -> FetchDescriptor<CachedSeries> {
        let keys = chunk.filter { !$0.isEmpty }
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                keys.contains($0.titleKey) && $0.sourceID == sourceID && $0.generation == generation
            },
            sortBy: titleKeyOrder
        )
        descriptor.fetchLimit = page.limit
        descriptor.fetchOffset = page.offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Gebatchter Scan über das ganze Verzeichnis einer (Quelle, Generation) für `TitleKeyReheal`:
    /// totale Ordnung (Gruppe, Position, Serienschlüssel) über den Index
    /// `[sourceID, generation, groupTitle, importOrder]`. Der Aufrufer setzt `fetchOffset`.
    static func titleKeyScan(
        scope: Scope, limit: Int, offset: Int
    ) -> FetchDescriptor<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.generation == generation
            },
            sortBy: [
                SortDescriptor(\.groupTitle), SortDescriptor(\.importOrder),
                SortDescriptor(\.seriesKey)
            ]
        )
        descriptor.fetchLimit = limit
        descriptor.fetchOffset = offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Punkt-Lookup einer Serien-Identität (Quelle, Schlüssel, Gruppe) — Favoriten und
    /// Weiterschauen lösen darüber ihre gespeicherten Verweise auf.
    ///
    /// **Ein Bauer für beide Aufrufer, obwohl sie in verschiedenen Schichten sitzen:** Sie fragen
    /// exakt dasselbe. Zwei getrennte Fassungen wären genau die Verstreuung, die diese Datei
    /// verhindern soll — bei der nächsten Regeländerung zöge jemand nur eine davon mit.
    public static func byIdentity(
        scope: Scope, seriesKey: String, groupTitle: String?
    ) -> FetchDescriptor<CachedSeries> {
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: identityPredicate(scope: scope, seriesKey: seriesKey, groupTitle: groupTitle)
        )
        descriptor.fetchLimit = 1
        return descriptor
    }

    private static func identityPredicate(
        scope: Scope, seriesKey: String, groupTitle: String?
    ) -> Predicate<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        if let groupTitle {
            return #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.seriesKey == seriesKey
                    && $0.groupTitle == groupTitle && $0.generation == generation
            }
        }
        let legacyEmpty: String? = ""
        return #Predicate<CachedSeries> {
            $0.sourceID == sourceID && $0.seriesKey == seriesKey
                && ($0.groupTitle == nil || $0.groupTitle == legacyEmpty)
                && $0.generation == generation
        }
    }

    /// Erste Serie einer Quelle mit exaktem Anzeigetitel — der Einstieg des Weiterschauen-Bereichs,
    /// wenn nur der Titel bekannt ist.
    public static func byDisplayTitle(scope: Scope, title: String) -> FetchDescriptor<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.displayTitle == title
                    && $0.generation == generation
            }
        )
        descriptor.fetchLimit = 1
        return descriptor
    }

    /// Gebatchter Titel-Scan für den Trend-Reihen-Katalogabgleich (B-780, Plan Abschnitt 2) —
    /// Pendant zu `ChannelFetch.visibleTitles`, für M3U-Serien im Verzeichnis. Nur die drei
    /// Spalten, die `TrendingCatalogMatcher` braucht: `seriesKey` zur Materialisierung über
    /// `byIdentity`, `groupTitle` für die Sichtbarkeitsprüfung, `displayTitle` für Vorfilter und
    /// Titelregel.
    static func visibleTitles(scope: Scope) -> FetchDescriptor<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.seriesKey)]
        )
        descriptor.propertiesToFetch = [\.seriesKey, \.displayTitle, \.groupTitle]
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Gebatchter Scan für den Neuzugangs-Kopf der Kataloge (B-782, `RecentAdditionsScanner`) —
    /// Pendant zu `ChannelFetch.recentCandidates`, für M3U-Serien im Verzeichnis. `firstSeenAt`
    /// trägt hier die Bedeutung „zuletzt neue Episode" (siehe `CachedSeries.firstSeenAt`),
    /// `importOrder` die Gleichstands-Auflösung des ungestempelten Altbestands.
    ///
    /// Ohne Datums-Prädikat und ohne Datums-Sortierung — Begründung ausführlich am Kanal-Pendant.
    static func recentCandidates(scope: Scope) -> FetchDescriptor<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.seriesKey)]
        )
        descriptor.propertiesToFetch = [
            \.seriesKey, \.displayTitle, \.groupTitle, \.firstSeenAt, \.importOrder
        ]
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Verzeichnis-Treffer der Suche (B-425/B-585): Titel ODER Gruppe.
    ///
    /// Ungedeckelt wie das Kanal-Gegenstück: Der Aufrufer bricht beim Erreichen seines Deckels ab
    /// und filtert vorher auf Sichtbarkeit — ein `fetchLimit` hier schnitte unsichtbare Treffer
    /// über sichtbare hinweg ab (die PR-#28-Lektion).
    static func searchCandidates(
        scope: Scope, trimmed: String, usesSortTitle: Bool
    ) -> FetchDescriptor<CachedSeries> {
        let sourceID = scope.sourceID
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.generation == generation
                    && ($0.displayTitle.localizedStandardContains(trimmed)
                        || $0.groupTitle?.localizedStandardContains(trimmed) == true)
            },
            sortBy: usesSortTitle
                ? [SortDescriptor(\CachedSeries.sortTitle)]
                : [SortDescriptor(\CachedSeries.displayTitle)]
        )
        descriptor.includePendingChanges = false
        return descriptor
    }
}
