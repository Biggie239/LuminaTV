import Foundation
import os
import SwiftData
import IPTVModels

let catalogSwapLogger = Log.catalogSwap

/// **Der Generations-Lebenszyklus des Katalogs (B-612 PR 2)** — das Gegenstück zu
/// `ChannelCacheRepository+ProgrammeGenerations.swift`, nach demselben Rezept, aber bewusst als
/// eigener Ablauf.
///
/// **Warum kein gemeinsamer Code mit dem EPG-Umschwenk:** Das steht als Zuschnitt-Regel in dessen
/// Doku und gilt weiterhin. Der Katalog schwenkt **je Art** um, über **drei** Tabellen hinweg und
/// mit einem Ableitungsstempel im Gepäck. Eine gemeinsame Naht müsste all das als Parameter
/// durchreichen — genau der Punkt, an dem die dortige Regel sagt: zu weit gegangen.
///
/// **Die Abbruch-Regel dieser Datei, präzise** (B-612 PR 3): Genau **ein** Checkpoint, am Ende von
/// Phase ② und vor deren abschließendem `save()`. Er trägt die Korrektheit für den ganzen
/// Schreiblauf — ein abgebrochener Lauf wird nie sichtbar.
///
/// **In ③ (Marker), ④ (Nachlauf) und jedem Räum- oder Fehlerpfad steht keiner, und das ist
/// bindend.** Nach einem Abbruch gilt die Aufgabe dauerhaft als abgebrochen; eine Prüfung dort
/// würde sofort zuschlagen und das Aufräumen selbst abbrechen. Der Umschwenk läuft deshalb immer
/// zu Ende — Millisekunden.
extension ChannelCacheRepository {

