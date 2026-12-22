import Foundation
import SwiftData
import IPTVModels

/// **Der Generations-Lebenszyklus des EPG-Caches (B-600)** — ausgelagert aus
/// `ChannelCacheRepository+Programmes.swift`, weil die dortige Datei mit dem gemeinsamen
/// Umschwenk-Ablauf die `file_length`-Schwelle überschritten hat (T-007-Muster, wie schon beim
/// Herauslösen des EPG-Schreibpfads selbst). Reine Struktur-Aufteilung, keine Verhaltensänderung.
///
/// Hier liegt alles, was die **Sichtbarkeit** von Sendungszeilen steuert: der gemeinsame
/// Umschwenk-Ablauf beider Schreibwege, der Aktiv-Marker und die drei Löschwege. Die Schreibwege
/// selbst (Array und Streaming) stehen weiterhin nebenan.
///
/// Die zugehörige **Lese**-Seite ist `ProgrammeFetch` — dort steht die Sichtbarkeitsregel und der
/// Beweis, warum die Reihenfolge „Marker zuerst, Räumen danach" sie trägt.
/// Ob ein Umschwenk (`withProgrammeGenerationSwap`) die EPG-Herkunft mitschreibt (B-733 PR 3,
/// Punkt 3). `.unchanged` ist der Normalfall — der Kanal-Umschwenk, der Xtream-EPG-Pfad und jeder
/// Test lassen `epgOriginRaw` unangetastet, exakt das Verhalten vor dieser PR. `.set` bindet die
/// Herkunft an GENAU den Marker-Schreibvorgang, der sie gültig macht: kein zweites, nachgelagertes
/// Sperrfenster, in dem ein überlappender Import dazwischenfunken und eine inzwischen überholte
/// Herkunft festschreiben könnte.
public enum EPGOriginUpdate: Sendable, Equatable {
    case unchanged
    case set(String?)
}

/// Ob Phase ③ eines Umschwenks die Kennungsliste freigeben darf (B-905 Stufe 2).
///
/// **Ohne Standardwert:** Jeder Aufrufer von `withProgrammeGenerationSwap` nennt die Freigabe
/// ausdrücklich — die Produktionswege `.whenStoredForStaging`, jede Testnaht mit freiem Schreibblock
/// `.never`. Eine neue Naht kann die Freigabe so nicht stillschweigend erben.
enum ChannelListRelease: Sendable, Equatable {
    /// Der Normalfall aller Produktionswege: Marke = Staging-Generation genau dann, wenn genau eine
    /// Listenzeile dafür im Store steht (W3).
    case whenStoredForStaging
    /// Freier Schreibblock (Testnaht): Die Marke wird immer geleert, nie gesetzt.
    case never
}

/// Was der Nachlauf eines Umschwenks mit dem **Altpool** macht — den Sendungszeilen ohne Quelle
/// (`sourceID == nil`, Bestand von vor Einführung des Felds) (B-905, Plan §3.4, C13/C14, R3-5).
enum LegacyPoolPolicy: Sendable, Equatable {
    /// Der gewöhnliche Import und das Überspringen einer Playlist: Der Altpool wird nur geräumt,
    /// wenn **keine** Playlist ihn mehr braucht (`legacyPoolIsNeeded`). Im Zweifel bleibt er.
    case reclaimIfUnneeded
    /// „Altpool behalten": externe Umschwenks und die Räumwege fassen ihn nie an.
    case keep
}

/// Haken eines Umschwenks, der zu einem **Auftrag** gehört (B-905, Plan §7.2) — externer Abruf,
/// Vollimport, stille Erneuerung und Leerpfad. Gibt es sie nicht, verhält sich der Umschwenk wie
/// bisher (nur noch Test-Bestände und die Grundformen ohne Auftrag).
struct SwapOrderHooks {
    /// Läuft unmittelbar **vor dem Marker**, innerhalb des Umschwenks. Wirft oder liefert `false`
    /// (dann wirft der Umschwenk `EPGOrderSuperseded`): Die Generation wird verworfen.
    let admitMarker: () throws -> Bool
    /// Das Statuswort, das im selben Speichervorgang wie der Marker geschrieben wird: `nil` löscht
    /// ein altes Fehlerwort, `.truncated` merkt die Kürzung. Wird erst am Marker ausgewertet, weil
    /// die Kürzung erst nach dem Schreiben feststeht.
    let wordOnSuccess: () -> EPGProgrammeFailureWord?
    /// Ein Räumauftrag (R1/R2, B-905 PR 4) hat nichts „erneuert": Statt des Zeitstempels „jetzt" wird er
    /// geleert — sonst gälte der leere Bestand als frisch, und die stille Erneuerung ließe nach R1 bis
    /// zu zwölf Stunden verstreichen, bevor sie den Anbieter-Feed wieder lädt. Im selben Speichervorgang
    /// wie der Marker.
    var clearsRefreshStamp = false
}

