import Foundation
import SwiftData
import IPTVModels

/// Geräte-lokale Zeitstempel-Pflege (B-409) — siehe `CachedSourceMeta`-Doc für die Begründung,
/// warum dieser Wert NICHT über `Source.lastRefreshedAt` (CloudKit-synced) läuft. Eigene
/// Extension-Datei statt Erweiterung von `ChannelCacheRepository.swift` selbst (Muster
/// `ChannelGroupDirectory.swift`): thematisch getrennter Lese-/Schreibpfad auf einem eigenen
/// lokalen Modell, keine Kanal-/EPG-Logik.
extension ChannelCacheRepository {
    /// Räumt lokale Katalogdaten auf, deren synchronisierte Quelle auf diesem Gerät nicht mehr
    /// existiert. Das ist der CloudKit-Gegenpol zu `SourceDeletionAction`: Löscht ein anderes
    /// Gerät eine `Source`, entfernt SwiftData lokal nur deren synchronisierte Zeile; alle
    /// Cache-Tabellen bleiben dagegen rein lokal und hätten sonst keinen späteren Besitzer mehr.
    ///
    /// Die Meta-Tabelle ist der kleine, autoritative Quellen-Index neuer Katalogdaten: Jeder
    /// produktive Katalog- oder EPG-Schreibweg legt sie VOR dem ersten Staging-Schreiben an.
    /// Für Bestands-Caches vor B-409 ohne Meta-Zeile werden die quellgebundenen Tabellen einmalig
    /// paginiert unter einer kurzen, exklusiven Tabellen-Sperre gescannt; dabei bleibt nur die
    /// kleine Menge der Quellenkennungen im Speicher.
    /// Für jede verwaiste Kennung nutzt die Bereinigung den bestehenden, getorten `removeAll`-
    /// Pfad; dessen Store-Level-Deletes erfassen Kanal-, Programm-, Gruppen-, Serien-,
    /// Ableitungs- und Meta-Zeilen ohne sie zu materialisieren.
    ///
    /// Vor dem Löschen wird die Quelle innerhalb des Repository-Kontexts erneut geprüft. So ist
    /// der Aufrufer nur der Auslöser nach einer `@Query`-Änderung, nie die Autorität darüber,
    /// welche Daten noch gültig sind.
    public func removeCachesForDeletedSources() async throws {
        // Still: der Reset bulk-löscht dieselben Tabellen.
        guard ActivityQuiesce.current.mayStart() else { return }
        let discovery = try await CacheTableMutationGate.withExclusiveAccess {
            try allCachedSourceIDs()
        }

        // Der einmalige Altbestand-Scan muss für JEDE gefundene Kennung einen Besitzer nachtragen
        // — auch für eine gerade verwaiste. Sonst könnte eine Quelle zwischen dieser Prüfung und
        // dem Abschlussmarker wieder sichtbar werden und bei ihrer nächsten Löschung erneut ohne
        // Meta-Zeile bleiben. Die anschließende normale Bereinigung entfernt den Platzhalter bei
        // einer tatsächlich fehlenden Quelle wieder im selben Lauf.
        for sourceID in discovery.legacySourceIDs {
            try await CacheTableMutationGate.withSharedAccess {
                try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                    try backfillLegacySourceMetadata(sourceID: sourceID)
                }
            }
        }