    /// Führt einen Katalog-Schreibvorgang unter einer frischen Generation aus und schwenkt am Ende
    /// um — **die einzige Stelle, an der Katalog-Marker gesetzt werden.**
    ///
    /// `scopedKind: nil` schwenkt alle drei Arten (M3U-Import, gemischte DTOs), sonst genau eine
    /// (die kind-getrennten Xtream-Stufen).
    ///
    /// **Bewusst synchron** (`throws`, nicht `async`), aus demselben Grund wie beim EPG: So gibt es
    /// strukturell keine Unterbrechung mitten im Umschwenk — eine Eigenschaft des Typs, keine
    /// Konvention, an die sich jemand erinnern muss. Der Aufrufer hält bereits das Schreibtor.
    ///
    /// Ablauf: ① Reste abgebrochener Läufe räumen; ② `write` schreibt **neben** dem Bestand, der
    /// die ganze Zeit sichtbar bleibt; ③ Umschwenk — NUR Marker (und der Ableitungsstempel), mit
    /// eigenem `save()`; ④ Nachlauf außerhalb des Fehlerpfads, reine Platzrückgabe.
    ///
    /// `metaUpdate` läuft in ③ am selben Meta-Satz und im selben `save()` wie die Marker (B-708).
    /// **Das ist der ganze Zweck des Parameters:** Was der Schreiblauf über die Quelle gelernt hat,
    /// darf nur dann gelten, wenn auch sein Bestand gilt. Vor dem Umschwenk gesetzt, überlebte es
    /// einen Abbruch und beschriebe einen Katalog, den es nie gegeben hat.
    ///
    /// `episodeMemoryWrite` (B-726 PR2, Schritt D) läuft ebenfalls in ③, NACH `metaUpdate` und vor
    /// dem abschließenden `save()` — dieselbe Begründung, und dazu:
    /// Der Verschwunden-Diff ist bereits in `write` (Phase ②) vollständig berechnet;
    /// hier wird nur noch das fertige Ergebnis eingefügt. Bewusst OHNE eigenes `save()` und OHNE
    /// `Task.checkCancellation()` — beides ist in ③ durch die Datei-Doku verboten (ein
    /// Zwischen-Save schriebe den bereits gesetzten Marker mit fest, ein Abbruchpunkt hier würde
    /// das Aufräumen selbst abbrechen).
    ///
    /// **`episodeMemoryWrite` bekommt das Ergebnis von `write` als Parameter, statt es sich aus
    /// einer gemeinsam eingefangenen `var` zu holen.** Zwei escaping Closures, die dieselbe lokale
    /// Variable einfangen, meldet Swift 6 als potenzielles Datenrennen (`SendingRisksDataRace`) —
    /// selbst wenn beide nachweislich sequenziell im selben Aktor-Aufruf laufen. Der Rückgabewert
    /// von `write` ist der schon vorgesehene, Region-saubere Kanal für genau diesen Fall.
    func withCatalogGenerationSwap<T>(
        sourceID: UUID, scopedKind: ChannelKind?, metaUpdate: ((CachedSourceMeta) -> Void)? = nil,
        episodeMemoryWrite: ((T) throws -> Void)? = nil,
        write: (UUID) throws -> T
    ) throws -> T {
        let kinds = Self.swappedKinds(scopedKind)

        // B-634: Der Aufräumlauf kann eine remote gelöschte Quelle nur dann hinter dem hier
        // gehaltenen Tor einreihen, wenn ihre Meta-Zeile VOR den ersten Batch-Zeilen dauerhaft
        // existiert. Danach ist die frühere Lebensdauer-Prüfung erneut zu bestätigen; fiel die
        // Quelle genau in dieses Fenster weg (`ImportError.sourceRemoved`), räumt dieser Besitzer
        // seinen Platzhalter selbst. Ein Lesefehler ist dagegen keine bestätigte Löschung (B-946)
        // und bricht nur den Umschwenk ab, ohne den vorhandenen Bestand anzufassen.
        try registerSourceForCacheCleanup(sourceID: sourceID)
        do {
            try catalogOwnerCheckInSwapForTest?()
            try requireSourceRow(sourceID)
        } catch ImportError.sourceRemoved {
            try? removeAllLocked(sourceID: sourceID)
            throw ImportError.sourceRemoved
        }

        // ① Waisen abgebrochener Läufe. Muss VOR dem Staging laufen: Danach wäre die frische
        // Generation selbst „nicht die aktive" und fiele der Räumung zum Opfer.
        //
        // **Geschützt wird, was die Auswahl nennt UND was die erhaltene Zeile danach nennt (B-938,
        // B-939).** Beides ist dieselbe Wahl (`SourceMetaSelection`): Die Zusammenführung überträgt den
        // Marker der gewählten Zeile auf den Überlebenden, der Leser sieht vorher wie nachher
        // dasselbe. Trotzdem werden beide Seiten gezählt — ein Unterschied wäre ein Fehler in der
        // Zusammenführung, und dann entfällt ① für diese Art, statt einen lesbaren Bestand zu
        // löschen. Geräumt wird dann erst nach dem gespeicherten Umschwenk (④).
        //
        // Die Auswahl wird VOR der Zusammenführung gelesen: Sie löscht Zeilen und verändert den
        // Überlebenden, bevor der Umschwenk gespeichert ist.
        let rowsBefore = try modelContext.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        let namedBefore = Dictionary(uniqueKeysWithValues: kinds.map { kind in
            (kind, SourceMetaSelection.selectMetaRow(for: .catalog(kind), among: rowsBefore)?
                .activeChannelGeneration(for: kind))
        })
        let keptRow = try consolidatedSourceMeta(sourceID: sourceID)
        for kind in kinds {
            let markers: Set<UUID?> = [namedBefore[kind] ?? nil, keptRow?.activeChannelGeneration(for: kind)]
            guard markers.count <= 1 else { continue }
            try removeAbandonedCatalogGenerations(
                sourceID: sourceID, kind: kind, activeGeneration: markers.first ?? nil
            )
        }
        let stagingGeneration = UUID()

        let result: T
        do {
            // ② Der neue Bestand entsteht unsichtbar. Alle Inhalts-`save()`s liegen hier drin.
            result = try write(stagingGeneration)
            // **Der EINE Korrektheits-Anker gegen Abbrüche** (B-612 PR 3).
            // Er steht am Ende von ②, vor jeder Marker-Mutation.
            //
            // **Warum genau hier und nicht in jeder Schleife:** „An jede Schleife einen
            // Abbruchpunkt" ist eine Negativliste, die nie fertig wird — drei Anläufe, sechs
            // Fehler, immer dieselbe Klasse. Hier dagegen ist die Zusage eine Eigenschaft der
            // einzigen Stelle, die überhaupt Marker setzt: **Ein abgebrochener Lauf wird niemals
            // sichtbar**, ganz gleich welche Schleife in ② ihre eigene Prüfung vergisst.
            //
            // Abbruchpunkte weiter innen sind damit reine **Reaktionszeit** — sie ersparen dem
            // Nutzer Wartezeit, tragen aber keine Korrektheit mehr. Das ist die Trennung, an der
            // sich künftige Ergänzungen messen lassen.
            try Task.checkCancellation()
            try modelContext.saveUnlessResetting()

            // ③ Der eigentliche Umschwenk.
            //
            // **Bewusst OHNE das Räumen des alten Bestands.** Ein `delete(model:where:)` wirkt
            // sofort auf Store-Ebene und ist NICHT Teil der Transaktion (in
            // `SwiftDataBulkDeleteSemanticsTests` gemessen). Beides in einen `save()` zu legen sähe
            // atomar aus, wäre es aber nicht: Würfe dieser `save()` — bei doppelt belegtem
            // Speicher das realistische Szenario —, wäre der alte Bestand durch das
            // Store-Level-Delete schon weg und der Fehlerpfad löschte zusätzlich den neuen.
            // Totalverlust, also genau der Schaden, den dieser Umbau verhindern soll.
            //
            // Feldänderungen sind dagegen zurücknehmbar (ebenfalls gemessen). Die Marker allein
            // sind damit ein echter, unteilbarer Umschalter.
            //
            // **An dieser Reihenfolge hängen drei Beweise anderswo:** die Nachprüfung beim Lesen
            // (`ChannelFetch.readConsistently`), der Ausweichzweig der Gruppen-Heilung
            // (`persistedGroupSummaries`) und — nur mittelbar, aber teuer — der Heilungs-Auslöser
            // in `groups(sourceIDs:kind:)`: Schwenkte der Marker, bevor die Gruppenzeilen
            // gespeichert sind, sähe der Lesepfad eine Quelle ohne Kategorien der aktiven
            // Generation und stieße mitten im Import einen vollen Kanal-Scan an.
            let meta = try setActiveChannelGenerations(
                stagingGeneration, kinds: kinds, sourceID: sourceID
            )
            metaUpdate?(meta)
            // **Der Ableitungsstempel gehört in DIESEN `save()`**, nicht davor: Er sagt „dieser
            // Serienbestand ist mit der aktuellen Ableitung gebaut". Würde er vor dem Marker
            // gültig, hielte `needsSeriesDirectoryHeal` einen noch unsichtbaren Bestand für
            // erledigt; danach wäre es umgekehrt. Beide müssen im selben Moment kippen.
            if kinds.contains(.series) {
                try stampDerivationVersion(sourceID: sourceID)
            }
            // B-726 PR2: die Episoden-Erinnerung schreibt im selben Moment wie der Umschwenk
            // selbst — echt unteilbar mit ihm (siehe Parameter-Doku oben).
            try episodeMemoryWrite?(result)
            try modelContext.saveUnlessResetting()
        } catch {
            // Der `catch` umfasst bewusst auch das Speichern der Marker. Unbestätigte Änderungen —
            // eingefügte Zeilen wie Marker-Feldänderungen — werden verworfen; sonst schriebe sie
            // irgendein späterer `save()` doch noch fest.
            modelContext.rollback()
            // Die bereits zwischengespeicherten Staging-Zeilen wegräumen. Es wird NICHT
            // umgeschwenkt, der bisherige Katalog bleibt also unangetastet sichtbar. Scheitert
            // selbst das Räumen, bleiben sie als verwaiste Generation liegen — unsichtbar, und ①
            // des nächsten Imports nimmt sie mit.
            try? deleteCatalogRows(sourceID: sourceID, onlyGeneration: stagingGeneration)
            try? modelContext.saveUnlessResetting()
            throw error
        }

        // ④ Nachlauf, AUSSERHALB des `catch`. Der Umschwenk ist vollzogen und der neue Stand allein
        // sichtbar; das Räumen ist reine Platzrückgabe. Ein Fehler wird nur protokolliert und darf
        // die jetzt AKTIVE Generation unter keinen Umständen anfassen.
        reclaimSpaceAfterCatalogSwap(
            sourceID: sourceID, kinds: kinds, activeGeneration: stagingGeneration
        )
        return result
    }