extension ChannelCacheRepository {
    // MARK: - Der gemeinsame Generations-Lebenszyklus

    /// Führt einen Schreibvorgang unter einer frischen Generation aus und schwenkt am Ende um —
    /// **die einzige Stelle, an der das passiert.**
    ///
    /// **Warum das geteilt sein muss:** Vorher gab es diesen Ablauf
    /// zweimal, einmal je Schreibweg. Beim Angleichen des Array-Wegs habe ich die drei Phasen
    /// gespiegelt, aber **nicht die Fehlerbehandlung** — und genau daraus entstand der schwerste
    /// Fehler dieses PR: Scheitert das Speichern des Markers, bleibt die Feldänderung als
    /// unbestätigte Änderung im Kontext liegen. Der Fehler wird oben als Teilfehler behandelt, und
    /// der **nächste beliebige** Speichervorgang (etwa der Zeitstempel nach dem Import) schreibt den
    /// eigentlich abgelehnten Marker nachträglich doch fest. Der alte Programmführer wäre damit
    /// unsichtbar — genau der Totalverlust, den dieses Verfahren verhindern soll. Zwei gespiegelte
    /// Kopien driften; eine geteilte Wirbelsäule kann es nicht.
    ///
    /// **Bewusst synchron** (`throws`, nicht `async`): So gibt es strukturell keine Unterbrechung
    /// mitten im Umschwenk — das ist eine Eigenschaft des Typs, keine Konvention, an die sich jemand
    /// erinnern muss.
    ///
    /// **Zuschnitt-Regel für die Zukunft:** Die Naht nimmt genau die Staging-Generation entgegen.
    /// Sobald sie einen Parameter braucht, den nur einer der beiden Wege nutzt, ist die Extraktion zu
    /// weit gegangen. Eine gemeinsame Abstraktion mit dem Kanal-Import ist ausdrücklich **nicht**
    /// gemeint — die hat eine völlig andere Lesefläche (B-612).
    ///
    /// Modulintern statt `private` (SE-0169, gleiches Muster wie die übrigen Helfer dieses
    /// Repositories): Swifts `private` ist datei-scoped, und beide Schreibwege liegen nebenan.
    ///
    /// Ablauf: ① Reste abgebrochener Läufe räumen; ② `write` schreibt **neben** dem Bestand, der
    /// bleibt die ganze Zeit sichtbar; ③ Umschwenk — NUR der Marker, mit eigenem `save()`;
    /// ④ Nachlauf außerhalb des Fehlerpfads, reine Platzrückgabe.
    func withProgrammeGenerationSwap<T>(
        sourceID: UUID, channelList: ChannelListRelease, epgOrigin: EPGOriginUpdate = .unchanged,
        legacyPool: LegacyPoolPolicy = .reclaimIfUnneeded, order: SwapOrderHooks? = nil,
        write: (UUID) throws -> T
    ) throws -> T {
        // Siehe die gleichlautende B-634-Begründung am Katalog-Umschwenk: Die Meta-Zeile muss
        // VOR dem ersten Batch dauerhaft existieren, damit eine zeitgleiche CloudKit-Löschung
        // den Aufräumlauf hinter diesem Tor einreihen kann.
        //
        // B-905: **Vor dem Marker ändert der Umschwenk die Markerauswahl
        // nicht.** Bis hierher konsolidierte die Registrierung und ① liegende Duplikat-Zeilen —
        // dabei konnte ein Marker einer älteren Zeile auf die jüngste wandern und gespeichert werden,
        // bevor feststand, ob der Umschwenk gelingt. Scheitert er danach (überholter Auftrag,
        // Formatfehler), läse die Playlist plötzlich eine alte Generation statt ihres bisherigen
        // Bestands. Jetzt: Registrieren nur, wenn es gar keine Meta-Zeile gibt; konsolidiert wird
        // erst in ③, im selben Speichervorgang wie der neue Marker (und im Fehlerfall zurückgerollt).
        try registerSourceForProgrammeCleanup(sourceID: sourceID)
        try requireSwapOwner(sourceID: sourceID)

        // ① — mit dem Marker, den der Leser wählt. Nennen mehrere Zeilen VERSCHIEDENE Marker, entfällt
        // ① (die strengere Variante aus B-938): Der Verlierer-Bestand räumt der Nachlauf nach Erfolg.
        if let activeGeneration = try uniqueProgrammeMarker(sourceID: sourceID) {
            try removeAbandonedProgrammeGenerations(sourceID: sourceID, activeGeneration: activeGeneration)
        }
        let stagingGeneration = UUID()

        let result: T
        do {
            // ②
            result = try write(stagingGeneration)
            // Derselbe Korrektheits-Anker wie beim Katalog-Umschwenk (B-612 PR 3, Begründung
            // ausführlich dort): Ein abgebrochener Lauf wird niemals sichtbar, unabhängig davon,
            // welche Schleife in ② ihre eigene Prüfung vergisst.
            try Task.checkCancellation()
            try modelContext.saveUnlessResetting()

            // ③ — der eigentliche Umschwenk, NUR der Marker mit eigenem `save()`.
            //
            // Bewusst OHNE das Räumen des alten Bestands: Ein `delete(model:where:)` wirkt sofort auf
            // Store-Ebene und ist NICHT Teil der Transaktion — gemessen in
            // `SwiftDataBulkDeleteSemanticsTests`. Beides in einen `save()` zu legen sah atomar aus,
            // war es aber nicht: Hätte dieser `save()` geworfen (Platte voll ist bei der transienten
            // Doppel-Belegung das realistische Szenario), wäre der alte Bestand durch das
            // Store-Level-Delete schon weg und der Fehlerpfad hätte zusätzlich die neuen Zeilen
            // gelöscht — Totalverlust, also genau der Schaden, den dieser Umbau verhindern soll.
            //
            // Eine Feldänderung IST dagegen rollback-bar (ebenfalls gemessen). Der Marker allein ist
            // damit ein echter, unteilbarer Umschalter: Scheitert er, bleibt der alte Bestand
            // vollständig sichtbar; gelingt er, ist der neue Stand sofort und allein sichtbar.
            //
            // **An dieser Reihenfolge hängt außerdem die Korrektheit der Lese-Nachprüfung**
            // (`ProgrammeFetch.readConsistently`): Weil der Marker VOR dem Räumen gespeichert wird,
            // beweist ein unveränderter Marker nach einer Zeilen-Abfrage, dass das Räumen noch nicht
            // gelaufen ist — der gelesene Stand war also vollständig. Wer hier je das Räumen vor den
            // Marker-Commit zieht, bricht diese Nachprüfung unsichtbar mit.
            // B-905, Plan §7.2 Punkt 2: die zweite Prüfung der Auftragsprüfung — innerhalb des
            // Umschwenks, unmittelbar vor dem Marker. Der Wurf läuft in den `catch` unten: Die
            // Staging-Generation wird verworfen, der alte Stand bleibt sichtbar.
            if let order, try !order.admitMarker() { throw EPGOrderSuperseded() }
            try setActiveProgrammeGeneration(stagingGeneration, sourceID: sourceID)
            // B-905 Stufe 2 (W3): die Listenmarke — nach der Auftragsprüfung, im selben Speichervorgang
            // wie der Marker. Scheitert er, rollt `catch` sie mit zurück (B22).
            switch channelList {
            case .whenStoredForStaging: try setProgrammeChannelListMark(stagingGeneration, sourceID: sourceID)
            case .never: try consolidatedSourceMeta(sourceID: sourceID)?.programmeChannelListGeneration = nil
            }
            // B-733 PR 3, Punkt 3: bewusst HIER und nicht in ② (dem `write`-Block). ②s eigenes
            // `save()` oben ist bereits ein Festschreiben auf Store-Ebene (siehe Begründung darüber)
            // — eine Feldänderung, die dort mitliefe, wäre schon persistent, BEVOR feststeht, ob der
            // Umschwenk überhaupt gelingt. Hier dagegen teilt sich die Herkunft das exakt selbe
            // `save()` mit dem Marker: Scheitert dieser Aufruf oder das folgende `save()`, rollt
            // `catch` unten BEIDE Feldänderungen gemeinsam zurück; gelingt er, sind beide gemeinsam
            // sichtbar. Kein separates, nachgelagertes Sperrfenster mehr für die Herkunft.
            if case .set(let origin) = epgOrigin {
                try setEPGOriginLocked(origin, sourceID: sourceID)
            }
            // B-858: Aus demselben Grund im selben `save()`: Der Zeitstempel gilt genau dann, wenn
            // der neue Stand sichtbar ist.
            if order?.clearsRefreshStamp == true {
                try consolidatedSourceMeta(sourceID: sourceID)?.lastProgrammeRefreshAt = nil
            } else {
                try markProgrammesRefreshedLocked(sourceID: sourceID)
            }
            // B-905, Plan §7.2 Punkt 3: Fehlerwort gelöscht (oder `truncated` gemerkt) im selben
            // Speichervorgang wie Marker und Zeitstempel.
            if let order {
                try consolidatedSourceMeta(sourceID: sourceID)?.programmeFailureWord = order.wordOnSuccess()
            }
            try modelContext.saveUnlessResetting()
        } catch {
            // **Der `catch` umfasst bewusst auch das Speichern des Markers**, nicht nur das
            // Schreiben. Unbestätigte Änderungen — sowohl eingefügte Zeilen als auch die
            // Marker-Feldänderung — werden verworfen; sonst schriebe sie irgendein späterer
            // `save()` doch noch fest.
            modelContext.rollback()
            // Bereits zwischengespeicherte Staging-Zeilen wegräumen. Es wird NICHT umgeschwenkt, der
            // bisherige Programmführer bleibt also unangetastet sichtbar. Scheitert selbst das
            // Räumen, bleiben die Zeilen als verwaiste Generation liegen — unsichtbar, und der
            // nächste Import dieser Quelle nimmt sie mit.
            try? deleteProgrammes(sourceID: sourceID, onlyGeneration: stagingGeneration)
            try? modelContext.saveUnlessResetting()
            throw error
        }

        // **Das Signal des Umschwenks** (B-904 Nachtrag A1): genau HIER, an der einen gemeinsamen
        // Schreibstelle, nach dem erfolgreichen Marker-`save()` — nie vorher, nie im Fehlerpfad
        // (der wirft oben). Es macht Abnehmer mit gemerkten Ableitungen (Senderlogos) prompt; ihre
        // Korrektheit hängt nicht daran, denn gelesen wird immer gegen die aktive Generation.
        ProgrammeGenerationEvents.post(sourceID: sourceID)

        // ④ Nachlauf, AUSSERHALB des `catch`. Der Umschwenk ist vollzogen und der neue Stand allein
        // sichtbar; das Räumen des alten Bestands ist reine Platzrückgabe. Ein Fehler hier wird nur
        // protokolliert und darf die jetzt AKTIVE Generation unter keinen Umständen anfassen.
        reclaimSpaceAfterSwap(sourceID: sourceID, activeGeneration: stagingGeneration, legacyPool: legacyPool)
        return result
    }