        for sourceID in discovery.sourceIDs {
            // B-905 (C22): Besitzer ist eine `Source` ODER eine lebende externe EPG-Quelle — deren
            // Bestand überlebt den Aufräumlauf, der einer gelöschten Quelle nicht.
            let sourceStillExists = try epgStoreOwnerExists(sourceID, in: modelContext)
            guard !sourceStillExists else { continue }

            try await CacheTableMutationGate.withSharedAccess {
                try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                    // Die Prüfung gehört unter das Tor: Zwischen dem ersten Scan und der Mutation
                    // darf keine inzwischen wieder sichtbare Quelle aus einem anderen Kontext als
                    // verwaist behandelt werden.
                    let sourceStillExists = try epgStoreOwnerExists(sourceID, in: modelContext)
                    guard !sourceStillExists else { return }
                    try removeAllLocked(sourceID: sourceID)
                }
            }
        }

        // Erst nachdem jeder Altbestand eine Meta-Zeile erhalten hat, darf der Marker dauerhaft
        // werden. Ein Fehler oder Abbruch davor wiederholt beim nächsten Start nur den sicheren
        // Scan; ein fertiger Marker kann keinen Cache ohne Eigentümer hinterlassen.
        if discovery.needsLegacyOwnershipBackfill {
            try await CacheTableMutationGate.withSharedAccess {
                try markLegacyOwnershipBackfillCompleted()
            }
        }
    }

    /// Ermittelt die Quell-IDs aller löschbaren lokalen Katalogtabellen. Die Meta-Zeilen decken
    /// jeden heutigen Schreibpfad ab; die fünf weiteren Tabellen fangen Bestandsdaten ab, die vor
    /// dem Meta-Modell angelegt wurden. Die aufrufende exklusive Tabellen-Sperre hält Inserts und
    /// Deletes bis zum Scan-Ende an, damit der Offset keine verschobenen Zeilen überspringen kann.
    private func allCachedSourceIDs() throws -> CacheSourceDiscovery {
        var sourceIDs = Set(
            try modelContext.fetch(FetchDescriptor<CachedSourceMeta>()).map(\.sourceID)
        )
        guard !(try legacyOwnershipBackfillIsCompleted()) else {
            return CacheSourceDiscovery(
                sourceIDs: sourceIDs, legacySourceIDs: [], needsLegacyOwnershipBackfill: false
            )
        }
        let sourceIDsWithMetadata = sourceIDs
        try collectSourceIDs(into: &sourceIDs) { limit, offset in
            var descriptor = FetchDescriptor<CachedChannel>(sortBy: [SortDescriptor(\.sourceID)])
            descriptor.fetchLimit = limit
            descriptor.fetchOffset = offset
            return try modelContext.fetch(descriptor)
        } sourceID: { (row: CachedChannel) in row.sourceID }
        try collectSourceIDs(into: &sourceIDs) { limit, offset in
            var descriptor = FetchDescriptor<CachedProgramme>(sortBy: [SortDescriptor(\.sourceID)])
            descriptor.fetchLimit = limit
            descriptor.fetchOffset = offset
            return try modelContext.fetch(descriptor)
        } sourceID: { (row: CachedProgramme) in row.sourceID }
        try collectSourceIDs(into: &sourceIDs) { limit, offset in
            var descriptor = FetchDescriptor<CachedChannelGroup>(sortBy: [SortDescriptor(\.sourceID)])
            descriptor.fetchLimit = limit
            descriptor.fetchOffset = offset
            return try modelContext.fetch(descriptor)
        } sourceID: { (row: CachedChannelGroup) in row.sourceID }
        try collectSourceIDs(into: &sourceIDs) { limit, offset in
            var descriptor = FetchDescriptor<CachedSeries>(sortBy: [SortDescriptor(\.sourceID)])
            descriptor.fetchLimit = limit
            descriptor.fetchOffset = offset
            return try modelContext.fetch(descriptor)
        } sourceID: { (row: CachedSeries) in row.sourceID }
        try collectSourceIDs(into: &sourceIDs) { limit, offset in
            var descriptor = FetchDescriptor<CachedSeriesDerivation>(sortBy: [SortDescriptor(\.sourceID)])
            descriptor.fetchLimit = limit
            descriptor.fetchOffset = offset
            return try modelContext.fetch(descriptor)
        } sourceID: { (row: CachedSeriesDerivation) in row.sourceID }
        return CacheSourceDiscovery(
            sourceIDs: sourceIDs,
            legacySourceIDs: sourceIDs.subtracting(sourceIDsWithMetadata),
            needsLegacyOwnershipBackfill: true
        )
    }

    private func legacyOwnershipBackfillIsCompleted() throws -> Bool {
        let descriptor = FetchDescriptor<CacheOwnershipMigrationState>()
        return try modelContext.fetch(descriptor).contains {
            $0.legacyOwnershipBackfillCompletedAt != nil
        }
    }

    private func markLegacyOwnershipBackfillCompleted() throws {
        let descriptor = FetchDescriptor<CacheOwnershipMigrationState>()
        if let state = try modelContext.fetch(descriptor).first {
            state.legacyOwnershipBackfillCompletedAt = .now
        } else {
            modelContext.insert(CacheOwnershipMigrationState(legacyOwnershipBackfillCompletedAt: .now))
        }
        try modelContext.saveUnlessResetting()
    }

    /// Gibt es mindestens eine Meta-Zeile? **Ohne Zusammenführen** (B-938): Eine reine Existenzprüfung
    /// darf keine Marker zwischen Zeilen verschieben — die Änderung bliebe ungespeichert im Kontext
    /// liegen, bis irgendein späterer `save()` sie festschriebe, und der Katalog-Vorlauf zählte die
    /// Marker dann schon verschoben.
    func hasSourceMeta(sourceID: UUID) throws -> Bool {
        try modelContext.fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ) > 0
    }

    private func backfillLegacySourceMetadata(sourceID: UUID) throws {
        guard try !hasSourceMeta(sourceID: sourceID) else { return }
        modelContext.insert(
            CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        )
        try modelContext.saveUnlessResetting()
    }

    private func collectSourceIDs<Model: PersistentModel>(
        into sourceIDs: inout Set<UUID>,
        fetchPage: (Int, Int) throws -> [Model],
        sourceID: (Model) -> UUID?
    ) throws {
        let pageSize = 2_000
        var offset = 0
        while true {
            let page = try fetchPage(pageSize, offset)
            guard !page.isEmpty else { return }
            sourceIDs.formUnion(page.compactMap(sourceID))
            offset += page.count
        }
    }

    private struct CacheSourceDiscovery {
        let sourceIDs: Set<UUID>
        let legacySourceIDs: Set<UUID>
        let needsLegacyOwnershipBackfill: Bool
    }

    /// Registriert eine Quelle vor dem ersten Staging-Schreiben als Besitzerin lokaler
    /// Katalogdaten. Der gespeicherte Platzhalter ist für die Oberfläche weiterhin „noch nie
    /// aktualisiert", macht eine zeitgleiche CloudKit-Löschung aber sofort für den App-weiten
    /// Aufräumlauf sichtbar (B-634).
    ///
    /// Der Aufrufer hält bereits das Quellentor. Nach dem Speichern muss er die Quelle erneut
    /// prüfen: Eine Löschung im schmalen Fenster zwischen der ersten Lebensdauer-Prüfung und
    /// dieser Registrierung darf weder Cache-Zeilen noch den Platzhalter zurücklassen.
    func registerSourceForCacheCleanup(sourceID: UUID) throws {
        guard try !hasSourceMeta(sourceID: sourceID) else { return }
        modelContext.insert(
            CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        )
        try modelContext.saveUnlessResetting()
    }

    /// Setzt den lokalen „zuletzt aktualisiert"-Zeitstempel dieser Quelle auf `date` — legt beim
    /// ersten Aufruf eine neue `CachedSourceMeta`-Zeile an und aktualisiert sie bei jedem weiteren.
    ///
    /// **Unter der Quellen-Sperre.** Dieses „Holen, dann Anlegen" war der
    /// **einzige ungetorte** Schreiber auf der Meta-Zeile — und damit brach die Zusage des Modells,
    /// die Eindeutigkeit ohne `@Attribute(.unique)` selbst zu halten: Zwei Fenster mit eigenen
    /// Kontexten konnten beide „keine Zeile da" sehen und beide eine anlegen. **Seit dieser PR den
    /// Marker sichtbarkeits-autoritativ macht, ist das nicht mehr harmlos:** Der Umschwenk pflegt
    /// eine Zeile, die Lesung nimmt die andere — und die zeigt `nil`, filtert also auf
    /// generationslose Altzeilen und macht den **gesamten** frisch importierten Programmführer
    /// unsichtbar. Nicht kurz, sondern bis irgendein späterer Import zufällig dieselbe Zeile trifft.
    public func markRefreshed(sourceID: UUID, at date: Date = .now) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                // B-616: Kein „zuletzt aktualisiert" für eine Quelle, die es nicht mehr gibt — das
                // legte die Meta-Zeile sonst neu an, und niemand räumt sie je wieder weg.
                try requireSourceRow(sourceID)
                try markRefreshedLocked(sourceID: sourceID, at: date)
            }
        }
    }

    private func markRefreshedLocked(sourceID: UUID, at date: Date) throws {
        if let row = try consolidatedSourceMeta(sourceID: sourceID) {
            row.lastRefreshedAt = date
        } else {
            modelContext.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: date))
        }
        try modelContext.saveUnlessResetting()
    }

    /// Schreibt die nicht-sensible Herkunftsstufe der Programmdaten (`custom`/`header`/`derived`
    /// oder `nil` beim Räumen). Unter derselben Quellen-Sperre wie die übrigen Meta-Schreiber.
    ///
    /// Eigenständiger Aufrufer für einen Herkunfts-Schreibvorgang OHNE begleitenden Programm-
    /// Umschwenk (z.B. ein künftiger UI-Weg, der nur die eigene Adresse räumt). Der Erfolgs-/
    /// Skip-Pfad des M3U-Imports selbst nutzt seit B-733 PR 3 (Punkt 3) NICHT mehr diese Funktion,
    /// sondern reicht die Herkunft direkt in `withProgrammeGenerationSwap` — dort teilt sie sich
    /// das `save()` mit dem Generations-Marker, statt in einem zweiten, nachgelagerten
    /// Sperrfenster zu landen.
    func setEPGOrigin(_ origin: String?, sourceID: UUID) async throws {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireEPGOwnerRow(sourceID)
                try setEPGOriginLocked(origin, sourceID: sourceID)
                try modelContext.saveUnlessResetting()
            }
        }
    }

    /// Reine Feldsetzung ohne eigene Sperre und ohne eigenes `save()` — der Aufrufer (`setEPGOrigin`
    /// oder der Umschwenk-Schreibvorgang) hält die Quellen-Sperre bereits und bündelt das Speichern
    /// selbst. **EIN Anlegepfad statt eines zweiten Inserts** (B-733 PR 3, Punkt 4 — vorher legte
    /// diese Funktion bei fehlender Zeile eine eigene, unabhängige `CachedSourceMeta` an; das war
    /// ein zweiter Insert-Pfad neben `registerSourceForCacheCleanup`/`markRefreshedLocked`, obwohl
    /// die Konsolidierungslogik in dieser Datei genau für den Fall existiert, dass mehrere solcher
    /// Pfade auseinanderlaufen). `ensureSourceMeta` ist jetzt der einzige Anlegepfad, den diese
    /// Funktion benutzt.
    func setEPGOriginLocked(_ origin: String?, sourceID: UUID) throws {
        // Kein `origin` und keine vorhandene Zeile: nichts zu räumen — keine Platzhalter-Zeile nur
        // dafür anlegen.
        guard try origin != nil || consolidatedSourceMeta(sourceID: sourceID) != nil else { return }
        let meta = try ensureSourceMeta(sourceID: sourceID)
        meta.epgOriginRaw = origin
    }

    /// Liefert die (konsolidierte) Meta-Zeile dieser Quelle — legt bei Bedarf eine neue mit dem
    /// „noch nie aktualisiert"-Platzhalter an. Ohne eigenes `save()`; der Aufrufer bündelt es mit
    /// seinem eigenen Schreibvorgang (Muster wie `setActiveProgrammeGeneration`).
    func ensureSourceMeta(sourceID: UUID) throws -> CachedSourceMeta {
        if let existing = try consolidatedSourceMeta(sourceID: sourceID) {
            return existing
        }
        let meta = CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        modelContext.insert(meta)
        return meta
    }

    /// `nil` = auf DIESEM Gerät noch nie erfolgreich aktualisiert (ehrliche Anzeige, siehe
    /// `SourceManagementSection`) — unabhängig davon, ob ein ANDERES Gerät die Quelle bereits
    /// aktualisiert hat.
    ///
    /// **Der Platzhalter zählt als „noch nie"**: Seit der EPG-Umschwenk
    /// die Meta-Zeile selbst anlegen kann, existiert sie unter Umständen, bevor je ein Import
    /// vollständig durchlief — mit `CachedSourceMeta.neverRefreshed` als Zeitstempel. Ungefiltert
    /// zeigte die Oberfläche dafür „vor 2.025 Jahren". Ein reines Anzeige-Problem, aber eines, das
    /// die oben dokumentierte Zusage dieser Funktion gebrochen hat.
    /// Was die stille Programm-Erneuerung für ihre Entscheidung braucht (B-858).
    public func programmeRefreshState(sourceID: UUID) throws -> ProgrammeRefreshState {
        let meta = try existingProgrammeMetaRow(sourceID: sourceID)
        return ProgrammeRefreshState(lastRefreshAt: meta?.lastProgrammeRefreshAt, originRaw: meta?.epgOriginRaw)
    }

    /// Setzt den Zeitstempel des sichtbaren Programmstands, ohne selbst zu speichern: Er gehört in
    /// das `save()` des Umschwenks (B-858).
    func markProgrammesRefreshedLocked(sourceID: UUID, at date: Date = Date()) throws {
        try consolidatedSourceMeta(sourceID: sourceID)?.lastProgrammeRefreshAt = date
    }

    public func lastRefreshed(sourceID: UUID) throws -> Date? {
        guard let stamp = try existingSourceMeta(sourceID: sourceID)?.lastRefreshedAt,
              stamp != CachedSourceMeta.neverRefreshed else { return nil }
        return stamp
    }

    /// Räumt den Meta-Eintrag dieser Quelle — aufgerufen aus `removeAll(sourceID:)`, damit eine
    /// später wiederverwendete UUID (theoretisch, `UUID()` ist praktisch kollisionsfrei — Fix
    /// hier ist v.a. Konsistenz: KEIN Cache-Rest überlebt eine Quellen-Löschung) keinen alten
    /// Zeitstempel erbt.
    func removeSourceMeta(sourceID: UUID) throws {
        try modelContext.delete(model: CachedSourceMeta.self, where: #Predicate { $0.sourceID == sourceID })
    }

    /// Die Meta-Zeile dieser Quelle — und **räumt Duplikate weg, falls es welche gibt**.
    ///
    /// **Warum Heilen und nicht nur Verhindern:** Die Sperre auf allen Schreibern
    /// verhindert NEUE Duplikate. Bereits im Feld liegende heilen davon nicht, und genau die
    /// erzeugen den schweren Fall — Marker in Zeile A gepflegt, Lesung nimmt Zeile B. Deshalb
    /// konsolidiert **jeder getorte Schreibvorgang** den Bestand auf eine Zeile.
    ///
    /// **Die Zusammenführung ändert nie, was der Leser sieht (B-939).** Leser und Zusammenführung
    /// folgen derselben Regel `SourceMetaSelection`: je Art die jüngste Zeile mit Marker, sonst die
    /// jüngste Zeile; bei Gleichstand die kleinste Marker-UUID. Der Überlebende ist die jüngste Zeile
    /// (gleiche Gleichstandsregel) und übernimmt für **jede** Art, deren gewählte Zeile eine andere
    /// ist, die Art-Aussage der gewählten Zeile **als Einheit** (`adopt`): Katalog — Marker samt
    /// Sortier-, Kennungs-, Nummern- und Verzeichnisstempel; Programmführer — Marker samt Herkunft,
    /// Programm-Zeitstempel und Abrufstatus. Danach liefert die Lesung dasselbe wie vorher, und auch
    /// ein Gleichstand braucht keine behaltenen Partnerzeilen: Die Wahl hing nie an der Reihenfolge.
    /// Dasselbe gilt damit für jeden Schreiber (Anmeldung, Registrierung, `markRefreshed`, Herkunft):
    /// Keiner schwenkt den sichtbaren Bestand um; das tut nur ein gelungener Umschwenk.
    ///
    /// Der Marker einer verworfenen Zeile verwaist seine Zeilen; sie sind unsichtbar und gehen mit
    /// dem nächsten Import weg (Vorlauf / Nachlauf der Umschwenks).
    ///
    /// **Kein `@Attribute(.unique)` als Alternative:** Es nachzurüsten wäre keine leichte Migration
    /// mehr, sobald der Bestand es verletzt — das Öffnen des Stores würde scheitern. Genau dieser
    /// Bestand ist hier aber der Anlass.
    func consolidatedSourceMeta(sourceID: UUID) throws -> CachedSourceMeta? {
        let rows = try modelContext.fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        guard let survivor = SourceMetaSelection.youngest(among: rows) else { return nil }
        guard rows.count > 1 else { return survivor }

        // Die gewählten Zeilen VOR jeder Änderung bestimmen: `adopt` verändert den Überlebenden.
        let chosen = MetaMarkerArt.all.compactMap { art in
            SourceMetaSelection.selectMetaRow(for: art, among: rows).map { (art, $0) }
        }
        // **Die Katalog-Marker müssen mitwandern, jeder einzeln** (B-612):
        // Läge einer auf einer gleich gelöschten Zeile, sähe die nächste Lesung `nil` — „leerer
        // Katalog". Über `MetaMarkerArt.all`, damit ein vierter Marker nicht vergessen werden kann.
        for (art, row) in chosen where row !== survivor && row.marker(for: art) != nil {
            survivor.adopt(art, from: row)
        }
        adoptPlaylistIdentity(into: survivor, chosen: chosen)
        // B-905: Der Abrufstatus der gewählten Zeile ist oben mitgewandert; trägt der Überlebende
        // danach keinen, bleibt der jüngste Status einer gelöschten Zeile erhalten.
        carryProgrammeAttemptStatus(into: survivor, from: rows)
        let removable = rows.filter { $0 !== survivor }
        for duplicate in removable { modelContext.delete(duplicate) }
        epgDiagnosticsLogger.error(
            """
            epg-meta-duplicates sourceID=\(sourceID, privacy: .public) \
            rows=\(rows.count, privacy: .public) behalten=1 \
            gelöscht=\(removable.count, privacy: .public) — Duplikate zusammengeführt
            """
        )
        return survivor
    }

    /// **Fingerabdruck und Anlaufzeit: EINE gemeinsame Entscheidung aus den beiden gewählten Zeilen**
    /// (B-939): Film-Abzeichen (`.vod`) und Serien-Vergleiche (`.series`) lesen den
    /// Fingerabdruck aus der Zeile ihrer Generation — auch aus der Rückfallzeile ohne Marker. Tragen
    /// beide gewählten Zeilen denselben Fingerabdruck (auch „keinen"), gilt er, und die Anlaufzeit
    /// kommt ausschließlich aus der Serien-Zeile, einschließlich `nil`. Widersprechen sie sich, ist die
    /// Zuordnung nicht belegt: beides wird `nil`, jeder Vergleich setzt aus, und der erste Import danach
    /// setzt die Anlaufzeit neu (`applyCatalogSwapMetaUpdate`). Es gibt keinen Rückfall über alle
    /// Duplikate: Eine fremde Anlaufzeit darf nicht neben einem anderen Fingerabdruck stehen bleiben.
    private func adoptPlaylistIdentity(
        into survivor: CachedSourceMeta, chosen: [(MetaMarkerArt, CachedSourceMeta)]
    ) {
        guard let vodRow = chosen.first(where: { $0.0 == .catalog(.vod) })?.1,
              let seriesRow = chosen.first(where: { $0.0 == .catalog(.series) })?.1 else { return }
        if vodRow.playlistIdentityDigest == seriesRow.playlistIdentityDigest {
            survivor.playlistIdentityDigest = seriesRow.playlistIdentityDigest
            survivor.episodeMemoryTrackedSinceDate = seriesRow.episodeMemoryTrackedSinceDate
        } else {
            survivor.playlistIdentityDigest = nil
            survivor.episodeMemoryTrackedSinceDate = nil
        }
    }

    /// B-905: Der Status des letzten Abrufs wandert auf die Überlebende, soweit sie ihn nicht selbst
    /// trägt — **als Einheit** (B-938): Versuchszeit, Auftragskennung und Fehlerwort einer einzigen
    /// Zeile, der mit dem jüngsten Versuch. Je Feld einzeln gemischt, stünde ein altes Fehlerwort
    /// neben der Zeit eines neueren, gelungenen Versuchs.
    private func carryProgrammeAttemptStatus(into survivor: CachedSourceMeta, from rows: [CachedSourceMeta]) {
        func hasStatus(_ row: CachedSourceMeta) -> Bool {
            row.lastProgrammeAttemptAt != nil || row.lastProgrammeAttemptID != nil
                || row.lastProgrammeFailureRaw != nil
        }
        guard !hasStatus(survivor),
              let source = rows.filter(hasStatus)
                  .max(by: { ($0.lastProgrammeAttemptAt ?? .distantPast) < ($1.lastProgrammeAttemptAt ?? .distantPast) })
        else { return }
        survivor.lastProgrammeAttemptAt = source.lastProgrammeAttemptAt
        survivor.lastProgrammeAttemptID = source.lastProgrammeAttemptID
        survivor.lastProgrammeFailureRaw = source.lastProgrammeFailureRaw
    }

    /// Test-Seam (B-938): Hat der Kontext ungespeicherte Änderungen? Beweist, dass ein Leser nichts
    /// angefasst hat, was ein fremder Speichervorgang später festschriebe. Produktiv ungenutzt.
    func hasUnsavedChangesForTest() -> Bool { modelContext.hasChanges }

    /// Reine Lesung ohne Konsolidieren — für Anzeigezwecke. Nimmt dieselbe Zeile, die ein Schreiber
    /// als Überlebende wählen würde (jüngster Zeitstempel), damit Anzeige und Schreibpfad bei
    /// vorhandenen Duplikaten nicht auseinanderlaufen.
    func existingSourceMeta(sourceID: UUID) throws -> CachedSourceMeta? {
        let descriptor = FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID },
            sortBy: [SortDescriptor(\.lastRefreshedAt, order: .reverse)]
        )
        return try modelContext.fetch(descriptor).first
    }

    /// Die Zeile, die der Programm-Leser wählt (`SourceMetaSelection`, B-939) — Herkunft,
    /// Programm-Zeitstempel und Abrufstatus gehören zu ihr. Reine Lesung ohne Konsolidieren.
    func existingProgrammeMetaRow(sourceID: UUID) throws -> CachedSourceMeta? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: sourceID, in: modelContext)
    }
}