    /// Test-Seam (intern, Muster `healInTwoStepsForTest`): Er reicht die Staging-Generation und den
    /// Kontext des Aktors durch, sodass ein Test an genau der interessanten Stelle werfen kann —
    /// ohne Haltepunkt im Produktivpfad. Ein echter Fehlschlag (volle Platte, Prozessende) ist
    /// nicht deterministisch herbeizuführen; das Verhalten danach ist aber der ganze Wert dieses
    /// Verfahrens und darf deshalb nicht ungeprüft bleiben.
    /// `metaUpdate`/`episodeMemoryWrite` (B-726 PR2): additive Erweiterung des Seams, damit Tests
    /// auch einen Fehlschlag GENAU in Phase ③ auslösen können (z.B. innerhalb der
    /// Episoden-Erinnerungsschreibung) — vorher konnte dieser Seam nur Fehler in Phase ② (`write`)
    /// simulieren. `episodeMemoryWrite` bekommt hier bewusst den `ModelContext`, damit Testcode
    /// (außerhalb des Aktors) ohne eigenen Zugriff auf `self.modelContext` schreiben kann —
    /// dieselbe Begründung wie beim vorhandenen `write`-Parameter.
    func swapForTest(
        sourceID: UUID, scopedKind: ChannelKind?,
        metaUpdate: ((CachedSourceMeta) -> Void)? = nil,
        episodeMemoryWrite: ((ModelContext) throws -> Void)? = nil,
        write: (UUID, ModelContext) throws -> Void
    ) throws {
        try withCatalogGenerationSwap(
            sourceID: sourceID, scopedKind: scopedKind, metaUpdate: metaUpdate,
            episodeMemoryWrite: episodeMemoryWrite.map { closure in
                { (_: Void) in try closure(self.modelContext) }
            }
        ) { staging in
            try write(staging, modelContext)
        }
    }