    /// **Die zweite Besitzprüfung des Umschwenks.** B-905: Besitzer ist eine `Source` oder eine lebende
    /// externe Quelle (Plan §3.4).
    ///
    /// - Bestätigt gelöscht (`ImportError.sourceRemoved`, B-616): der bestehende Eingang der
    ///   Waisenbereinigung räumt, dann wird geworfen.
    /// - **Ein Lesefehler ist keine Löschung** (B-905 PR 4; B-946 für alle
    ///   Umschwenke auch ohne Auftrag): Jeder andere Fehler bricht nur den Umschwenk ab; Sender,
    ///   Gruppen, Serien, Sendungen, Marker und Altpool bleiben unangetastet.
    private func requireSwapOwner(sourceID: UUID) throws {
        do {
            try ownerCheckInSwapForTest?()
            try requireEPGOwnerRow(sourceID)
        } catch ImportError.sourceRemoved {
            try? removeAllLocked(sourceID: sourceID)
            throw ImportError.sourceRemoved
        }
    }

    /// Test-Seam (B-938): der Programm-Umschwenk mit einem `write`, das ein Test scheitern lassen kann.
    ///
    /// **Kennungsliste (B-905 Stufe 2, Plan §21.12):** Der freie Schreibblock dieser
    /// Naht fügt an der Einfügefunktion des Imports vorbei ein; eine Liste, die er selbst anlegt, ist
    /// nicht vom Sammler gedeckt. Die Naht läuft deshalb **strukturell** ohne Listenfreigabe
    /// (`.never`): Phase ③ leert die Marke immer, auch wenn für die Staging-Generation genau eine
    /// Listenzeile im Store steht.
    func withProgrammeSwapForTest(sourceID: UUID, write: (UUID) throws -> Void) throws {
        try withProgrammeGenerationSwap(sourceID: sourceID, channelList: .never, write: write)
    }

