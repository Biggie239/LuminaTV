import Foundation
import SwiftData
import IPTVModels

/// Die gebatchten Import- und Wartungs-Scans über `CachedChannel` — abgetrennt von `ChannelFetch`,
/// als dessen Sichtbarkeits-Bauer mit dem Generationsfilter über die Zeilengrenze wuchsen.
///
/// **Die Trennung folgt einer inhaltlichen Naht, nicht nur der Zeilenzahl:** Diese Scans sind
/// gerade **keine** Sichtbarkeits-Abfragen. Sie laufen für Heilung, Ableitung, Diagnose und
/// Migration und bekommen ihre Generation deshalb ausdrücklich übergeben, statt sie sich aus dem
/// Marker zu holen (B-612, Schritt 5 des Lesefundaments). Wer hier einen Bauer ergänzt, soll die
/// Frage „welchen Bestand meint dieser Scan?" beantworten müssen und nicht stillschweigend den
/// sichtbaren erben.
///
/// Die Konvention aus `ChannelFetch` gilt weiter: `FetchDescriptor<CachedChannel>` und
/// `#Predicate<CachedChannel>` stehen außerhalb der Tests ausschließlich in diesen beiden Dateien.
extension ChannelFetch {

    /// Gebatchter Heil-Scan über eine (Quelle, kind)-Kombination. Sortierung `streamID` **allein**:
    /// Sie muss stabil und indexgestützt sein, sonst sieht der `fetchOffset`-Cursor Zeilen doppelt
    /// oder überspringt sie. Der Aufrufer setzt `fetchOffset` je Runde.
    ///
    /// **`generation` ist ausdrücklich ein Parameter und kein Marker-Zugriff (B-612).** Der Heal
    /// zählt aus den Kanalzeilen die Gruppentabelle neu — er muss also **denselben** Bestand
    /// zählen, den er anschließend stempelt. Holte er sich die Generation selbst, könnten Scan und
    /// Stempel auseinanderlaufen. Der Fall, der das erzwingt: ein **abgebrochener** Staging-Lauf
    /// hinterlässt Zeilen einer nie sichtbar gewordenen Generation. Es läuft kein Import mehr, das
    /// Token-Tor greift also nicht — ohne Filter zählte der Heal beide Bestände zusammen und
    /// schriebe die Summe als Kategorie-Zähler fest.
    static func healScan(
        sourceID: UUID, kind: ChannelKind, generation: UUID?, limit: Int
    ) -> FetchDescriptor<CachedChannel> {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.streamID)]
        )
        descriptor.fetchLimit = limit
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// **Die eine Zeilenordnung der Titelkennungs-Abfragen** (B-908 G1a): Playlist-Position, dann Gruppe. Dieselbe Stream-
    /// Kennung steht im Altbestand (Position 0) oder bei M3U-Dubletten in mehreren Gruppen mit gleicher Position; ohne dritten Schlüssel
    /// wählte jeder Abfrageplan eine andere Zeile zuerst, und Block- und Einzelweg lieferten verschiedene Vertreter. `groupTitle`
    /// macht (Position, Stream-Kennung, Gruppe) zur Identität der Zeile (`CatalogRowKey`). Block (`rowsByTitleKeys`) und Einzelweg
    /// (`byTitleKeys`) benutzen genau diese Liste.
    static let titleKeyOrder: [SortDescriptor<CachedChannel>] = [
        SortDescriptor(\.importOrder), SortDescriptor(\.streamID), SortDescriptor(\.groupTitle)
    ]

    /// **Die Fassungen eines Titels** (B-908, Plan 4.1): alle Zeilen einer (Quelle, Art) mit einer
    /// der Titel-Kennungen, in einem **Seitenfenster** mit stabiler Sortierung (Playlist-Position,
    /// dann Stream-Kennung).
    ///
    /// **K10 — zwei Grenzen, die diese Abfrage unabhängig voneinander trägt:**
    /// 1. **Die leere Kennung wird vor der Abfrage ausgeschlossen.** `""` heißt „wird nicht
    ///    zusammengefasst" und ist KEIN Titel; ein Chunk mit leerer Kennung träfe sonst den
    ///    gesamten ungruppierten Bestand der Art — Zehntausende Zeilen. Übrig bleibt eine Menge,
    ///    die leer sein kann; dann trifft die Abfrage nichts.
    /// 2. **Die Trefferzahl hängt nicht an der Zahl der Kennungen**, sondern am Fenster: Ein Titel
    ///    kann dutzende Fassungen haben, ein M3U-Dublettenhaufen hunderte. `page.limit` deckelt;
    ///    der Aufrufer blättert mit `offset` und hört nach eigener Obergrenze auf.
    ///
    /// Der Index `[sourceID, kindRawValue, titleKey]` bedient die Gleichheitsfilter; die
    /// Generation filtert die wenigen Treffer nach (Begründung am Index in `CachedChannel`).
    /// **Indexgerecht nur mit genau einer Kennung** (so ruft `TitleVersionLookup` sie auf): Ein `IN` mit mehreren
    /// Werten ließe den Planer — ohne Statistik — den Generationsstreifen wählen (B-934).
    /// Keine Vorlage für offene Abfragen: Wer diesen Bauer ohne Fenster braucht, braucht einen
    /// anderen Entwurf.
    static func byTitleKeys(
        chunk: [String], scope: Scope, page: Page
    ) -> FetchDescriptor<CachedChannel> {
        let keys = chunk.filter { !$0.isEmpty }
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                keys.contains($0.titleKey) && $0.sourceID == sourceID
                    && $0.kindRawValue == kindRaw && $0.generation == generation
            },
            sortBy: titleKeyOrder
        )
        descriptor.fetchLimit = page.limit
        descriptor.fetchOffset = page.offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Gebatchter Scan für `TitleKeyReheal` (B-908): alle Zeilen einer (Quelle, Art, Generation) in
    /// einer **totalen** Ordnung. `streamID` bedient der Index `[sourceID, kindRawValue, streamID]`;
    /// `importOrder` löst Gleichstände (dieselbe Stream-Kennung in mehreren Gruppen) eindeutig auf.
    /// Das ist die Voraussetzung dafür, dass zweite Runde (Schreiben) und erste Runde (Lesen) bei
    /// gleichem `fetchOffset` dieselben Zeilen sehen — der Reheal prüft es zusätzlich an den
    /// Zeilenkennungen nach. Der Aufrufer setzt `fetchOffset` je Runde. `generation` ist wie bei
    /// `healScan` ein Parameter: Der Reheal muss genau den Bestand lesen, den er stempelt.
    static func titleKeyScan(
        sourceID: UUID, kind: ChannelKind, generation: UUID?, limit: Int, offset: Int
    ) -> FetchDescriptor<CachedChannel> {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.streamID), SortDescriptor(\.importOrder)]
        )
        descriptor.fetchLimit = limit
        descriptor.fetchOffset = offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Gebatchter Scan über die M3U-Serien-Teilmenge (Zeilen mit `normalizedStreamKey`) für die
    /// Neu-Ableitung des Serien-Verzeichnisses. `importOrder` als erster Schlüssel erhält die
    /// Erst-Sichtungs-Reihenfolge der Playlist, `streamID` macht sie eindeutig. Der Aufrufer setzt
    /// `fetchOffset` je Runde.
    ///
    /// **Der Generationsfilter wiegt hier schwerer als beim Gruppen-Heal (B-612):** Dieser Scan
    /// schreibt auf die Kanalzeilen ZURÜCK und baut aus ihnen das Verzeichnis. Flössen Reste eines
    /// abgebrochenen Laufs mit ein, landeten sie im Verzeichnis — und der Ableitungs-Stempel, den
    /// der Heal danach setzt, blockierte jede künftige Selbstheilung. Der Schaden wäre dauerhaft,
    /// nicht flüchtig.
    static func seriesRederiveScan(
        sourceID: UUID, generation: UUID?, limit: Int
    ) -> FetchDescriptor<CachedChannel> {
        let kindRaw = ChannelKind.series.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.generation == generation && $0.normalizedStreamKey != nil
            },
            sortBy: [SortDescriptor(\.importOrder), SortDescriptor(\.streamID)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// **Alle** Episoden-Identitäten der M3U-Serien-Teilmenge einer Quelle, ungestückelt und ohne
    /// Deckel (B-726 PR2, Schritt B) — Nutzerentscheid nach der Messreihe vom 2026-08-22. Die
    /// Messsuite selbst liegt **nicht im Repo**: Sie beantwortete eine einmalige Frage und ist mit
    /// PR #390 geschlossen worden (Messung 2026-08-22).
    /// Das Ergebnis in Kurzform: Bei 400.000 Zeilen (Größenordnung
    /// von Testanbieter A) materialisiert `propertiesToFetch` ohne `batchSize` in ~7s ~125MB, gegenüber
    /// ~810MB bei vollen Zeilen (Form A) und weiteren ~90MB/6s Zusatzkosten bei zusätzlicher
    /// Stückelung (Form C). Bei 400.000 Episoden entscheidet der Speicher, nicht die Zeit — die
    /// spaltenbegrenzte, ungestückelte Form ist der gemessene Sweet Spot. Der Aufrufer prüft
    /// `Task.checkCancellation()` selbst beim Durchlaufen des Ergebnisses.
    ///
    /// Läuft über den vorhandenen `[sourceID, kindRawValue, generation, …]`-Index (Präfix genügt,
    /// da kein weiterer Filter und keine Sortierung nötig sind).
    static func seriesEpisodeIdentityScan(
        sourceID: UUID, generation: UUID?
    ) -> FetchDescriptor<CachedChannel> {
        let kindRaw = ChannelKind.series.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        )
        descriptor.propertiesToFetch = [\.normalizedStreamKey, \.seriesKey, \.seasonNumber, \.episodeNumber]
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Gebatchter Live-Scan der B-599-Diagnose — liest **nur** die Spalte `tvgID`.
    ///
    /// Die Sortierung MUSS dem Index `[sourceID, kindRawValue, groupTitle, importOrder]` folgen.
    /// Nach `importOrder` allein könnte SQLite sie nicht aus dem Index bedienen und müsste je Seite
    /// die gesamte Treffermenge sortieren — bei k Seiten k-mal. `propertiesToFetch` begrenzt die
    /// Spalten, nicht die Anzahl; die Deckelung leisten `limit`/`offset`.
    static func liveTvgIDScan(
        sourceID: UUID, generation: UUID?, limit: Int, offset: Int
    ) -> FetchDescriptor<CachedChannel> {
        let kindRaw = ChannelKind.live.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.groupTitle), SortDescriptor(\.importOrder)]
        )
        descriptor.propertiesToFetch = [\.tvgID]
        descriptor.fetchLimit = limit
        descriptor.fetchOffset = offset
        return descriptor
    }

    /// Gebatchter Live-Scan der B-564-Migration (kanonische EPG-Kennungen). Die Migration verändert
    /// nur Sendungen; diese Reihenfolge bleibt dabei stabil und erlaubt einen sicheren Cursor über
    /// sehr große bestehende Senderlisten. Der Aufrufer setzt `fetchOffset` je Runde.
    ///
    /// **Der einzige Scan ohne Generation — und das bleibt auch nach dem Staging richtig (B-612).**
    /// Er erntet nur eine wertbasierte Zuordnung „rohe Kennung → kanonische Kennung". Eine
    /// zusätzliche Zeile aus einem anderen Bestand kann diese Zuordnung nur ERWEITERN, nie
    /// verfälschen, und die Migration ist idempotent: Ein bereits migriertes Programm erfüllt das
    /// Roh-Prädikat nicht mehr. Die Sendungs-Seite ist aus demselben Grund ausdrücklich
    /// generations-agnostisch (Vermerk in `normalizeLegacyProgrammeIDs`).
    /// Gebatchter Titel-Scan für den Trend-Reihen-Katalogabgleich (B-780, Plan Abschnitt 2) —
    /// nur die vier Spalten, die der Abgleich braucht (`TrendingCatalogMatcher`, keine öffentliche
    /// API): `streamID` zur Materialisierung der Treffer, `groupTitle` für die Sichtbarkeitsprüfung,
    /// `name` für den Kennwort-Vorfilter und die Titel-/Jahresregel, `providerTMDBID` für den exakten
    /// Nummern-Abgleich (B-902 PR 6). Ungedeckelt wie
    /// `seriesEpisodeIdentityScan` — der Aufrufer bricht selbst bei seinem `scanCap` ab.
    /// Sortierung `streamID` **allein** (Muster `healScan`): stabil und billig, nicht für die
    /// Trefferauswahl relevant — sie macht nur die `scanCap`-Trunkierung deterministisch prüfbar.
    static func visibleTitles(scope: Scope) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.streamID)]
        )
        descriptor.propertiesToFetch = [\.streamID, \.name, \.groupTitle, \.providerTMDBID]
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Gebatchter Scan für den Neuzugangs-Kopf der Kataloge (B-782, `RecentAdditionsScanner`) —
    /// dieselbe Bauform wie `visibleTitles`, nur mit den drei Spalten, die die Reihenfolge
    /// „neueste zuerst" braucht: `providerAddedAt` und `firstSeenAt` (zusammen die geteilte Regel
    /// `CachedChannel.newBadgeDate`) sowie `importOrder` als Gleichstands-Auflösung.
    ///
    /// **Ohne Datums-Prädikat und ohne Datums-Sortierung, und das ist Absicht.** Für eine ARTWEITE
    /// Datumsfrage gibt es keinen Index — `providerAddedAt` steht in jedem Index hinter
    /// `groupTitle`, `firstSeenAt` in keinem. Eine Sortierung hier zwänge SQLite, die ganze Scheibe
    /// zu sortieren; die Auswahl trifft deshalb der Aufrufer im Vorbeigehen. Und ein Datumsfilter
    /// hier ließe den Auffüll-Topf „neueste außerhalb des Fensters" leer, der aus demselben Scan
    /// kommen soll.
    ///
    /// Sortierung `streamID` allein (Muster `healScan`/`visibleTitles`): stabil, billig und nicht
    /// für die Auswahl relevant — sie macht nur die `scanCap`-Trunkierung deterministisch prüfbar.
    static func recentCandidates(scope: Scope) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            },
            sortBy: [SortDescriptor(\.streamID)]
        )
        descriptor.propertiesToFetch = [
            \.streamID, \.name, \.groupTitle, \.providerAddedAt, \.firstSeenAt, \.importOrder
        ]
        descriptor.includePendingChanges = false
        return descriptor
    }

    static func legacyIDMigrationScan(sourceID: UUID, limit: Int) -> FetchDescriptor<CachedChannel> {
        let kindRaw = ChannelKind.live.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            },
            sortBy: [SortDescriptor(\.importOrder), SortDescriptor(\.streamID)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }
}