    /// Ein `nil`-Scope meint alle drei Arten — der M3U-Import trägt gemischte DTOs und ersetzt den
    /// gesamten Katalog der Quelle.
    ///
    /// **Arten ohne Zeilen schwenken mit, und das ist Absicht:** Eine Playlist ohne Filme bedeutet
    /// „diese Quelle hat keine Filme". Den Marker dort stehen zu lassen, ließe vom Anbieter
    /// entfernte Inhalte als Geister weiterleben — und bräche die bisherige Zusage des ungescopten
    /// Replace, das den ganzen Bestand der Quelle ersetzt.
    static func swappedKinds(_ scopedKind: ChannelKind?) -> [ChannelKind] {
        guard let scopedKind else { return ChannelKind.allCases }
        return [scopedKind]
    }

    /// Setzt die Marker der betroffenen Arten — **ohne** `save()`, der Aufrufer bündelt ihn.
    ///
    /// Über `consolidatedSourceMeta` wie der EPG-Umschwenk: Lägen zwei
    /// Meta-Zeilen für die Quelle vor, pflegte dieser Umschwenk sonst die eine, während die Lesung
    /// die andere nimmt — der gesamte frisch importierte Katalog bliebe unsichtbar.
    ///
    /// **Nichtoptionale Generation, und das sichert eine Invariante über den Compiler:** Die
    /// Nachprüfung beim Lesen vergleicht Markerwerte auf Gleichheit. Das trägt nur, solange ein
    /// Wert nie wiederkehrt — insbesondere nie wieder auf „noch nie umgeschaltet" zurückfällt.
    ///
    /// Gibt den gepflegten Meta-Satz zurück, damit ein Aufrufer weitere Felder **an derselben
    /// Zeile** mitschwenken kann (B-708) — ein zweiter Zugriff könnte bei doppelten Meta-Zeilen
    /// eine andere erwischen als die hier gepflegte.
    @discardableResult
    func setActiveChannelGenerations(
        _ generation: UUID, kinds: [ChannelKind], sourceID: UUID
    ) throws -> CachedSourceMeta {
        let meta: CachedSourceMeta
        if let existing = try consolidatedSourceMeta(sourceID: sourceID) {
            meta = existing
        } else {
            // Kein echter Zeitstempel — der Import ist hier noch nicht durch. `lastRefreshed`
            // bildet den Platzhalter auf „noch nie" ab (Begründung dort).
            meta = CachedSourceMeta(
                sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed
            )
            modelContext.insert(meta)
        }
        for kind in kinds {
            meta.setActiveChannelGeneration(generation, for: kind)
            // **B-724: Der Sortier-Stempel schwenkt mit der Generation, nicht danach.** Beide
            // beschreiben dieselbe Zusage — „die frisch geschriebenen Zeilen dieser Art sind ab
            // jetzt die sichtbaren" —, und nur gemeinsam geschrieben kann kein Zustand entstehen,
            // in dem der Katalog nach einer Spalte sortiert, die für die sichtbaren Zeilen noch
            // leer ist. Ein Stempel am Ende des Imports hätte genau dieses Fenster geöffnet, und
            // zwar je Xtream-Stufe einmal.
            meta.setSortTitleVersion(TitleSanitizer.displayTitleVersion, for: kind)
            // **B-908: Dasselbe für die Titel-Kennung** — `insertChannels` hat sie für jede Zeile
            // dieser Lieferung berechnet, der Stempel kippt im selben `save()` wie der Marker.
            // Das M3U-Serienverzeichnis (`CachedSeries`) schwenkt mit der Art `.series` um und
            // trägt seinen eigenen Stempel (auch ein leeres Xtream-Verzeichnis ist „gruppiert").
            // Ein abgebrochener Lauf erreicht diese Zeile nie (Abbruchpunkt vor ③).
            meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: kind)
            if kind == .series { meta.seriesDirectoryTitleKeyVersion = TitleIdentity.ruleVersion }
        }
        return meta
    }

    /// Räumt Reste abgebrochener Läufe EINER Art — alles, was weder die aktive Generation trägt
    /// noch (bei fehlendem Marker) generationslos ist.
    ///
    /// **Zeitpunkt bewusst „zu Beginn des nächsten Imports" und kein Job beim App-Start:** Waisen
    /// sind unsichtbar, je Art auf eine Generation begrenzt (① räumt vor jedem neuen Staging) und
    /// heilen beim nächsten Import oder beim Löschen der Quelle. Den Start dafür zu belasten wäre
    /// der schlechtere Tausch. Ein Store-Level-Bulk-Delete materialisiert nichts, Regel 7 bleibt
    /// gewahrt.
    func removeAbandonedCatalogGenerations(
        sourceID: UUID, kind: ChannelKind, activeGeneration: UUID?
    ) throws {
        let kindRaw = kind.rawValue
        guard let activeGeneration else {
            // Kein Marker → die generationslosen Zeilen SIND der sichtbare Bestand. Geräumt wird
            // hier nur, was einer fremden Generation angehört.
            try modelContext.delete(
                model: CachedChannel.self,
                where: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation != nil
                }
            )
            try modelContext.delete(
                model: CachedChannelGroup.self,
                where: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation != nil
                }
            )
            if kind == .series {
                try modelContext.delete(
                    model: CachedSeries.self,
                    where: #Predicate { $0.sourceID == sourceID && $0.generation != nil }
                )
            }
            try modelContext.saveUnlessResetting()
            return
        }
        // Marker gesetzt → sichtbar ist ausschließlich diese Generation. Alles andere ist Abfall:
        // fremde Generationen aus abgebrochenen Läufen UND generationslose Zeilen, die ein
        // fehlgeschlagener Nachlauf stehen gelassen hat.
        //
        // **Zwei Löschvorgänge je Tabelle, und zwar zwingend:** In SQL ergibt `NULL != 'G'` nicht
        // „wahr", sondern „unbekannt" — ein `generation != active`-Prädikat erfasst die
        // generationslosen Zeilen deshalb NICHT. Auf der EPG-Seite ließ der erste Entwurf sie
        // genau so dauerhaft liegen.
        try deleteCatalogRows(sourceID: sourceID, kind: kind, exceptGeneration: activeGeneration)
        try modelContext.saveUnlessResetting()
    }

    /// PHASE ④ — reine Platzrückgabe, **niemals** eine Korrektheitsfrage.
    ///
    /// Läuft NACH dem Umschwenk: Der neue Stand ist bereits allein sichtbar. Ein Fehler wird nur
    /// protokolliert und darf die jetzt aktive Generation unter keinen Umständen anfassen — genau
    /// das war der Totalverlust-Pfad des ersten EPG-Entwurfs. Bleiben Reste liegen, sind sie
    /// unsichtbar, und ① des nächsten Imports nimmt sie mit.
    private func reclaimSpaceAfterCatalogSwap(
        sourceID: UUID, kinds: [ChannelKind], activeGeneration: UUID
    ) {
        do {
            for kind in kinds {
                try deleteCatalogRows(
                    sourceID: sourceID, kind: kind, exceptGeneration: activeGeneration
                )
            }
            try modelContext.saveUnlessResetting()
        } catch {
            catalogSwapLogger.error(
                """
                catalog-swap-cleanup fehlgeschlagen sourceID=\(sourceID, privacy: .public) — \
                neuer Katalog ist aktiv, alter Bestand bleibt als unsichtbarer Rest liegen
                """
            )
        }
    }

    /// Alles einer Art AUSSER der genannten Generation — inklusive der generationslosen Zeilen
    /// (zwei Löschvorgänge, Begründung siehe `removeAbandonedCatalogGenerations`).
    private func deleteCatalogRows(
        sourceID: UUID, kind: ChannelKind, exceptGeneration generation: UUID
    ) throws {
        let kindRaw = kind.rawValue
        try modelContext.delete(
            model: CachedChannel.self,
            where: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == nil
            }
        )
        try modelContext.delete(
            model: CachedChannel.self,
            where: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.generation != generation
            }
        )
        try modelContext.delete(
            model: CachedChannelGroup.self,
            where: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == nil
            }
        )
        try modelContext.delete(
            model: CachedChannelGroup.self,
            where: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.generation != generation
            }
        )
        guard kind == .series else { return }
        try modelContext.delete(
            model: CachedSeries.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedSeries.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != generation }
        )
    }

    /// Der Fehlerpfad: nur die eigenen Staging-Zeilen, über alle drei Tabellen. Bewusst über ALLE
    /// Arten statt über den Scope — die Staging-Generation ist frisch, sie kann in keiner anderen
    /// Art vorkommen, und ein enger Scope würde nur eine Fehlerquelle öffnen.
    private func deleteCatalogRows(sourceID: UUID, onlyGeneration generation: UUID) throws {
        try modelContext.delete(
            model: CachedChannel.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
        try modelContext.delete(
            model: CachedChannelGroup.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
        try modelContext.delete(
            model: CachedSeries.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
    }
}