    /// PHASE 3 des Umschwenks — reine Platzrückgabe, **niemals** eine Korrektheitsfrage.
    ///
    /// Läuft NACH dem Umschwenk: Der neue Stand ist bereits allein sichtbar. Ein Fehler wird deshalb
    /// nur protokolliert und darf die jetzt aktive Generation unter keinen Umständen anfassen —
    /// genau das war der Totalverlust-Pfad des ersten Entwurfs. Bleiben Reste liegen, sind sie
    /// unsichtbar, und der nächste Import dieser Quelle nimmt sie mit
    /// (`removeAbandonedProgrammeGenerations`).
    ///
    /// Modulintern statt `private`, damit die Tests den Nachlauf (Löschweg 3) unabhängig vom
    /// Vorlauf prüfen können — beide räumen mit demselben Prädikat-Paar, nur der Zeitpunkt
    /// unterscheidet sie.
    ///
    /// **Der Altpool (B-905, R3-5):** Der gewöhnliche Nachlauf räumt ihn nur, wenn keine Playlist ihn
    /// mehr braucht; „Altpool behalten" (`.keep`) fasst ihn nie an. Die Prüfung läuft hier, unter dem
    /// Tor der Quelle; schlägt sie fehl, gilt „behalten".
    func reclaimSpaceAfterSwap(
        sourceID: UUID, activeGeneration: UUID, legacyPool: LegacyPoolPolicy = .reclaimIfUnneeded
    ) {
        do {
            let reclaimsLegacyPool: Bool
            switch legacyPool {
            case .keep: reclaimsLegacyPool = false
            case .reclaimIfUnneeded:
                reclaimsLegacyPool = !((try? legacyPoolIsNeeded(besides: sourceID)) ?? true)
            }
            try deleteProgrammes(
                sourceID: sourceID, exceptGeneration: activeGeneration,
                includingLegacyPool: reclaimsLegacyPool
            )
            try modelContext.saveUnlessResetting()
        } catch {
            epgDiagnosticsLogger.error(
                """
                epg-swap-cleanup fehlgeschlagen sourceID=\(sourceID, privacy: .public) — \
                neuer Programmführer ist aktiv, alter Bestand bleibt als unsichtbarer Rest liegen
                """
            )
        }
    }

