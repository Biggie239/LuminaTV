import Foundation
import SwiftData
import IPTVModels

/// Die **einzige** Stelle, an der Sendungen gelesen werden (B-600).
///
/// **Warum das zentral sein muss:** Seit dem atomaren Umschwenken kann der Store Zeilen mehrerer
/// Generationen enthalten — die sichtbare plus Reste abgebrochener Läufe. Eine Abfrage, die den
/// Generationsfilter vergisst, mischt diese Reste ins Bild, und das fällt niemandem auf: Die
/// Sendungen sehen echt aus, sie sind nur falsch. Genau diese Klasse „vergessener Filter" beschreibt
/// B-615.
///
/// Es gibt dagegen keine Compiler-Garantie. Die Absicherung ist dreischichtig:
/// ① Dieser Typ — wer eine Abfrage braucht, findet hier eine und nicht das rohe Modell;
/// ② der Warnhinweis an `CachedProgramme.generation` selbst;
/// ③ ein Test, der über JEDE öffentliche Lese-API prüft, dass eine verwaiste Generation unsichtbar
/// bleibt. Er bricht, sobald jemand eine Abfrage an diesem Typ vorbei baut.
///
/// **Sichtbarkeitsregel, zwei Fälle:**
/// - Die Quelle hat **noch nie umgeschwenkt** (Marker `nil`): sichtbar sind genau die Zeilen ohne
///   Generation — Altbestand aus der Zeit vor dem Feld und Zeilen aus dem Array-Schreibweg.
/// - Die Quelle hat **umgeschwenkt** (Marker gesetzt): sichtbar ist genau diese Generation.
///
/// **Die Zusage ist eine SICHTBARKEITS-, keine Existenzgarantie.** Es wäre falsch zu behaupten, bei
/// gesetztem Marker gäbe es keine anderen Zeilen: Das Räumen des alten Bestands läuft absichtlich
/// NACH dem Umschwenk und darf scheitern, ohne den Import zu gefährden (siehe
/// `reclaimSpaceAfterSwap`). Es kann also durchaus Zeilen einer alten oder gar keiner Generation
/// geben.
///
/// Was gilt, ist: **Bei gesetztem Marker ist ausschließlich die Marker-Generation sichtbar; alles
/// andere ist Abfall.** Genau deshalb braucht der Filter kein zusätzliches `|| generation == nil` —
/// und genau deshalb ist diese strenge Form die Voraussetzung dafür, dass der Umschwenk in zwei
/// getrennten Schritten (Marker, dann Räumen) überhaupt sicher sein kann. Der Abfall verschwindet
/// beim nächsten Import der Quelle (`removeAbandonedProgrammeGenerations`) oder beim Löschen der
/// Quelle. Tests halten beides fest.
///
/// **Warum in Swift verzweigt wird und nicht im Prädikat:** Ein einziges Prädikat mit zwei
/// Optional-Vergleichs-Gruppen — Quelle *und* Generation je gegen `nil` — bringt den Typprüfer zum
/// Aufgeben („unable to type-check this expression in reasonable time"). Jedes einzelne Prädikat
/// bleibt so einfach wie das vor B-600. Die Redundanz ist Absicht, nicht Nachlässigkeit.
enum ProgrammeFetch {

