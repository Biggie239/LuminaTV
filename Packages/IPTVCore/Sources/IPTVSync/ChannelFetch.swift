import Foundation
import SwiftData
import IPTVModels

/// Die **einzige** Stelle, an der Kanal-Abfragen gebaut werden (Schritt 6 des Vorhabens „Import
/// und Datenbestand"). Schwestertyp zu `ProgrammeFetch`, bewusst nach demselben Muster.
///
/// **Warum das zentral sein muss.** Heute ist es reine Ordnung — jede Abfrage steht schon richtig.
/// Der Zweck liegt in dem, was danach kommt: B-612 führt für Kanäle dasselbe Staging mit atomarem
/// Umschwenken ein, das B-600 für Sendungen gebracht hat. Ab dann kann der Store Zeilen mehrerer
/// Generationen enthalten, und **jede** Abfrage muss auf die sichtbare filtern. Eine vergessene
/// Stelle mischt Reste abgebrochener Läufe ins Bild — und das fällt niemandem auf, die Sender
/// sehen echt aus, sie sind nur falsch. Verstreut über sechzehn Stellen wäre dieser Filter nicht
/// zuverlässig nachzurüsten; als eine Datei ist er eine additive Signaturänderung.
///
/// Deshalb ist die Fläche VOR dem Staging zusammenzuziehen, nicht danach.
///
/// **Es gibt dafür keine Compiler-Garantie.** Die Absicherung ist dieselbe Konvention wie bei
/// `ProgrammeFetch` (Produktentscheid des Users, 2026-07-31 — bewusst keine eigene Lint-Regel):
/// Wer eine Abfrage braucht, findet hier eine und nicht das rohe Modell, und vor jedem PR wird
/// gegengeprüft, dass `FetchDescriptor<CachedChannel>` und `#Predicate<CachedChannel>` außerhalb
/// der Tests nur in dieser Datei und in `ChannelFetch+Scans.swift` **gebaut** werden.
///
/// **Was der Grep zulässigerweise noch findet, sind reine Typangaben** — die Rückgabe eines
/// benannten Zugangs oder ein Funktionsparameter, der einen fertigen Deskriptor durchreicht. Sie
/// bauen nichts und können deshalb auch keinen Filter vergessen. Was der Grep finden SOLL, ist ein
/// `#Predicate` außerhalb dieser Dateien.
///
/// Dieselbe Regel gilt je Modell in `ChannelGroupFetch` und `SeriesFetch`; bewusst getrennt, damit
/// die Prüfung nicht zu „irgendein Katalog-Modell wird irgendwo abgefragt" verwässert. Tests dürfen
/// weiterhin roh abfragen — sie prüfen absichtlich den Store-Zustand und nicht die
/// Sichtbarkeitsregel.
///
/// **Warum ein Bauer je Anwendungsfall und kein parametrisierter Allzweck-Bauer:** dieselbe
/// Begründung wie bei `ProgrammeFetch`. Zusammengelegte Optional-Vergleiche treiben den Typprüfer
/// in „unable to type-check this expression in reasonable time". Jedes einzelne Prädikat bleibt so
/// einfach wie zuvor; die Redundanz ist Absicht, nicht Nachlässigkeit. Ein Allzweck-Bauer würde
/// zudem die Deckelungs-Zusagen aus Regel 7 verwischen — hier trägt jeder paginierte Bauer
/// `limit`/`offset` in der Signatur und kann nicht versehentlich ungedeckelt aufgerufen werden.
///
/// **Was hier NICHT hingehört:** der Promo-Filter aus B-607. Sein Kriterium („mindestens vier `#`
/// irgendwo im Titel") ist in einem `#Predicate` nicht ausdrückbar, und eine Filterung hinter der
/// Abfrage machte die Seitengröße unbestimmt — womit der Offset-Vertrag aller Aufrufer bräche. Er
/// sitzt deshalb weiterhin in der Oberfläche, hinter der rohen Seite. Diese Datei ist
/// Deskriptor-Ebene, nichts weiter — mit der einen Ausnahme `rowsByStreamIDs` (B-934), die abruft, nach Generation
/// filtert und ordnet, weil ihr Prädikat die Generation nicht tragen darf.
///
/// **Sichtbarkeit:** Der Typ ist `public`, weil fünf Punktabfragen aus der App-Oberfläche kommen —
/// sie lesen auf dem `modelContext` der Ansicht, und dieser Kontext ins Paket zu verlegen wäre ein
/// Kontext- und Zeitverhaltens-Wechsel, also gerade nicht verhaltensneutral. Öffentlich sind
/// deshalb ausschließlich diese fünf Bauer; alles, was nur Paket-Aktoren brauchen, bleibt intern.
public enum ChannelFetch {
    /// **Was die Ordnung einer Katalogseite bestimmt** — zusammengefasst, weil beide Angaben
    /// dieselbe Frage beantworten und der Deskriptor sonst sechs Parameter trüge.
    ///
    /// `sourceKind` entscheidet, WONACH „neueste zuerst" ordnet (Datum bei Xtream, Playlist-
    /// Position sonst, B-708). `usesSortTitle` entscheidet, WELCHER Titel alphabetisch ordnet —
    /// der sichtbare Kurztitel, sobald der Stempel der Quelle steht, sonst der Rohname (B-724).
    public struct Ordering: Sendable {
        public let sourceKind: SourceKind
        public let usesSortTitle: Bool
        /// Ordnet die Live-Liste in der Anbieter-Reihenfolge zuerst nach der Sendernummer (B-893
        /// PR 3, seit B-903 nur noch dort)? Wahr nur bei `.live`, gesetzter Flagge der Quelle und
        /// aktuellem Sortierstempel. Wirkt allein im Live-Bauer `liveGroupPage`; `groupPage` (die
        /// Katalog-Ordnungen) liest ihn nicht. **Ohne Vorgabewert:** Wer ihn vergisst, bekäme still
        /// die Liste ohne Nummern.
        public let usesChannelNumbers: Bool