    /// Braucht noch eine **andere** Playlist den Altpool? (B-905, R3-5)
    ///
    /// Gebraucht wird er von jeder Playlist ohne eigenen Marker, deren eigener Bestand gelesen wird
    /// (Plan §4.4). Solange es keine Übernahme gibt, heißt das: jede `Source` ohne Marker. Das ist
    /// bewusst die vorsichtige Lesart — eine Playlist, die keinen Programmführer lädt, hält den
    /// Altpool dann am Leben; der Schaden ist ein paar Zeilen Platz, nie ein verlorenes Programm.
    ///
    /// **Dieselbe Markerauswahl wie der Leseweg** (B-939): `ProgrammeFetch
    /// .activeGeneration`, also `SourceMetaSelection` — die jüngste Zeile mit EPG-Marker. Ein Marker
    /// auf einer älteren Duplikatzeile zählt, denn der Leser sieht ihn. Nur eine Playlist, für die
    /// der Leser keinen Marker findet, hält den Altpool am Leben; ein Lesefehler heißt „behalten".
    func legacyPoolIsNeeded(besides excludedID: UUID) throws -> Bool {
        let playlistIDs = try modelContext.fetch(FetchDescriptor<Source>()).map(\.id)
            .filter { $0 != excludedID }
        return try playlistIDs.contains {
            try ProgrammeFetch.activeGeneration(sourceID: $0, in: modelContext) == nil
        }
    }