    /// **Die Kennung zu einem Sendernamen** — der Rückfall, wenn der Anbieter seine Kennungen
    /// unbrauchbar vergibt (B-707).
    ///
    /// Buchstabengenau: Der Name wird auf dieselbe kanonische Form gebracht wie beim Schreiben
    /// (`CachedEPGChannelName.canonical`) — Rand-Leerraum weg, Unicode-Normalform NFC. Sonst
    /// nichts: keine Groß-/Kleinschreibung, keine HD-Zusätze, keine Ländervorsätze
    /// (Nutzerentscheid 2026-08-11, „ein falsches Programm ist ärgerlicher als gar keines").
    ///
    /// **Mehrdeutige Namen stehen gar nicht erst in der Tabelle** — der Import streicht sie. Die
    /// Prüfung auf genau einen Treffer hier ist trotzdem drin: Sie kann nur ablehnen, nie etwas
    /// erfinden, und sie hält die Zusage auch dann, wenn ein künftiger Schreibweg die Regel
    /// vergisst.
    ///
    /// Die Abfrage trifft den Index `[sourceID, generation, displayName]` in voller Länge und
    /// gehorcht derselben Sichtbarkeitsregel wie die Sendungen darunter.
    static func channelTvgID(
        forChannelName rawName: String, sourceID: UUID, activeGeneration: UUID?,
        in context: ModelContext
    ) throws -> String? {
        guard let name = CachedEPGChannelName.canonical(rawName) else { return nil }
        var descriptor = FetchDescriptor<CachedEPGChannelName>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.generation == activeGeneration
                    && $0.displayName == name
            }
        )
        // Zwei genügen für die Eindeutigkeitsfrage; mehr zu holen kostet nur.
        descriptor.fetchLimit = 2
        let treffer = try context.fetch(descriptor)
        guard treffer.count == 1, let einziger = treffer.first,
              !einziger.channelTvgID.isEmpty
        else { return nil }
        return einziger.channelTvgID
    }

    /// **Die Senderlogos zu einer Menge kanonischer Kennungen** (B-904) — der zentrale Deskriptor
    /// für `CachedEPGChannelIcon`, mit demselben **strengen** Generationsfilter wie die Sendungen:
    /// Bei gesetztem Marker ist nur seine Generation sichtbar, ohne Marker nur generationslose
    /// Zeilen. Kein `|| generation == nil`.
    ///
    /// Die Verzweigung geschieht in Swift und nicht im Prädikat (Begründung im Typkopf). Das
    /// Mengenprädikat `ids.contains(channelTvgID)` bedient der Index `[sourceID, generation,
    /// channelTvgID]`; sein Umfang ist durch den Aufrufer gedeckelt (höchstens 64 Schlüssel je
    /// Aufruf, `ProgrammeStore.channelIcons`).
    ///
    /// **Belegt (einmaliger Messlauf, kein Werkzeug im Repo):** SwiftData erzeugt für
    /// beide Zweige `WHERE ((ZSOURCEID = ? AND ZGENERATION = ?|IS NULL) AND ZCHANNELTVGID IN (?, …))`;
    /// `EXPLAIN QUERY PLAN` auf 50.000 Zeilen (fünf Quellen, mehrere Generationen) meldet
    /// `SEARCH … USING INDEX …(ZSOURCEID=? AND ZGENERATION=? AND ZCHANNELTVGID=?)` — mit 64 und
    /// mit 24 Kennungen, mit Marker und ohne. Wer Prädikat oder Index ändert, misst neu.
    static func channelIcons(
        channelIDs: [String], sourceID: UUID, activeGeneration: UUID?
    ) -> FetchDescriptor<CachedEPGChannelIcon> {
        guard let generation = activeGeneration else {
            return FetchDescriptor<CachedEPGChannelIcon>(
                predicate: #Predicate<CachedEPGChannelIcon> {
                    $0.sourceID == sourceID && $0.generation == nil
                        && channelIDs.contains($0.channelTvgID)
                }
            )
        }
        return FetchDescriptor<CachedEPGChannelIcon>(
            predicate: #Predicate<CachedEPGChannelIcon> {
                $0.sourceID == sourceID && $0.generation == generation
                    && channelIDs.contains($0.channelTvgID)
            }
        )
    }

    /// Liest den Marker der Quelle. Bewusst **je Abfrage** und nicht in der Store-Instanz gecacht:
    /// `ProgrammeStore` lebt in `NowNextViewStore` über Importe hinweg und würde nach einem
    /// Umschwenk sonst dauerhaft die alte Generation lesen. Es ist ein Zeilen-Zugriff auf eine
    /// Tabelle mit einem Datensatz je Quelle.
    ///
    /// **Warum der langlebige Kontext dafür genügt (gemessen):** Vermutet
    /// war, ein über Importe hinweg gehaltener Kontext könne einen veralteten Feldwert
    /// zurückgeben und damit dauerhaft auf eine geräumte Generation filtern. Zweifach gemessen und
    /// **nicht reproduzierbar** — über den echten Lesepfad und direkt auf einem datei-gestützten
    /// Store (`SwiftDataBulkDeleteSemanticsTests`). Deshalb bewusst KEIN vorsorglicher Umbau auf
    /// frische Kontexte; bricht einer der beiden Tests, ist er fällig.
    ///
    /// Für die **Sendungszeilen** stellt sich die Frage ohnehin nicht: Sie werden nur eingefügt und
    /// gelöscht, nie an Ort und Stelle geändert, und die Prädikat-Auswahl läuft gegen den Store.
    /// Einzige Ausnahme ist die B-564-Umschreibung von `channelTvgID` — harmlos, weil kein
    /// angezeigtes Feld mutiert wird.
    /// **Wirft:** Vorher schluckte ein `try?` den Fehler und lieferte `nil` —
    /// denselben Wert, der „Altbestand ohne Generation" bedeutet. Nach dem ersten Umschwenk tragen
    /// alle sichtbaren Zeilen eine Generation, also wurde aus einem Datenbankfehler ein stilles,
    /// **falsches leeres Ergebnis**, das die Oberfläche für eine echte Lücke halten musste. Zwei
    /// semantisch verschiedene Dinge auf denselben Wert abzubilden war der Fehler.
    ///
    /// Nur die B-599-Diagnose darf den Fehler weiter verschlucken — sie ist best-effort, und ihr
    /// Fehlschlag kostet eine Logzeile.
    /// **Die Zeilenwahl ist die eine Regel `SourceMetaSelection`** (B-939, gleich dem Katalog-Leser):
    /// die jüngste Zeile mit EPG-Marker, sonst die jüngste Zeile. Ein `nil`-Marker nach dem ersten
    /// Import ist nie beabsichtigt — würde er gelesen, sähe die Playlist den gemeinsamen Altpool
    /// statt ihrer eigenen Generation. Eine neuere Duplikat-Zeile ohne Marker darf den Marker einer
    /// älteren deshalb nicht verdecken; die Zusammenführung der Schreiber rettet ihn ebenfalls.
    /// Bewusst OHNE Konsolidieren: Das gehört den Schreibern (Begründung dort), und diese Lesung
    /// läuft auf UI-nahen Kontexten, die nichts verändern sollen.
    static func activeGeneration(sourceID: UUID, in context: ModelContext) throws -> UUID? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: sourceID, in: context)?
            .activeProgrammeGeneration
    }

    /// Liest konsistent über den Umschwenk hinweg.
    ///
    /// **Das Problem:** Marker und Sendungszeilen sind zwei getrennte Abfragen. Liest jemand den
    /// Marker A, und schwenkt in genau diesem Moment ein Import auf B um und räumt A weg, filtert die
    /// anschließende Zeilen-Abfrage auf eine bereits gelöschte Generation — Ergebnis leer. Beim
    /// Gitter, das einen Marker für dutzende Abfragen wiederverwendet, wäre es teilweise gefüllt.
    ///
    /// **Warum die Nachprüfung ein Beweis ist und keine Heuristik:** Der Umschwenk speichert den
    /// Marker **vor** dem Räumen der alten Generation (Drei-Phasen-Ordnung in
    /// `replaceProgrammes(sourceID:streamingFrom:)`). Zeigt die zweite Marker-Lesung noch denselben
    /// Wert, war der neue Marker zu diesem Zeitpunkt also noch nicht gespeichert — und damit lag auch
    /// das Räumen zeitlich NACH der Zeilen-Abfrage. Marker unverändert ⇒ gelesener Stand vollständig,
    /// ohne Transaktion über beide Abfragen.
    ///
    /// **Diese Korrektheit hängt an der Phasenreihenfolge.** Wer dort je das Räumen vor den
    /// Marker-Commit zieht, bricht diese Nachprüfung unsichtbar mit. Der Vermerk steht auch dort.
    ///
    /// **Gedeckelte Wiederholung statt genau einer.** Die frühere Fassung
    /// wiederholte einmal und gab das zweite Ergebnis **ungeprüft** zurück — begründet damit, dass
    /// zwei Umschwenke Minuten auseinanderliegen, weil jeder einen vollständigen Import voraussetzt.
    /// Diese Begründung trägt nicht: Der **Array-Schreibweg** (Skip-Pfad, Anbieter nennt keine
    /// EPG-Adresse mehr) ist ein einzelner, millisekundenschneller Vorgang. Zwei Umschwenke dicht
    /// hintereinander sind damit real — und der zweite Wechsel konnte einen nur teilweise gelesenen
    /// Stand als gültig durchlassen.
    ///
    /// **Warum der Wertvergleich hier ausreicht und kein Revisionszähler nötig ist:
    /// ** Ein Vergleich auf Gleichheit könnte ein Hin-und-Zurück (A → B → A) nicht
    /// erkennen. Beide Schreibwege schreiben aber ausschließlich **frische** UUIDs als Marker, nie
    /// einen früheren Wert und inzwischen auch nie mehr `nil`. Markerwerte wiederholen sich damit
    /// nie, und „unverändert" heißt zwingend „es gab keinen Umschwenk" — nicht bloß „es sieht so
    /// aus". `nil` erscheint nur noch vor dem allerersten Import oder nach dem Löschen der Quelle;
    /// in beiden Fällen ist leer die Wahrheit, ein Hin-und-Zurück wäre also folgenlos.
    static func readConsistently<Result>(
        sourceID: UUID, in context: ModelContext, read: (UUID?) throws -> Result
    ) throws -> Result {
        try retryingOnGenerationChange(
            readGeneration: { try activeGeneration(sourceID: sourceID, in: context) }, read: read
        )
    }

    /// Die Wiederholungs-Politik allein — als eigene Funktion, damit sie ohne echten Store und ohne
    /// Zeitabhängigkeit prüfbar ist. Das Verschränken zweier Aktoren mitten im Aufruf lässt sich
    /// nicht deterministisch erzwingen; eine geskriptete Marker-Folge schon.
    ///
    /// **Der Deckel ist die Abbruchbedingung, nicht eine stille Kürzung.** Wiederholt wird, bis das
    /// Marker-Paar um eine Zeilen-Abfrage herum stabil ist; nach `maxReadAttempts` Versuchen wird
    /// `ChannelCacheError.inconsistentRead` geworfen **und protokolliert**. Bewusst kein „letztes
    /// Ergebnis trotzdem zurückgeben": Das wäre genau der ungeprüfte Stand, um den es hier geht.
    ///
    /// **Warum ein Wurf hier die mildere Folge ist als ein leeres Ergebnis:** Ein leeres Ergebnis ist
    /// von einer echten Programmlücke nicht unterscheidbar und wird als solche zwischengespeichert;
    /// ein Wurf hinterlässt keinen Eintrag, der nächste Aktualisierungstakt versucht es erneut.
    ///
    /// Erschöpfung setzt drei Marker-Wechsel innerhalb eines Millisekunden-Aufrufs voraus — ein
    /// Stolperdraht für einen unbekannten Schreiber, kein Pfad, den ein Nutzer erlebt.
    static func retryingOnGenerationChange<Result>(
        readGeneration: () throws -> UUID?, read: (UUID?) throws -> Result
    ) throws -> Result {
        try retryingOnChange(readToken: readGeneration, read: read).result
    }

    /// **Dieselbe Politik für jeden Vergleichswert** (B-905 PR 3): Die Lesereihenfolge vergleicht
    /// statt eines Markers die ganze Lesefassung (geordnete Liste aus Bestand und Marker, Plan §4.3).
    /// Geliefert wird das Ergebnis zusammen mit dem Wert, der vor UND nach der Lesung galt — genau
    /// der Stand, zu dem das Ergebnis gehört.
    ///
    /// Die Begründung für den reinen Wertvergleich (kein Hin-und-Zurück) trägt auch hier: Jeder
    /// Bestand in der Fassung trägt seinen Marker, und Marker wiederholen sich nie.
    static func retryingOnChange<Token: Equatable, Result>(
        readToken: () throws -> Token, read: (Token) throws -> Result
    ) throws -> (result: Result, token: Token) {
        for _ in 1...maxReadAttempts {
            // Jeder Versuch liest den Marker frisch — die Wiederholung arbeitet also nie gegen einen
            // Wert, der schon beim Betreten der Schleife veraltet war.
            let before = try readToken()
            let result = try read(before)
            if try readToken() == before { return (result, before) }
        }
        epgDiagnosticsLogger.error(
            "epg-read-failed type=inconsistentRead attempts=\(maxReadAttempts, privacy: .public)"
        )
        throw ChannelCacheError.inconsistentRead
    }

    /// Drei Lesungen: Der erste Wechsel ist der erwartete Fall (ein Umschwenk während des Lesens),
    /// der zweite deckt die Folge „Umschwenk, dann Skip-Pfad" ab. Wer danach noch wechselt, schreibt
    /// schneller, als ein Import laufen kann — dann ist Aufgeben ehrlicher als Weiterversuchen.
    static let maxReadAttempts = 3

    /// Schutzgrenze für eine angezeigte Beschreibung (B-890). Der Import kennt keine Längengrenze;
    /// ein ausreißender Feed soll die Anzeige nicht mit Megabytes füllen.
    static let maxDescriptionLength = 8_000

    /// **Die eine Normalisierung einer Beschreibung** (B-890) für Jetzt/Gleich und das Raster:
    /// Rand-Leerraum weg, leer wird `nil`, höchstens `maxDescriptionLength` Zeichen.
    static func normalizedDescription(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
        else { return nil }
        guard trimmed.count > maxDescriptionLength else { return trimmed }
        return String(trimmed.prefix(maxDescriptionLength))
    }

    /// Now/Next-Punktabfrage einer Senderzeile — index-gestützt über `[channelTvgID, stop]`.
    static func nowNext(
        tvgID: String, sourceID: UUID, activeGeneration: UUID?, at date: Date, limit: Int
    ) -> FetchDescriptor<CachedProgramme> {
        var descriptor = FetchDescriptor<CachedProgramme>(
            predicate: nowNextPredicate(
                tvgID: tvgID, sourceID: sourceID, activeGeneration: activeGeneration, at: date
            ),
            sortBy: [SortDescriptor(\.start)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// Fensterabfrage des EPG-Rasters (B-878 B2) — index-gestützt über `[channelTvgID, stop]`.
    ///
    /// Dasselbe Prädikat wie die Diagnosezählung (`stop > from && start < to`, Quelle, Generation,
    /// eigener Zweig für `nil`), nach `start` sortiert und gedeckelt. **Der Deckel schneidet vom
    /// Ende her ab**: Bei einem Feed mit mehr Sendungen als erwartet fehlt also die späteste, nie
    /// die gerade laufende.
    static func window(
        tvgID: String, sourceID: UUID, activeGeneration: UUID?, in window: Range<Date>, limit: Int
    ) -> FetchDescriptor<CachedProgramme> {
        var descriptor = FetchDescriptor<CachedProgramme>(
            predicate: windowPredicate(
                tvgID: tvgID, sourceID: sourceID, activeGeneration: activeGeneration, in: window
            ),
            sortBy: [SortDescriptor(\.start), SortDescriptor(\.stop)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// Kandidaten für genau eine Sendung — für die Beschreibung, die beim Antippen nachgeladen
    /// wird (`desc` gehört nicht in die Rasterabfrage). Gleiche Sichtbarkeitsregel; es wird das
    /// Fensterprädikat über `start..<stop` der Sendung wiederverwendet (ein Prädikat mit sechs
    /// Bedingungen bringt den Typprüfer zum Aufgeben, siehe oben). Der Aufrufer filtert danach auf
    /// Beginn, Ende und Titel.
    static func candidates(
        tvgID: String, sourceID: UUID, activeGeneration: UUID?, start: Date, stop: Date
    ) -> FetchDescriptor<CachedProgramme> {
        window(
            tvgID: tvgID, sourceID: sourceID, activeGeneration: activeGeneration,
            in: start..<max(stop, start.addingTimeInterval(1)), limit: 64
        )
    }

    private static func nowNextPredicate(
        tvgID: String, sourceID: UUID, activeGeneration: UUID?, at date: Date
    ) -> Predicate<CachedProgramme> {
        guard let generation = activeGeneration else {
            return #Predicate<CachedProgramme> {
                $0.channelTvgID == tvgID && $0.stop > date
                    && ($0.sourceID == sourceID || $0.sourceID == nil)
                    && $0.generation == nil
            }
        }
        return #Predicate<CachedProgramme> {
            $0.channelTvgID == tvgID && $0.stop > date
                && ($0.sourceID == sourceID || $0.sourceID == nil)
                && $0.generation == generation
        }
    }

    private static func windowPredicate(
        tvgID: String, sourceID: UUID, activeGeneration: UUID?, in window: Range<Date>
    ) -> Predicate<CachedProgramme> {
        let from = window.lowerBound
        let to = window.upperBound
        guard let generation = activeGeneration else {
            return #Predicate<CachedProgramme> {
                $0.channelTvgID == tvgID && $0.stop > from && $0.start < to
                    && ($0.sourceID == sourceID || $0.sourceID == nil)
                    && $0.generation == nil
            }
        }
        return #Predicate<CachedProgramme> {
            $0.channelTvgID == tvgID && $0.stop > from && $0.start < to
                && ($0.sourceID == sourceID || $0.sourceID == nil)
                && $0.generation == generation
        }
    }

    // MARK: - Abfragen je Bestand der Lesereihenfolge (B-905 PR 3)

    /// Jetzt/Gleich-Punktabfrage eines Bestands. `.ownLegacy` ist wörtlich der heutige Deskriptor;
    /// `.strict` liest nur Zeilen genau dieser Kennung und Generation — nie den Altpool (Plan §4.2
    /// Regel 4, C2).
    static func nowNext(
        tvgID: String, store: EPGReadStore, at date: Date, limit: Int
    ) -> FetchDescriptor<CachedProgramme> {
        guard case .strict(let generation) = store.access else {
            return nowNext(
                tvgID: tvgID, sourceID: store.storeID, activeGeneration: store.generation, at: date, limit: limit
            )
        }
        var descriptor = FetchDescriptor<CachedProgramme>(
            predicate: strictNowNextPredicate(
                tvgID: tvgID, sourceID: store.storeID, generation: generation, at: date
            ),
            sortBy: [SortDescriptor(\.start)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// Fensterabfrage eines Bestands; Unterscheidung wie bei `nowNext(tvgID:store:…)`.
    static func window(
        tvgID: String, store: EPGReadStore, in window: Range<Date>, limit: Int
    ) -> FetchDescriptor<CachedProgramme> {
        guard case .strict(let generation) = store.access else {
            return self.window(
                tvgID: tvgID, sourceID: store.storeID, activeGeneration: store.generation, in: window, limit: limit
            )
        }
        var descriptor = FetchDescriptor<CachedProgramme>(
            predicate: strictWindowPredicate(
                tvgID: tvgID, sourceID: store.storeID, generation: generation, in: window
            ),
            sortBy: [SortDescriptor(\.start), SortDescriptor(\.stop)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }

    /// Kandidaten für genau eine Sendung eines Bestands (Beschreibung beim Antippen).
    static func candidates(
        tvgID: String, store: EPGReadStore, start: Date, stop: Date
    ) -> FetchDescriptor<CachedProgramme> {
        window(tvgID: tvgID, store: store, in: start..<max(stop, start.addingTimeInterval(1)), limit: 64)
    }

    /// Alle sichtbaren Sendungen eines Bestands. Beide Zugriffsarten nutzen den heutigen Deskriptor:
    /// Er nimmt den Altpool schon heute nicht mit (`hasVisibleProgrammes`).
    static func allVisible(store: EPGReadStore) -> FetchDescriptor<CachedProgramme> {
        allVisible(sourceID: store.storeID, activeGeneration: store.generation)
    }

    private static func strictNowNextPredicate(
        tvgID: String, sourceID: UUID, generation: UUID, at date: Date
    ) -> Predicate<CachedProgramme> {
        #Predicate<CachedProgramme> {
            $0.channelTvgID == tvgID && $0.stop > date
                && $0.sourceID == sourceID && $0.generation == generation
        }
    }

    private static func strictWindowPredicate(
        tvgID: String, sourceID: UUID, generation: UUID, in window: Range<Date>
    ) -> Predicate<CachedProgramme> {
        let from = window.lowerBound
        let to = window.upperBound
        return #Predicate<CachedProgramme> {
            $0.channelTvgID == tvgID && $0.stop > from && $0.start < to
                && $0.sourceID == sourceID && $0.generation == generation
        }
    }

    /// Zählabfrage der B-599-Diagnose. `after` grenzt auf noch laufende/künftige Sendungen ein;
    /// `nil` zählt ohne Zeitbezug. Beide Formen teilen dasselbe Zeitfenster-Prädikat.
    static func count(
        tvgID: String, sourceID: UUID, activeGeneration: UUID?, after date: Date?
    ) -> FetchDescriptor<CachedProgramme> {
        FetchDescriptor<CachedProgramme>(
            predicate: windowPredicate(
                tvgID: tvgID, sourceID: sourceID, activeGeneration: activeGeneration,
                in: (date ?? .distantPast)..<Date.distantFuture
            )
        )
    }

    /// Alle sichtbaren Sendungen einer Quelle — Snapshot-API für Aufrufer außerhalb der Oberfläche.
    static func allVisible(sourceID: UUID, activeGeneration: UUID?) -> FetchDescriptor<CachedProgramme> {
        guard let generation = activeGeneration else {
            return FetchDescriptor<CachedProgramme>(
                predicate: #Predicate<CachedProgramme> {
                    $0.sourceID == sourceID && $0.generation == nil
                }
            )
        }
        return FetchDescriptor<CachedProgramme>(
            predicate: #Predicate<CachedProgramme> {
                $0.sourceID == sourceID && $0.generation == generation
            }
        )
    }

    /// Sonderfall der B-564-Migration: Sie schreibt nur `channelTvgID` um und muss dabei
    /// **generations-agnostisch** arbeiten — sie läuft vor dem Staging-Schreiben und soll auch
    /// Zeilen erreichen, die noch keiner sichtbaren Generation angehören. Bewusst hier und nicht
    /// als roher Deskriptor an der Aufrufstelle, damit die Suche nach `FetchDescriptor<CachedProgramme>`
    /// weiterhin nur diesen Typ findet.
    static func legacyIDMigration(rawID: String, sourceID: UUID, limit: Int) -> FetchDescriptor<CachedProgramme> {
        var descriptor = FetchDescriptor<CachedProgramme>(
            predicate: #Predicate<CachedProgramme> {
                $0.channelTvgID == rawID && ($0.sourceID == sourceID || $0.sourceID == nil)
            }
        )
        descriptor.fetchLimit = limit
        return descriptor
    }
}