        public init(sourceKind: SourceKind, usesSortTitle: Bool, usesChannelNumbers: Bool) {
            self.sourceKind = sourceKind
            self.usesSortTitle = usesSortTitle
            self.usesChannelNumbers = usesChannelNumbers
        }
    }

    /// Seitenfenster als EIN Wert statt zweier gleichartiger `Int`-Parameter. Zwei Gründe, beide
    /// aus dem Bestand: Die Signatur bleibt unter der Parameter-Schwelle (dieselbe Lösung wie das
    /// `Range<Date>`-Zeitfenster in `ProgrammeFetch`), und zwei benachbarte `Int` lassen sich an
    /// der Aufrufstelle vertauschen, ohne dass es der Compiler merkt.
    struct Page {
        let limit: Int
        let offset: Int

        init(limit: Int, offset: Int) {
            self.limit = limit
            self.offset = offset
        }
    }

    /// Der sichtbare Ausschnitt, auf den sich eine Abfrage bezieht: Quelle, Art und die dazu
    /// sichtbare Generation.
    ///
    /// Die drei gehören zusammen, weil sie erst gemeinsam eine Aussage ergeben — „die Live-Sender
    /// dieser Quelle" ist ohne Generation seit B-612 unvollständig. Ausgelöst hat die Bündelung
    /// zwar die Parameter-Schwelle des Linters, aber sie ist auch inhaltlich die richtige Einheit:
    /// Wer einen `Scope` in der Hand hat, kann den Generationsfilter nicht mehr vergessen.
    public struct Scope {
        let sourceID: UUID
        let kind: ChannelKind
        let activeGeneration: UUID?

        public init(sourceID: UUID, kind: ChannelKind, activeGeneration: UUID?) {
            self.sourceID = sourceID
            self.kind = kind
            self.activeGeneration = activeGeneration
        }
    }

    // MARK: - Oberflächen-Lesewege

