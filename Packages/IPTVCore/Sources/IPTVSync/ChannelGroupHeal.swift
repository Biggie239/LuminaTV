import Foundation
import SwiftData
import IPTVModels

/// Selbstheilung des Gruppen-Verzeichnisses — ausgelagert aus `ChannelGroupDirectory.swift`
/// (B-609, T-007-Muster wie B-528/B-594: file_length-Cap). Reine Verschiebung bis auf
/// die neue Import-Sperre, die unten ausführlich begründet ist.
extension ChannelCacheRepository {
    /// Batch-Größe des Heal-Scans — gleicher Wert wie die Insert-Batches in `insertChannels`
    /// und der Serien-Rederive-Scan.
    private static let healBatchSize = 2000

    /// Selbstheilungs-Scan für EINE Quelle/EIN `kind` (siehe `groups(sourceIDs:kind:)`-Doc): liest
    /// den Bestand dieser (sourceID, kind)-Kombination **in Batches** (einfaches Gleichheits-
    /// Prädikat, DB-seitig gefiltert — kein Array-`contains`), gruppiert in Swift und persistiert
    /// das Ergebnis als `CachedChannelGroup`-Zeilen, bevor es zurückgegeben wird. Bei einer Quelle
    /// ohne Kanäle dieses `kind` wird nichts persistiert (leerer Rückgabewert) — ein erneuter
    /// Leer-Scan bei einem künftigen Aufruf ist unkritisch (Mikrosekunden).
    ///
    /// **Gebatcht seit B-609 (Regel 7).** Vorher holte ein einziger `fetch` ohne `fetchLimit` den
    /// KOMPLETTEN Bestand — bei einem sechsstelligen Live-Katalog alles auf einmal im Speicher,
    /// auf der Apple TV der klassische Jetsam-Kandidat. Das war lange tolerierbar, weil der Heal
    /// praktisch nur Legacy-Bestände traf. Mit der Vorab-Entwertung aus B-609 wurde er zeitweise
    /// der reguläre Erholungsweg nach jedem abgebrochenen Serien-Import; seit B-612 PR 2 ist er
    /// wieder der Ausnahmefall — ein Abbruch lässt den alten Bestand vollständig stehen. Die
    /// Deckelung bleibt trotzdem: Legacy-Bestände gibt es weiterhin. Aggregiert wird nur der
    /// Zähler je Gruppe, es entsteht also kein Array über den Gesamtbestand.
    ///
    /// Sortierung ist Pflicht, nicht Kosmetik: Ohne deterministische Reihenfolge kann ein
    /// `fetchOffset`-Cursor Zeilen doppelt sehen oder überspringen. Bewusst `streamID` **allein**
    /// — das ist die dritte Spalte des Index `[sourceID, kindRawValue, streamID]` (B-472), der
    /// Cursor läuft damit rein über den Index. Jede zusätzliche Spalte fiele aus dem Index und
    /// erzwänge eine Sortierung über den gefilterten Gesamtbestand, und zwar bei JEDER Seite
    /// erneut — genau der Aufwand, den die Batches vermeiden sollen. `importOrder` (wie in
    /// `rederiveSeriesChannels`) wird hier nicht gebraucht: Der Heal aggregiert nur Zähler, die
    /// Reihenfolge geht in das Ergebnis nicht ein.
    /// Intern statt private (B-609, Datei-Split): der Lesepfad `groups(sourceIDs:kind:)`
    /// in `ChannelGroupDirectory.swift` ruft die Heilung über die Dateigrenze.
    func heal(sourceID: UUID, kind: ChannelKind) async throws -> [ChannelGroupSummary] {
        // Lesepfad schreibt. Während eines Resets keine Heilung — die Tabellen sind
        // gleich leer, und das Nachfegen soll nicht gegen frische Zeilen laufen.
        guard ActivityQuiesce.current.mayStart() else { return [] }
        // Token VOR dem Scan: Er hält fest, wie der Import-Zustand beim
        // START aussah — nur so lässt sich am Ende erkennen, ob ein Import den Scan überlappt
        // hat. Eine Prüfung nur am Ende war blind für Importe, die komplett innerhalb des
        // Scans lagen (Begründung: `ImportActivityRegistry.mayCommit`).
        let token = ImportActivityRegistry.shared.beginScan(sourceID: sourceID)
        // **Einmal lesen, für Scan UND Stempel (B-612).** Der Heal zählt aus den Kanalzeilen die
        // Gruppentabelle neu; beides muss denselben Bestand meinen. Und der Stempel ist nicht
        // optional: Ohne ihn wären die geschriebenen Zeilen unter dem Generationsfilter des
        // Lesepfads unsichtbar, die Quelle bliebe für immer „unversorgt" — der Heal liefe bei
        // JEDEM Listenbesuch erneut über den gesamten Bestand und legte dabei weitere unsichtbare
        // Zeilen an. Kein `readConsistently`: Wechselt der Marker während des Scans, läuft ein
        // Import, und das Token-Tor unten verwirft den Commit ohnehin.
        let scannedGeneration = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: kind, in: modelContext
        )
        let counts = try collectGroupCounts(sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration)
        guard let counts else { return [] }
        return try await commitGroupCounts(
            counts, sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration, token: token
        )
    }

    /// Der Scan. Getrennt vom Schreiben, damit sich die Überlappung im Test ohne Timing und
    /// ohne Haltepunkt im Produktivpfad herstellen lässt: Der Test sammelt, simuliert dann per
    /// `begin`/`end` einen Import und ruft erst danach das Schreiben.
    /// `nil` heißt „Quelle hat gar keine Kanäle dieses `kind`" — dann wird nichts geschrieben.
    private func collectGroupCounts(
        sourceID: UUID, kind: ChannelKind, scannedGeneration: UUID?
    ) throws -> [String?: Int]? {
        var descriptor = ChannelFetch.healScan(
            sourceID: sourceID, kind: kind, generation: scannedGeneration, limit: Self.healBatchSize
        )

        var counts: [String?: Int] = [:]
        // B-425: Serien statt Episoden zählen (Regel wie `replaceChannelGroups`) — Bestände VOR
        // dem Schema-Ausbau tragen noch keinen `seriesKey` (Identität fällt auf die streamID
        // zurück, Zähler = Episoden); heilt sich mit dem Serien-Verzeichnis-Heal bzw. dem
        // nächsten Refresh. Die Identitäts-Mengen leben über die Batches hinweg, weil dieselbe
        // Serie in mehreren Batches auftauchen kann — sie wachsen mit der Zahl der SERIEN, nicht
        // der Episoden, und sind damit um Größenordnungen kleiner als der Kanalbestand.
        var identities: [String?: Set<String>] = [:]
        var offset = 0
        var scannedAny = false
        while true {
            descriptor.fetchOffset = offset
            let batch = try modelContext.fetch(descriptor)
            if batch.isEmpty { break }
            scannedAny = true
            for channel in batch {
                let groupTitle = Self.foldEmptyGroupTitle(channel.groupTitle)
                if kind == .series {
                    identities[groupTitle, default: []].insert(channel.seriesKey ?? channel.streamID)
                } else {
                    counts[groupTitle, default: 0] += 1
                }
            }
            offset += batch.count
        }
        guard scannedAny else { return nil }
        if kind == .series {
            counts = identities.mapValues(\.count)
        }
        return counts
    }

    /// Das Schreiben — mit Token-Validierung davor.
    private func commitGroupCounts(
        _ counts: [String?: Int], sourceID: UUID, kind: ChannelKind, scannedGeneration: UUID?,
        token: ImportActivityScanToken
    ) async throws -> [ChannelGroupSummary] {
        // **Import-Sperre (B-609).**
        //
        // Der gescannte Bestand ist wertlos, wenn ein Import ihn zwischenzeitlich ersetzt hat.
        // Ein Heal, der einen Teilbestand persistiert, kann NACH `replaceChannelGroups` fertig
        // werden und dessen korrekte Zähler überschreiben — das überlebt einen ansonsten
        // ERFOLGREICHEN Import. Erreichbar aus acht Lesepfaden, darunter das Live-Zapping.
        //
        // Geprüft wird über den Token, nicht über eine Momentaufnahme: Ein Import, der komplett
        // INNERHALB des Scans lag, wäre am Ende nicht mehr „aktiv" und käme durch (Begründung
        // und die vier abgedeckten Verschachtelungen: `ImportActivityRegistry.mayCommit`).
        guard ImportActivityRegistry.shared.mayCommit(token) else {
            // Hat der Import inzwischen fertig geschrieben, steht die Wahrheit bereits im Store —
            // dann sind DIESE Zeilen die richtige Antwort und nicht die veralteten Scan-Zahlen.
            // Ist dort nichts (Import abgebrochen oder noch mittendrin), bleiben die gerechneten
            // Zahlen als flüchtiges Ergebnis: Bewusst nicht „leere Liste", das legte während
            // jedes Imports das Zapping und die Entdecken-Bühne lahm.
            //
            // **Ohne `scannedGeneration`**: Dieser Zweig läuft
            // ausgerechnet dann, wenn ein Import dazwischenkam — die Generation von VOR dem Scan
            // ist hier also die eine, die sicher nicht mehr gilt. Er liest den Marker selbst.
            return try await fallbackSummaries(
                counts, sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration
            )
        }

        // Idempotent-Schreiben: zwei parallele `groups()`-Aufrufe
        // auf FRISCHEN Actor-Instanzen (je ein eigener `ModelContext` desselben Containers) können
        // denselben unversorgten Bestand beide als „noch nicht geheilt" sehen und parallel heilen
        // wollen — ohne dieses Löschen unmittelbar VOR dem eigenen Insert würde ein zweiter Lauf
        // seine Zeilen NEBEN die des ersten einfügen (doppelte `CachedChannelGroup`-Zeilen,
        // doppelte `ForEach`-IDs in der UI). Räumt ein zwischenzeitlich committeter Parallel-Lauf
        // zuerst auf, holt DIESER Lauf ihn hier ein, bevor er seine eigenen (identisch berechneten)
        // Zeilen einfügt — das Endergebnis ist ein einziger korrekter Zeilensatz, unabhängig davon,
        // welcher der beiden Läufe zuletzt speichert. Schließt das Zeitfenster nicht vollständig
        // (zwei exakt gleichzeitige Läufe können ihr jeweiliges Löschen VOR dem Insert des anderen
        // ausführen) — der Lesepfad (`groups(sourceIDs:kind:)`) dedupliziert deshalb zusätzlich
        // defensiv, siehe dortiger Kommentar.
        // **Nur die eigene Generation räumen** (B-612 PR 2). Das Schreibtor serialisiert jetzt
        // den Commit mit einem Import; die Eingrenzung bleibt trotzdem nötig, damit ein künftiger
        // Aufrufer oder ein abgebrochener Altbestand nie fremdes Staging erfasst. Sie erhält zudem
        // die idempotente Zusage für parallele Heiler: kein doppelter Zeilensatz.
        return try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                // Das Warten auf beide Tore ist ein neuer Unterbrechungspunkt: Ein Import kann
                // zwischen der ersten Token-Prüfung oben und dem Eintritt hier vollständig
                // durchgelaufen sein. Unter dem Quellentor erneut prüfen; ab JETZT kann kein
                // Import mehr vor unserem synchronen Delete/Insert/Save gewinnen.
                guard ImportActivityRegistry.shared.mayCommit(token) else {
                    return try await fallbackSummaries(
                        counts, sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration
                    )
                }
                let activeGeneration = try ChannelFetch.activeGeneration(
                    sourceID: sourceID, kind: kind, in: modelContext
                )
                guard activeGeneration == scannedGeneration else {
                    return try await fallbackSummaries(
                        counts, sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration
                    )
                }
                // **Ein Zug (B-908 F1a):** Löschen der alten und Einfügen der neuen Zeilen werden
                // vorgemerkt und mit EINEM `save()` sichtbar — ein zweiter Kontext sieht nie
                // „keine Gruppenzeilen". Dieselbe korrigierte Zusammenfassung geht zurück.
                let corrected = try replaceGroupRowsPending(
                    sourceID: sourceID, kind: kind, generation: scannedGeneration, counts: counts
                )
                do {
                    try failBeforeGroupSaveForTest?()
                    try modelContext.saveUnlessResetting()
                } catch {
                    // Ab der Vormerkung räumt jeder Fehlerpfad auf (B-908 A3).
                    modelContext.rollback()
                    throw error
                }
                return corrected
            }
        }
    }

    /// Ergebnis der Ausweichpfade (Import dazwischen, Marker gewechselt): Stehen im Store bereits
    /// Zeilen, sind sie die Wahrheit. Sonst bleiben die gerechneten Zahlen als flüchtiges Ergebnis —
    /// **mit** dem Erkennungs-Urteil der Altzeilen (B-908 A2), damit auch dieser Rückgabewert
    /// dieselbe Zusammenfassung trägt wie der geschriebene Zeilensatz.
    private func fallbackSummaries(
        _ counts: [String?: Int], sourceID: UUID, kind: ChannelKind, scannedGeneration: UUID?
    ) async throws -> [ChannelGroupSummary] {
        let persisted = try await persistedGroupSummaries(sourceID: sourceID, kind: kind)
        if !persisted.isEmpty { return persisted }
        return try correctedGroupSummaries(
            sourceID: sourceID, kind: kind, generation: scannedGeneration, counts: counts
        )
    }

    /// Die aktuell **sichtbaren** Gruppenzeilen einer (Quelle, kind)-Kombination — die kleine
    /// Verzeichnis-Tabelle, kein Kanal-Scan.
    ///
    /// **Diese Funktion nimmt bewusst KEINE Generation entgegen**.
    /// Sie beantwortet den Jetzt-Zustand, nicht den Stand von vor dem Scan — und weil sie
    /// ausschließlich dann gerufen wird, wenn ein Import dazwischenkam, ist die Scan-Generation
    /// hier die eine, die sicher nicht mehr gilt. Den Marker durchzureichen wäre nicht nur falsch,
    /// sondern lüde zur Verwechslung ein; deshalb steht er gar nicht erst in der Signatur.
    ///
    /// **`readConsistently` und nicht bloß ein frisches Lesen:** Marker und Zeilen bleiben zwei
    /// Abfragen, und dieser Zweig läuft neben einem aktiven Import — ohne Nachprüfung filterte er
    /// womöglich auf eine Generation, die zwischen beiden Abfragen geräumt wurde.
    ///
    /// **Woran die Korrektheit hängt:** Steht der Import zwischen Marker-Commit und dem Räumen der
    /// alten Generation, liefert die Lesung bereits die neue — und deren Zeilen sind persistiert,
    /// **weil** die Phasenordnung Inhalt vor Marker und Marker vor Räumen schreibt. Wer diese
    /// Reihenfolge je umstellt, bricht diesen Zweig mit (dieselbe Abhängigkeit wie
    /// `ChannelFetch.readConsistently`, dort ausführlich).
    private func persistedGroupSummaries(
        sourceID: UUID, kind: ChannelKind
    ) async throws -> [ChannelGroupSummary] {
        try ChannelFetch.readConsistently(
            sourceID: sourceID, kind: kind, in: modelContext
        ) { activeGeneration in
            try modelContext.fetch(ChannelGroupFetch.ofSource(
                sourceID: sourceID, kind: kind, generation: activeGeneration
            )).map {
                ChannelGroupSummary(
                    sourceID: sourceID, groupTitle: $0.groupTitle, channelCount: $0.channelCount,
                    adultChannelCount: $0.adultChannelCount
                )
            }
        }
    }

    /// Test-Seam für den Überlappungsfall (B-609): sammelt und schreibt getrennt, sodass
    /// der Test dazwischen per `begin`/`end` einen kompletten Import simulieren kann — ohne
    /// Timing und ohne Haltepunkt im Produktivpfad.
    func healInTwoStepsForTest(
        sourceID: UUID, kind: ChannelKind, betweenScanAndCommit: () -> Void
    ) async throws -> [ChannelGroupSummary] {
        let token = ImportActivityRegistry.shared.beginScan(sourceID: sourceID)
        let scannedGeneration = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: kind, in: modelContext
        )
        guard let counts = try collectGroupCounts(
            sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration
        ) else { return [] }
        betweenScanAndCommit()
        return try await commitGroupCounts(
            counts, sourceID: sourceID, kind: kind, scannedGeneration: scannedGeneration, token: token
        )
    }

    /// Test-Seam (intern, keine öffentliche API-Oberfläche, Muster `FavoriteRepository
    /// .insertForTest`): erzwingt einen Heilungs-Lauf UNABHÄNGIG vom „bereits versorgt"-
    /// Kurzschluss in `groups(sourceIDs:kind:)` — zwei sequenzielle Aufrufe über zwei
    /// unabhängige `ChannelCacheRepository`-Instanzen simulieren so deterministisch das
    /// WORST-CASE-Ergebnis eines echten Actor-Wettrennens (beide Läufe kommen tatsächlich bis
    /// zum Insert+Save), ohne auf eine reale Thread-Verzahnung angewiesen zu sein — siehe Doku
    /// am zugehörigen Test in `ChannelGroupMaintenanceTests.swift`.
    func healForTest(sourceID: UUID, kind: ChannelKind) async throws -> [ChannelGroupSummary] {
        try await heal(sourceID: sourceID, kind: kind)
    }
}