    // MARK: - Generationen (B-600)

    /// Marker der sichtbaren Generation setzen. Legt die Meta-Zeile bei Bedarf an, damit auch eine
    /// Quelle ohne bisherigen Zeitstempel umschwenken kann. **Ohne** `save()` — der Aufrufer bündelt
    /// ihn mit dem Räumen in eine Transaktion.
    /// Nutzt denselben konsolidierenden Zugriff wie `markRefreshed`: Lägen zwei
    /// Meta-Zeilen für die Quelle vor, pflegte dieser Umschwenk sonst die eine, während die Lesung
    /// die andere nimmt — und der gesamte frisch importierte Programmführer bliebe unsichtbar.
    /// **Nichtoptional, und das ist die Absicherung einer Invariante durch den Compiler**:
    /// Die Korrektheit der Lese-Nachprüfung hängt daran, dass der Marker nach dem
    /// ersten Import **nie wieder leer** wird — sonst könnte ein Wert wiederkehren und ein
    /// Hin-und-Zurück wäre von „unverändert" nicht zu unterscheiden. Solange dieser Parameter ein
    /// Optional war, stand diese Regel nur im Kommentar.
    func setActiveProgrammeGeneration(_ generation: UUID, sourceID: UUID) throws {
        if let existing = try consolidatedSourceMeta(sourceID: sourceID) {
            existing.activeProgrammeGeneration = generation
        } else {
            modelContext.insert(
                CachedSourceMeta(
                    // Kein echter Zeitstempel — der Import ist an dieser Stelle noch nicht durch.
                    // `lastRefreshed` bildet den Platzhalter auf „noch nie" ab (Begründung dort).
                    sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed,
                    activeProgrammeGeneration: generation
                )
            )
        }
    }

    /// **Die Listenmarke in Phase ③** (B-905 Stufe 2, Plan §21.3 W3) — eine **Nachbedingung**, kein
    /// Merker: Die Marke wird die Staging-Generation genau dann, wenn im Store **genau eine**
    /// Listenzeile für (Quelle, Staging-Generation) steht; sonst wird sie geleert. Ob ② eine Liste
    /// geschrieben hat, merkt sich niemand — gefragt wird der Store. Ein Überlauf (W7), ein freier
    /// Schreibblock ohne Sammler oder eine doppelte Zeile hinterlassen damit von selbst `nil`, und die
    /// Naht braucht keinen neuen Parameter.
    ///
    /// Gesetzt wird auf derselben konsolidierten Zeile wie der Marker, **ohne** `save()`: Der Aufrufer
    /// speichert Marker und Marke gemeinsam, nach der Auftragsprüfung (B19). Eine Marke einer früheren
    /// Generation wird dabei immer überschrieben — sie wäre neben dem neuen Marker ohnehin ungültig.
    func setProgrammeChannelListMark(_ generation: UUID, sourceID: UUID) throws {
        let lists = try modelContext.fetch(ProgrammeFetch.channelList(sourceID: sourceID, generation: generation))
        try consolidatedSourceMeta(sourceID: sourceID)?.programmeChannelListGeneration =
            lists.count == 1 ? generation : nil
    }

    /// Der Marker für ① des Umschwenks — **ohne** zu konsolidieren (B-905, B-939). `.some(marker)` ist
    /// der Marker, den der Leser wählt (`SourceMetaSelection`); `nil` heißt: ① entfällt, weil mehrere
    /// Zeilen verschiedene Marker nennen. Bei keiner Zeile gibt es nichts zu räumen außer fremden
    /// Generationen, die der Nachlauf nach Erfolg ohnehin mitnimmt.
    private func uniqueProgrammeMarker(sourceID: UUID) throws -> UUID?? {
        let rows = try modelContext.fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        guard Set(rows.compactMap(\.activeProgrammeGeneration)).count <= 1 else { return nil }
        return .some(SourceMetaSelection.selectMetaRow(for: .programme, among: rows)?.activeProgrammeGeneration)
    }