    /// Gedeckeltes Seitenfenster einer (Quelle, kind, Gruppe)-Kombination — der Hauptleseweg der
    /// Senderlisten. `groupTitle: nil` trifft den „Ohne Gruppe"-Eimer.
    ///
    /// **Legacy-Lücke, unverändert übernommen:** Vor der Normalisierung an
    /// der Quelle (`ImportMapping.normalizedGroupTitle`) konnten Einträge mit leerem
    /// Gruppen-Attribut als `groupTitle == ""` statt `nil` gecacht werden. Der `nil`-Eimer muss
    /// diese Alt-Zeilen mitfinden, sonst zerfällt eine Gruppe optisch in zwei Zeilen und die
    /// Anzahl aus `heal`/`replaceChannelGroups` passt nicht zur gefundenen Kanalzahl. Getrimmte
    /// Whitespace-Varianten sind über `#Predicate` nicht abbildbar (kein String-Trim in
    /// SwiftData-Prädikaten) — akzeptierte Restlücke, heilt beim nächsten Refresh.
    /// `sourceKind` bewusst OHNE Vorgabewert (B-708): Ein Standardwert wäre hier eine stille
    /// Falschantwort — wer ihn vergisst, bekäme für eine Xtream-Quelle die Playlist-Sortierung,
    /// ohne dass irgendetwas auffällt. Der Übersetzer soll danach fragen.
    static func groupPage(
        scope: Scope, groupTitle: String?, page: Page, sort: CatalogSortOrder,
        ordering: Ordering
    ) -> FetchDescriptor<CachedChannel> {
        // Die Sortier-Deskriptoren bleiben, wo sie stehen (`ChannelGroupDirectory.swift`, als
        // statischer Helfer auf `ChannelCacheRepository`): Sie sind auch außerhalb dieser Datei
        // dokumentiert referenziert, und ihr Umzug wäre eine zweite Änderung im selben Schritt.
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: groupPagePredicate(scope: scope, groupTitle: groupTitle),
            sortBy: ChannelCacheRepository.channelSortDescriptors(
                for: sort, sourceKind: ordering.sourceKind,
                usesSortTitle: ordering.usesSortTitle
            )
        )
        descriptor.fetchLimit = page.limit
        descriptor.fetchOffset = page.offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// **Seitenfenster der Live-Senderliste (B-903)** — derselbe Filter wie `groupPage`
    /// (`groupPagePredicate`), aber mit der Live-Ordnung (`LiveChannelSortOrder`) statt der
    /// Katalog-Ordnung. `order` ohne Vorgabewert: Wer ihn vergisst, bekäme still die falsche Liste.
    static func liveGroupPage(
        scope: Scope, groupTitle: String?, page: Page, order: LiveChannelSortOrder,
        ordering: Ordering
    ) -> FetchDescriptor<CachedChannel> {
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: groupPagePredicate(scope: scope, groupTitle: groupTitle),
            sortBy: ChannelCacheRepository.liveSortDescriptors(
                for: order, usesSortTitle: ordering.usesSortTitle,
                usesChannelNumbers: ordering.usesChannelNumbers
            )
        )
        descriptor.fetchLimit = page.limit
        descriptor.fetchOffset = page.offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// **Favoriten EINER Live-Gruppe (B-903)** — dasselbe Gruppenprädikat und dieselben
    /// Deskriptoren wie `liveGroupPage`, zusätzlich auf eine Menge von Kennungen eingegrenzt. Der
    /// Aufrufer zerlegt die Menge in Teilstücke von höchstens 500 Kennungen; der Treffer je
    /// Teilstück ist auf 500 gedeckelt.
    static func liveGroupFavorites(
        scope: Scope, groupTitle: String?, streamIDs: [String],
        sort: [SortDescriptor<CachedChannel>], page: Page
    ) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor: FetchDescriptor<CachedChannel>
        if let groupTitle {
            descriptor = FetchDescriptor<CachedChannel>(
                predicate: #Predicate<CachedChannel> {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                        && $0.groupTitle == groupTitle && $0.generation == generation
                        && streamIDs.contains($0.streamID)
                },
                sortBy: sort
            )
        } else {
            let legacyEmpty: String? = ""
            descriptor = FetchDescriptor<CachedChannel>(
                predicate: #Predicate<CachedChannel> {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                        && ($0.groupTitle == nil || $0.groupTitle == legacyEmpty)
                        && $0.generation == generation && streamIDs.contains($0.streamID)
                },
                sortBy: sort
            )
        }
        // Ein gedeckeltes Fenster; der Aufrufer liest weiter, bis das Fenster unvoll ist
        // (ein fester Deckel VOR dem Entdoppeln ließ eindeutige Favoriten hinter Dubletten fallen).
        descriptor.fetchLimit = page.limit
        descriptor.fetchOffset = page.offset
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Zwei Zweige nur für den Gruppentitel; die Generation geht als **gebundener Optional-Wert**
    /// in beide ein. Das ist keine Stilfrage, sondern die einzige Form, die hier durch den
    /// Typprüfer geht und zugleich den Index bedient:
    ///
    /// - Vier Zweige (Titel × Generation je gesetzt/nil) mit wörtlichem `$0.generation == nil`
    ///   reißen im Ohne-Gruppe-Zweig zuverlässig „unable to type-check this expression in
    ///   reasonable time" — der Vorbestand mit drei Bedingungen ging, die vierte kippt es.
    /// - Der naheliegende Ausweg `($0.groupTitle ?? "") == ""` kompiliert zwar, wurde aber
    ///   **verworfen**: Er legt eine Funktion auf die Index-Spalte. Damit wird der Titel-Vergleich
    ///   residual und — schwerer — die Sortierdeckung bricht: Der Index liefert `[groupTitle,
    ///   name]`, die Seite braucht `name` innerhalb des Eimers, SQLite müsste also je Seite die
    ///   volle Treffermenge sortieren. Dieselbe Fehlerklasse, die bei `EPGImportDiagnostics`
    ///   dokumentiert ist, nur an der Kategorie „Ohne Gruppe".
    ///
    /// **Was tatsächlich hilft, sind zwei gebundene Konstanten statt Literalen:** der leere
    /// Alt-Titel als `String?` und die Generation als `UUID?`. Die Oder-Gruppe bleibt damit
    /// wörtlich (SQLite bedient sie als zwei Index-Bereiche: NULL-Bereich und `""`-Punkt), und die
    /// Verzweigung schrumpft von vier Zweigen auf zwei.
    ///
    /// **Die riskante Annahme dieser Datei:** `$0.generation == generation` muss für
    /// `generation == nil` zu `IS NULL` übersetzen. Träfe das nicht zu, ergäbe SQL `= NULL`, das
    /// nie zutrifft — und der **gesamte Altbestand verschwände lautlos**, ohne Fehler, ohne
    /// Hinweis. `ChannelGenerationVisibilityTests` hält beide Richtungen fest.
    /// Ein Ausdruck für beide Zweige des Suchdeskriptors — zwei Kopien liefen auseinander.
    private static func searchSort(usesSortTitle: Bool) -> [SortDescriptor<CachedChannel>] {
        usesSortTitle
            ? [SortDescriptor(\CachedChannel.sortTitle)]
            : [SortDescriptor(\CachedChannel.name)]
    }

    private static func groupPagePredicate(
        scope: Scope, groupTitle: String?
    ) -> Predicate<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        if let groupTitle {
            return #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.groupTitle == groupTitle && $0.generation == generation
            }
        }
        let legacyEmpty: String? = ""
        return #Predicate<CachedChannel> {
            $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                && ($0.groupTitle == nil || $0.groupTitle == legacyEmpty)
                && $0.generation == generation
        }
    }

    /// Suchkandidaten einer (Quelle, kind)-Kombination. `orphanSeriesOnly` (B-585): Bei M3U-Quellen
    /// liefert die Serien-Abfrage nur Zeilen OHNE `seriesKey` — gruppierbare Episoden erscheinen
    /// über das Serien-Verzeichnis, nicht einzeln.
    ///
    /// **Ungedeckelt und das mit Absicht:** Der Aufrufer bricht den Durchlauf beim Erreichen seines
    /// Deckels ab (`scan.limit`) und arbeitet gebatcht; ein `fetchLimit` hier würde die
    /// quellenübergreifende Zusammenführung verkürzen. Diese Stelle taugt deshalb **nicht** als
    /// Vorlage für neue Abfragen. `includePendingChanges = false` ist Pflicht für den gebatchten
    /// Fetch (SwiftData wirft sonst `includePendingChangesWithBatchSize`); inhaltlich unkritisch,
    /// der Suchaktor schreibt nie.
    /// **Die Sortierung folgt seit B-724 demselben Gate wie das Raster.** Der Filter ist ein
    /// Teilstring-Vergleich und war nie indexgedeckt; die Ordnung muss trotzdem stimmen, weil
    /// die Trefferliste seit B-716 kurze Titel ZEIGT. Und sie muss mit dem Vergleich der
    /// Zusammenführung übereinstimmen (Invariante aus PR #213) — sonst verschwinden Treffer.
    static func searchCandidates(
        scope: Scope, trimmed: String, orphanSeriesOnly: Bool, usesSortTitle: Bool
    ) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        // Gebunden statt wörtlich, aus demselben Grund wie in `groupPagePredicate` — der
        // Waisen-Zweig steht mit der Oder-Gruppe ohnehin an der Belastungsgrenze des Typprüfers.
        let generation: UUID? = scope.activeGeneration
        var descriptor: FetchDescriptor<CachedChannel>
        if orphanSeriesOnly {
            descriptor = FetchDescriptor<CachedChannel>(
                predicate: #Predicate<CachedChannel> {
                    $0.sourceID == sourceID
                        && $0.kindRawValue == kindRaw
                        && $0.generation == generation
                        && $0.seriesKey == nil
                        && ($0.name.localizedStandardContains(trimmed)
                            || $0.groupTitle?.localizedStandardContains(trimmed) == true)
                },
                sortBy: searchSort(usesSortTitle: usesSortTitle)
            )
        } else {
            descriptor = FetchDescriptor<CachedChannel>(
                predicate: #Predicate<CachedChannel> {
                    $0.sourceID == sourceID
                        && $0.kindRawValue == kindRaw
                        && $0.generation == generation
                        && ($0.name.localizedStandardContains(trimmed)
                            || $0.groupTitle?.localizedStandardContains(trimmed) == true)
                },
                sortBy: searchSort(usesSortTitle: usesSortTitle)
            )
        }
        descriptor.includePendingChanges = false
        return descriptor
    }

    /// Alle Episoden EINER Serie. Der Gruppen-Filter läuft bewusst in Swift und nicht im Prädikat:
    /// Eine vierte Bedingung sprengt den Typprüfer, und die Episoden-Menge einer Serie ist klein.
    static func episodesOfSeries(
        scope: Scope, seriesKey: String
    ) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.seriesKey == seriesKey && $0.generation == generation
            }
        )
        descriptor.includePendingChanges = false
        return descriptor
    }

    // MARK: - Punktabfragen der Oberfläche

    /// **Warum diese vier Bauer `includePendingChanges` NICHT setzen:** Ihre Aufrufer sitzen in der
    /// Oberfläche und lesen auf dem `modelContext` der Ansicht, nicht auf einem Repository-Aktor.
    /// Dort können ungespeicherte Änderungen anstehen, die sichtbar bleiben müssen. Die Aktor-Bauer
    /// weiter oben schalten sie ab, weil jene Aktoren nie schreiben und SwiftData den gebatchten
    /// Fetch sonst ablehnt — das ist eine Eigenschaft des Aufrufers, keine der Abfrage.
    ///
    /// Xtream-Serien-Container per exaktem Titel. `limit: 2` ist Absicht und keine Deckelung:
    /// Der Aufrufer muss „genau einer" von „mehrdeutig" unterscheiden (B-495, Sprach- und
    /// Qualitätsduplikate), und dafür genügt die Frage, ob es einen zweiten gibt.
    ///
    /// **Deshalb ist der Generationsfilter hier nicht kosmetisch (B-612):** Derselbe Titel in zwei
    /// Generationen ergäbe genau diese zwei Treffer — und damit gälte während jedes Imports **jede**
    /// eindeutige Serie als mehrdeutig. Das Weiterschauen bräche funktional, nicht optisch.
    public static func seriesByExactTitle(
        scope: Scope, title: String, limit: Int
    ) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.name == title && $0.generation == generation
            }
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// Eine Serien-Episode über ihre `streamID` — Einstieg, um von der Episode zur Serie zu kommen.
    public static func seriesEpisodeByStreamID(
        scope: Scope, streamID: String
    ) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.streamID == streamID && $0.generation == generation
            }
        )
        descriptor.fetchLimit = 1
        return descriptor
    }

    /// **Alle** Zeilen zu einer `streamID` — bewusst ungedeckelt. Führt eine
    /// Playlist dieselbe `streamID` doppelt, einmal in einer ausgeblendeten und einmal in einer
    /// sichtbaren Gruppe, träfe eine auf eine Zeile gedeckelte Abfrage womöglich die
    /// AUSGEBLENDETE — und die ausgeblendete Kategorie erschiene doch in den Treffern. Der
    /// Aufrufer wählt anschließend die Zeile mit der passenden Gruppe.
    public static func allByStreamID(streamID: String, scope: Scope) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        return FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.streamID == streamID && $0.sourceID == sourceID
                    && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        )
    }

    /// Erste Zeile zu einer `streamID`. Getrennt von `allByStreamID`, obwohl das Prädikat gleich
    /// ist: Dieser Aufrufer löst eine Favoriten-Zeile auf und braucht **irgendeine** passende
    /// Zeile, jener muss die Mehrdeutigkeit sehen. Zwei Namen halten den Unterschied sichtbar,
    /// statt ihn in einem Zahlenparameter zu verstecken.
    public static func firstByStreamID(streamID: String, scope: Scope) -> FetchDescriptor<CachedChannel> {
        var descriptor = allByStreamID(streamID: streamID, scope: scope)
        descriptor.fetchLimit = 1
        return descriptor
    }

    /// Serien-Zeilen einer Quelle zu einer Menge exakter Titel — für die Sichtbarkeitsprüfung des
    /// Weiterschauen-Bereichs. Ungedeckelt, aber durch die Zahl der angefragten Titel begrenzt.
    public static func seriesByTitles(scope: Scope, titles: [String]) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        return FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && titles.contains($0.name) && $0.generation == generation
            }
        )
    }

    // MARK: - Zähler und Snapshots

    /// Alle sichtbaren Kanäle EINER Art. Zwei Aufrufer mit derselben Auswahl: der kind-getrennte
    /// Zähler (`fetchCount`) und die Snapshot-API (`fetch`). Bewusst **ein** Bauer statt zweier
    /// gleichlautender — sonst müsste eine Änderung an der Sichtbarkeitsregel zwei Stellen
    /// mitziehen, und genau das soll diese Datei verhindern.
    ///
    /// **Warum es keinen Bauer „alle Arten einer Quelle" mehr gibt (B-612):** Die Marker liegen je
    /// Art vor, weil die Stufen eines Imports einzeln umschwenken. Ein Prädikat kann aber nur EINEN
    /// Generationswert binden — „alle Arten" und „die sichtbare Generation" schließen sich in einer
    /// Abfrage aus. Die beiden quellenweiten Aufrufer setzen ihr Ergebnis deshalb aus drei
    /// kind-gescopten Lesungen zusammen; der frühere `ofSource` ist ersatzlos entfallen.
    ///
    /// **Bewusst ungedeckelt und deshalb ausdrücklich keine Vorlage:** Für einen sechsstelligen
    /// Katalog materialisiert der Snapshot-Aufruf alles. Er ist als Prüf- und Werkzeug-Zugang
    /// gedacht, nicht als Leseweg der Oberfläche; dort gilt Regel 7 und damit `groupPage`.
    ///
    /// `#Predicate` kann Enums nicht vergleichen, daher geht `kind.rawValue` VOR dem Prädikat an
    /// eine lokale Konstante — Muster wie in den Löschwegen.
    static func visible(scope: Scope) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation: UUID? = scope.activeGeneration
        return FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        )
    }
}