    /// Wie `registerSourceForCacheCleanup`, aber **ohne** zu konsolidieren: Legt die Meta-Zeile nur an,
    /// wenn es noch keine gibt (B-905). Vorhandene Duplikate bleiben bis ③ unangetastet.
    private func registerSourceForProgrammeCleanup(sourceID: UUID) throws {
        let count = try modelContext.fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        guard count == 0 else { return }
        modelContext.insert(
            CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: CachedSourceMeta.neverRefreshed)
        )
        try modelContext.saveUnlessResetting()
    }

    /// Räumt Reste abgebrochener Läufe dieser Quelle — alles mit einer Generation, die weder die
    /// aktive noch `nil` ist.
    ///
    /// **Zeitpunkt bewusst „zu Beginn des nächsten Imports" und kein Job beim App-Start:** Waisen
    /// sind unsichtbar, auf eine Generation je Quelle begrenzt und heilen beim nächsten Import oder
    /// beim Löschen der Quelle. Den Start dafür zu belasten wäre der schlechtere Tausch. Ein
    /// Store-Level-Bulk-Delete materialisiert nichts, Regel 7 bleibt gewahrt.
    func removeAbandonedProgrammeGenerations(sourceID: UUID, activeGeneration: UUID?) throws {
        guard let activeGeneration else {
            // Kein Marker → die generationslosen Zeilen SIND der sichtbare Bestand. Geräumt wird
            // hier nur, was einer fremden Generation angehört.
            try modelContext.delete(
                model: CachedProgramme.self,
                where: #Predicate { $0.sourceID == sourceID && $0.generation != nil }
            )
            try modelContext.delete(
                model: CachedEPGChannelName.self,
                where: #Predicate { $0.sourceID == sourceID && $0.generation != nil }
            )
            // B-904 Weg 1: Die Senderlogos folgen derselben Regel wie die Namen.
            try modelContext.delete(
                model: CachedEPGChannelIcon.self,
                where: #Predicate { $0.sourceID == sourceID && $0.generation != nil }
            )
            // B-905 Stufe 2: Ohne Marker ist keine Generation sichtbar, also keine Liste gültig —
            // jede Listenzeile der Quelle ist Rest. Kein Altpool-Prädikat: Der Altpool hat nie eine
            // Liste. Das Feld ist nicht optional, die `NULL != 'G'`-Falle entfällt.
            try modelContext.delete(
                model: CachedEPGChannelList.self, where: #Predicate { $0.sourceID == sourceID }
            )
            try modelContext.saveUnlessResetting()
            return
        }
        // Marker gesetzt → sichtbar ist ausschließlich diese Generation. Alles andere ist Abfall:
        // fremde Generationen aus abgebrochenen Läufen UND generationslose Zeilen, die ein
        // fehlgeschlagener Nachlauf (Phase 3) stehen gelassen hat. Zwei Löschvorgänge aus demselben
        // Grund wie in `deleteProgrammes(sourceID:exceptGeneration:)`: `NULL != 'G'` ist in SQL
        // „unbekannt", nicht „wahr".
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != activeGeneration }
        )
        // B-707: Die Namenszuordnung gehört zu denselben Sendungen und folgt jedem ihrer
        // Löschwege — inklusive der Zwei-Prädikat-Regel gegen die `NULL != 'G'`-Falle.
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != activeGeneration }
        )
        // B-904 Weg 2: Senderlogos — ebenfalls zwei Prädikate wegen `NULL != 'G'`.
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != activeGeneration }
        )
        // B-905 Stufe 2: Listenzeilen fremder Generationen; die der aktiven bleibt.
        try deleteEPGChannelLists(sourceID: sourceID, exceptGeneration: activeGeneration)
        try modelContext.saveUnlessResetting()
    }

    /// Alles zur Quelle AUSSER der genannten Generation — inklusive der generationslosen Alt-Zeilen
    /// und des `sourceID == nil`-Altpools (dieselbe Begründung wie in `deleteExistingProgrammes`).
    ///
    /// **Zwei Löschvorgänge statt einem, und zwar zwingend:** In SQL ergibt `NULL != 'G'` nicht
    /// „wahr", sondern „unbekannt" — ein `generation != generation`-Prädikat erfasst die
    /// generationslosen Zeilen deshalb **nicht**. Gemessen: Der erste Entwurf ließ sie stehen, sie
    /// wären als unsichtbarer Rest dauerhaft liegengeblieben. Zwei einfache Prädikate sind hier
    /// außerdem das kleinere Übel gegenüber einem zusammengesetzten, das den Typprüfer überfordert
    /// (siehe `ProgrammeFetch`).
    private func deleteProgrammes(
        sourceID: UUID, exceptGeneration generation: UUID, includingLegacyPool: Bool = true
    ) throws {
        // **Ohne Altpool (B-905, „Altpool behalten"):** Dieselben zwei Prädikate je Tabelle, nur ohne
        // `sourceID == nil`. Die Fassung mit Altpool bleibt Zeile für Zeile die bisherige.
        guard includingLegacyPool else {
            try deleteOwnProgrammes(sourceID: sourceID, exceptGeneration: generation)
            return
        }
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate {
                ($0.sourceID == sourceID || $0.sourceID == nil) && $0.generation == nil
            }
        )
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate {
                ($0.sourceID == sourceID || $0.sourceID == nil) && $0.generation != generation
            }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate {
                ($0.sourceID == sourceID || $0.sourceID == nil) && $0.generation == nil
            }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate {
                ($0.sourceID == sourceID || $0.sourceID == nil) && $0.generation != generation
            }
        )
        // B-904 Weg 3: Senderlogos, dieselben zwei Prädikate.
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate {
                ($0.sourceID == sourceID || $0.sourceID == nil) && $0.generation == nil
            }
        )
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate {
                ($0.sourceID == sourceID || $0.sourceID == nil) && $0.generation != generation
            }
        )
        // B-905 Stufe 2: Listenzeilen anderer Generationen — ohne Altpool-Prädikat.
        try deleteEPGChannelLists(sourceID: sourceID, exceptGeneration: generation)
    }

    /// Wie `deleteProgrammes(sourceID:exceptGeneration:)`, aber ohne die `sourceID == nil`-Altzeilen.
    private func deleteOwnProgrammes(sourceID: UUID, exceptGeneration generation: UUID) throws {
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != generation }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != generation }
        )
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == nil }
        )
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation != generation }
        )
        // B-905 Stufe 2: Listenzeilen anderer Generationen.
        try deleteEPGChannelLists(sourceID: sourceID, exceptGeneration: generation)
    }

    private func deleteProgrammes(sourceID: UUID, onlyGeneration generation: UUID) throws {
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
        // B-904 Weg 4: Senderlogos der gescheiterten Staging-Generation.
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
        // B-905 Stufe 2: Die Listenzeile der gescheiterten Staging-Generation.
        try modelContext.delete(
            model: CachedEPGChannelList.self,
            where: #Predicate { $0.sourceID == sourceID && $0.generation == generation }
        )
    }

    /// Die Namenszuordnung einer Quelle, restlos (B-707) — für die Quellen-Löschung.
    ///
    /// Sie wohnt bei den übrigen EPG-Löschwegen und nicht an der Aufrufstelle: Wer hier einen Weg
    /// ergänzt, sieht die anderen daneben. Genau daran ist die Zuordnung sonst leicht zu vergessen.
    func deleteEPGChannelNames(sourceID: UUID) throws {
        try modelContext.delete(
            model: CachedEPGChannelName.self, where: #Predicate { $0.sourceID == sourceID }
        )
    }

    func deleteExistingProgrammes(sourceID: UUID) throws {
        // Alt-Zeilen (`sourceID == nil`, Bestand vor Einführung des Felds) mit abräumen: sie sind
        // keiner Quelle zuordenbar und würden sonst JEDEN Refresh überleben — dauerhaft neben den
        // frischen Daten liegend könnten ihre veralteten Zeiten die Now/Next-Auswahl überschatten.
        // Der Alt-Pool leert sich so beim ersten Refresh irgendeiner Quelle;
        // andere Quellen heilen ihre Programme beim eigenen nächsten Refresh (dokumentierter Weg).
        try modelContext.delete(
            model: CachedProgramme.self,
            where: #Predicate { $0.sourceID == sourceID || $0.sourceID == nil }
        )
        try modelContext.delete(
            model: CachedEPGChannelName.self,
            where: #Predicate { $0.sourceID == sourceID || $0.sourceID == nil }
        )
        // B-904 Weg 5: Senderlogos.
        try modelContext.delete(
            model: CachedEPGChannelIcon.self,
            where: #Predicate { $0.sourceID == sourceID || $0.sourceID == nil }
        )
        // B-905 Stufe 2: Listenzeilen der Quelle, ohne Altpool-Prädikat.
        try deleteEPGChannelLists(sourceID: sourceID)
    }
}