// MARK: - Gebündelter Kennungs-Abruf (B-934)

extension ChannelFetch {
    /// Punkt-Lookup über eine Menge von `streamID`s (Favoriten, Weiterschauen, Zap, Fassungsliste) — der
    /// **gebündelte** Abruf: eine `IN`-Abfrage je Teilstück statt einer Punktabfrage je Kennung. Die Punktabfragen
    /// (`allByStreamID`, `firstByStreamID`, `seriesEpisodeByStreamID`) fragen weiterhin einzeln nach Kennung.
    /// Der Descriptor dahinter ist `private`: Er liefert absichtlich Zeilen aller Generationen (Staging, Rest) und darf
    /// nur über diese Funktion abgerufen werden.
    ///
    /// **Ungedeckelt, aber begrenzt durch den Aufrufer:** Aufrufer zerlegen die Anfrage in Teilstücke fester
    /// Größe und rufen diese Funktion je Teilstück auf — die Trefferzahl ist damit durch die Zahl der angefragten
    /// IDs begrenzt, nicht durch den Katalog. Auch das ist keine Vorlage für neue, offene Abfragen.
    ///
    /// **Warum das Prädikat die Generation nicht kennt (B-934).** Mit Quelle, Art und Generation im Prädikat
    /// wählte SQLite (ohne Statistik, Core Data legt kein `ANALYZE` an) den breiten Generationsindex und las den
    /// ganzen Streifen der Quelle: bei 56.000 Filmen rund 22 ms je Abruf. Mit `IN` auf der Kennung zählt der
    /// Composite `[sourceID, kindRawValue, streamID]` (B-472) nur dann, wenn die Generation nicht als dritte
    /// Gleichheit dagegen steht. Das Prädikat greift deshalb über Quelle, Art und Kennung; die Generation prüft
    /// diese Funktion danach in Swift. **Lesemenge:** je Kennung höchstens die Zeilen der Generationen der Quelle
    /// (aktiv, Rest, Staging, also bis zu 3) mal die Dubletten der Playlist — nie der Katalog.
    ///
    /// **Gleiche Menge wie die frühere Abfrage:** `generation` vergleicht wie `== generation` im Prädikat, also
    /// auch `nil` gegen `nil` (Zeilen ohne Generation bei einer Anfrage ohne aktive Generation).
    ///
    /// **Feste Ordnung:** Playlist-Reihenfolge `(importOrder, streamID)`, wie `byTitleKeys`. Die frühere Abfrage
    /// gab die Ordnung des Planers weiter (Indexordnung nach Gruppe), die Aufrufer lesen aber „die erste Zeile"
    /// (Favoriten) oder schneiden ab (`prefix` bei den Fassungen des Trends). `fetch` ist die Abrufnaht
    /// (Tests spielen hier Lesefehler ein oder fangen den Descriptor ab).
    static func rowsByStreamIDs(
        chunk: [String], scope: Scope, fetch: (FetchDescriptor<CachedChannel>) throws -> [CachedChannel]
    ) throws -> [CachedChannel] {
        let generation = scope.activeGeneration
        return sortedByPlaylist(try fetch(byStreamIDs(chunk: chunk, scope: scope)).filter { $0.generation == generation })
    }

    /// Playlist-Reihenfolge: Position in der Playlist, Gleichstände nach Kennung.
    static func sortedByPlaylist(_ rows: [CachedChannel]) -> [CachedChannel] {
        rows.sorted { ($0.importOrder, $0.streamID) < ($1.importOrder, $1.streamID) }
    }

    /// Nur Quelle, Art und Kennung im Prädikat (siehe `rowsByStreamIDs`); die Generation steht bewusst nicht darin.
    private static func byStreamIDs(chunk: [String], scope: Scope) -> FetchDescriptor<CachedChannel> {
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                chunk.contains($0.streamID) && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            }
        )
        descriptor.includePendingChanges = false
        return descriptor
    }
}
