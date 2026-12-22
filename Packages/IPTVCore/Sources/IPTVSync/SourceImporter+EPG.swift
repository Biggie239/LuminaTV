import Foundation

// B-600: Die EPG-Stufe (gemeinsam fuer M3U und Xtream) liegt in einer eigenen Datei -- die
// Adress-Pruefung, das Entpacken, die Plausibilitaetspruefung und der Zwei-Phasen-Import haben
// `SourceImporter.swift` ueber die file_length-Schwelle geschoben. Reiner Umzug, kein
// Verhaltensunterschied; dasselbe Muster wie `SourceImporter+Xtream.swift`.
extension SourceImporter {
    /// Zerlegt den rohen `url-tvg`-Kopfwert in nutzbare Feed-Adressen (B-600 PR 3).
    ///
    /// **Getrennt wird nur an Kommata, denen ein neues URI-Schema folgt** (`xyz://`). Das Komma ist
    /// ein legales Pfadzeichen (empirisch belegt im Plan): Ein naiver Komma-Split zerlegte eine
    /// einzelne Adresse mit Komma im Pfad falsch. Mit dieser Regel bleibt der Ein-Adress-Fall —
    /// inklusive Komma im Pfad — exakt beim heutigen Verhalten; erst eine echte Liste wird zur
    /// Liste.
    ///
    /// **Jedes Schema, nicht nur `http(s)`:** Trennte man nur vor `http`, klebte
    /// eine unbrauchbare Adresse ZWISCHEN zwei gültigen (`…a.xml,ftp://bad,…b.xml`) als
    /// Pfad-Anhängsel an der ersten — die Validierung hielte das Gebilde für gültig (Schema und Host
    /// stimmen ja), der Abruf ginge auf eine Unsinns-Adresse, und ein erreichbarer Feed wäre
    /// verloren. Also: an jeder Schema-Grenze trennen, das Aussortieren übernimmt `validHTTPURL`.
    ///
    /// Der Split ist bewusst Import-Politik und kein Parser-Feature: `ParsedM3UPlaylist.epgURL`
    /// bleibt der rohe Kopfwert, den `skipEPGStage` für die Grund-Unterscheidung braucht.
    ///
    /// **Eine Berechnung, eine Wahrheit (B-733 PR 2):** Splitten, Validieren und Deckeln passieren
    /// ausschließlich in `M3UEPGAddressResolution.headerFeeds`; diese Funktion protokolliert nur
    /// noch dessen Ergebnis (nur Zahlen, keine Adressen — ADR 0002), kein stiller Deckel (B-600).
    func epgFeedCandidates(from raw: String?, sourceID: UUID) -> [URL] {
        let (used, droppedCount) = M3UEPGAddressResolution.headerFeeds(from: raw)
        logHeaderCap(rawHeaderValue: raw, usedCount: used.count, droppedCount: droppedCount, sourceID: sourceID)
        return used
    }

    /// Protokolliert die Kopf-Deckelung anhand bereits vorhandener Zahlen (B-733 PR 3, Punkt 2) —
    /// die Feed-Liste selbst wird dafür NICHT neu berechnet. `runM3UEPGStage` kennt `usedCount` und
    /// `droppedCount` bereits aus `M3UEPGAddressResolution.resolve` (derselben Auflösung, die auch
    /// über den Zweig entscheidet) und ruft diese Funktion direkt; `epgFeedCandidates` — weiterhin
    /// die Kandidaten-Zerlegung selbst, siehe deren Tests — bleibt ihr einziger zweiter Aufrufer.
    /// Nur die rohe Kandidatenzahl (für die Guard-Bedingung „mehr als ein Kandidat") wird hier aus
    /// dem Kopfwert ermittelt — ein reiner, günstiger String-Split ohne URL-Validierung, also keine
    /// zweite Wahrheit über WELCHE Adressen benutzt werden.
    func logHeaderCap(rawHeaderValue raw: String?, usedCount: Int, droppedCount: Int, sourceID: UUID) {
        let candidateCount = M3UEPGAddressResolution.headerCandidateValues(from: raw).count
        if let line = Self.epgFeedLogLine(
            sourceID: sourceID, candidateCount: candidateCount,
            usedCount: usedCount, droppedCount: droppedCount
        ) {
            logger.info("\(line, privacy: .public)")
        }
    }

    /// Reine Formatierung der Deckel-Protokollzeile, getrennt vom `os.Logger`-Aufruf und damit
    /// ohne I/O testbar (T3, B-733 PR 2). `nil`, wenn nichts zu protokollieren ist — dieselbe
    /// Bedingung wie zuvor: mehr als ein Kandidat oder ein durch den Deckel verworfener.
    /// Trägt neben der `sourceID` (Geräte-/Quellenkennung, keine Adresse) ausschließlich Zahlen
    /// — nie eine EPG- oder Playlist-Adresse (B-600: kein stiller Deckel; ADR 0002: keine
    /// Adressen im Log).
    static func epgFeedLogLine(
        sourceID: UUID, candidateCount: Int, usedCount: Int, droppedCount: Int
    ) -> String? {
        guard candidateCount > 1 || droppedCount > 0 else { return nil }
        let validCount = usedCount + droppedCount
        return """
        epg-feeds sourceID=\(sourceID) candidates=\(candidateCount) valid=\(validCount) \
        used=\(usedCount) capped=\(droppedCount > 0)
        """
    }

    /// Die EPG-Stufe wird übersprungen, weil der Playlist-Kopf keine brauchbare Adresse nennt.
    ///
    /// **Zwei Sachverhalte, die bisher zusammenfielen:** Nennt die Playlist
    /// gar keine Adresse, ist das dauerhaft. Nennt sie eine unbrauchbare (relativ, ohne Host,
    /// falsches Schema), könnte der Anbieter das korrigieren. Der Hinweistext in der Oberfläche darf
    /// beides nicht verwechseln, seit er von „dauerhaft" spricht — deshalb reist der Grund im
    /// `ImportSummary` mit.
    ///
    /// **Und anders als beim TRANSIENTEN Fehler** (dort bleibt der alte Stand bewusst stehen):
    /// Entfernt der Anbieter seine EPG-Quelle dauerhaft, würde ein alter Programmführer für immer
    /// falsche Sendezeiten zeigen — veraltete Einträge der Quelle werden daher geräumt. Scheitert
    /// das Räumen selbst, bleibt der veraltete Stand liegen und wird als `.epg`-Teilfehler sichtbar
    /// gemacht, statt vollen Erfolg zu melden.
    /// **Wirft ausschließlich bei Abbruch** — dasselbe Muster wie die drei
    /// `catch is CancellationError`-Zweige in `runEPGStage`, und hier inzwischen zwingend: Das
    /// Räumen läuft jetzt unter der Quellen-Sperre, kann also beim **Warten** abgebrochen werden.
    /// Vorher war `CancellationError` an dieser Stelle unmöglich, weshalb der `catch` unten alles
    /// gleich behandeln durfte. Täte er das weiter, sähe ein Nutzer-Abbruch wie ein gewöhnlicher
    /// EPG-Teilfehler aus: Der Import käme als Teil-Erfolg zurück, der Controller schriebe den
    /// „zuletzt aktualisiert"-Zeitstempel und meldete Erfolg — für einen Lauf, den der Nutzer
    /// abgebrochen hat.
    /// **Räumt die Herkunft im selben gedeckten Schreibvorgang wie den leeren Bestand** (B-733
    /// PR 3, Punkt 3): `epgOrigin: .set(nil)` reicht bis in denselben Umschwenk, der auch die
    /// leere Generation aktiv setzt — kein separater, nachgelagerter Sperrenlauf, in dem ein
    /// überlappender Import diesem hier zuvorkommen könnte.
    /// `reason`: kommt bereits aufgelöst vom Aufrufer
    /// (`M3UEPGAddressResolution.resolve` unterscheidet `.noAddress`/`.unusableHeaderAddress`
    /// bereits für die Zweig-Entscheidung in `runM3UEPGStage`). Diese Funktion leitet den Grund
    /// NICHT ein zweites Mal aus dem Rohkopf ab — heute deckungsgleich, aber ein dritter Grund im
    /// selben `.none`-Zweig würde sonst an der Auflösung vorbei falsch beschriftet und geräumt.
    func skipEPGStage(
        reason: ImportSummary.EPGSkipReason, channelCount: Int, sourceID: UUID,
        onEvent: ImportProgressHandler?, expectedWrite: EPGStorePolicy.ImportWrite? = nil,
        admittedOrder: EPGOrder? = nil
    ) async throws -> ImportSummary {
        if reason == .unusableAddress {
            // Ohne die Adresse selbst zu protokollieren (ADR 0002) — nur die Tatsache.
            logger.error("EPG-Adresse im Playlist-Kopf ist unbrauchbar — Quelle \(sourceID, privacy: .public)")
        }
        do {
            // B-905, Plan §7.2: Auch der Leerpfad läuft über einen Auftrag. Ohne Änderungszeilen
            // gilt er immer; nicht zugelassen ist er wie ein gescheitertes Räumen (alter Stand bleibt).
            // `admittedOrder` (B-905 PR 5a): der M3U-Start hat den Auftrag schon unter dem Tor angemeldet.
            let registered: EPGOrder?
            if let admittedOrder {
                registered = admittedOrder
            } else {
                registered = try await beginImportOrder(sourceID: sourceID, expectedWrite: expectedWrite)
            }
            guard let order = registered else { throw EPGOrderSuperseded() }
            try await cache.replaceProgrammes(order: order, [], epgOrigin: .set(nil), orderGuard: cache.orderCheck)
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(
                channelCount: channelCount, programmeCount: 0, epgSkipped: true,
                epgSkipReason: reason, partialFailures: []
            )
        } catch is CancellationError {
            // VOR dem allgemeinen Zweig: Ein Abbruch ist kein Teilfehler (Begründung an der
            // Signatur). Am Cache ist dabei nichts angefasst — das Räumen kam nicht bis zum Zug.
            throw CancellationError()
        } catch {
            logger.error("Räumen des veralteten EPG-Stands fehlgeschlagen für Quelle \(sourceID, privacy: .public)")
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(
                channelCount: channelCount, programmeCount: 0, epgSkipped: true, partialFailures: [.epg]
            )
        }
    }

    // MARK: - EPG-Stufe (gemeinsam für Xtream + M3U)

    /// Intern statt private (B-609, Datei-Split): Der ausgelagerte Xtream-Pfad
    /// (`SourceImporter+Xtream.swift`) wertet dasselbe Ergebnis aus.
    ///
    /// `usedFeedCount`/`failedFeedCount` (B-600 PR 3): Bilanz über die Feeds der Kandidatenliste.
    /// `failed` bleibt die Gesamtaussage „nichts importiert, alter Stand steht"; ein Teilausfall
    /// (`failedFeedCount > 0` bei `failed == false`) wird als `.epg`-Teilfehler gemeldet, die
    /// genauen Zahlen stehen nur im Log (Produktentscheid: kein eigener UI-Text).
    struct EPGStageResult {
        let programmeCount: Int
        let failed: Bool
        var usedFeedCount = 1
        var failedFeedCount = 0
        /// B-905 PR 5b (E-7): Das Scheitern ist ein überholter Auftrag (Anmeldung nicht zugelassen, Prüfung
        /// vor dem Umschwenk verneint), kein echter Fehler. Nur die offenen Wege der stillen Erneuerung
        /// lesen das; alle anderen Aufrufer sehen weiter nur `failed`.
        var superseded = false
    }

    /// Zwei-Phasen-EPG-Import über bis zu `epgFeedLimit` Feeds — bewusst unabhängig von den
    /// Kanälen, wirft nur bei Abbruch (`CancellationError`), sonst nie:
    /// (a) Download/Entpacken/Plausibilität eines Feeds scheitert → **dieser Feed** fällt aus, die
    ///     übrigen laufen weiter; umgeschwenkt wird mit den erreichbaren (Produktentscheid).
    ///     Scheitern ALLE Feeds, ist das der bisherige Einzel-Fehlschlag: kein Umschwenk, der alte
    ///     EPG-Stand bleibt vollständig stehen.
    /// (b) Streaming-Replace scheitert mitten im Lauf → der ALTE EPG-Stand bleibt ebenfalls
    ///     vollständig erhalten (B-600 PR 2: eine Generation neben dem Bestand, Umschwenk nur bei
    ///     Erfolg; ein Fehler mitten in Feed n verwirft die GESAMTE Generation — Produktentscheid,
    ///     „mit den erreichbaren umschwenken" gilt nur für Ausfälle VOR dem Schreiben).
    ///
    /// Abbruch-Ausnahme: `CancellationError` wird NIRGENDS in ein
    /// `failed`-`EPGStageResult` verwandelt, sondern rethrown — sonst sähe ein Nutzer-Abbruch wie
    /// ein normaler EPG-Fehlschlag aus und der Import käme als Teil-Erfolg zurück.
    /// `epgOrigin` (B-733 PR 3; bewusst
    /// typisiert): `EPGOriginUpdate` reist von hier bis in
    /// `cache.replaceProgrammes(...epgOrigin:)` durch — ohne Übersetzung an einer Zwischenstelle.
    /// Der Default `.unchanged` lässt das Feld unangetastet, exakt das bisherige Verhalten für ALLE
    /// bisherigen Aufrufer, insbesondere den Xtream-Pfad (siehe T4 an
    /// `EPGMultiFeedStagingTests.successfulStreamingReplaceWithDefaultOriginLeavesExistingOriginUntouched`).
    /// Vorher war `origin: String?` hier eine zweite Ausprägung derselben Falle, die Befund 1 an der
    /// Schreibnaht des Repositories bereits behoben hatte: `nil` bedeutete „unangetastet",
    /// `.set(nil)` bedeutet „räumen" — zwei Bedeutungen für denselben `String?`-Wert, nur eine
    /// Ebene höher.
    /// **Bewusst nur bei Erfolg** (Punkt 5, VERLAUF-Entscheidung — siehe `epgOriginRaw`-Doku): Ein
    /// gescheiterter Abruf lässt die Herkunft des zuletzt erfolgreichen Standes unverändert stehen,
    /// exakt wie beim Programmführer selbst. Der `epgOrigin`-Parameter wird deshalb nur bis in den
    /// Erfolgspfad (`writeEPGFeeds`s `cache.replaceProgrammes`-Aufruf) durchgereicht.
    func runEPGStage(
        from urls: [URL], sourceID: UUID, timing: ImportTimingRecorder,
        onEvent: ImportProgressHandler?,
        epgOrigin: EPGOriginUpdate = .unchanged,
        expectedWrite: EPGStorePolicy.ImportWrite? = nil,
        admittedOrder: EPGOrder? = nil
    ) async throws -> EPGStageResult {
        // B-616: Hier steht bewusst KEINE Existenzprüfung mehr. Sie lag früher an dieser Stelle
        // und war wertlos: Zwischen ihr und dem eigentlichen Schreiben liegt der
        // Feed-Download, also Minuten. Die Prüfung sitzt jetzt in den Schreibwegen selbst, unter
        // dem Quellen-Tor — siehe `ChannelCacheRepository.requireSourceRow`.
        //
        // B-905, Plan §7.2 Punkt 1: **Anmelden vor dem Download.** Das ist keine Existenzprüfung am
        // Auslöser, sondern der Beginn des Auftrags: Die Kennung, die hier entsteht, prüft der
        // Umschwenk unmittelbar vor dem Marker erneut. Ein späterer paralleler Lauf derselben
        // Playlist meldet sich danach an und macht diesen Auftrag ungültig.
        // `admittedOrder` (B-905 PR 5a): Die stille Erneuerung einer M3U-Playlist hat ihren Auftrag schon
        // gemeinsam mit der Wahl der Feeds unter dem Tor angemeldet.
        let registered: EPGOrder?
        var refused = false
        if let admittedOrder {
            registered = admittedOrder
        } else {
            let registration = try await beginImportOrderOrFail(sourceID: sourceID, expectedWrite: expectedWrite)
            registered = registration.order
            refused = registration.refused
        }
        guard let order = registered else {
            return EPGStageResult(
                programmeCount: 0, failed: true, usedFeedCount: 0, failedFeedCount: 0, superseded: refused
            )
        }
        var prepared: [PreparedEPGFeed] = []
        defer {
            for feed in prepared {
                for temp in feed.tempURLs { try? FileManager.default.removeItem(at: temp) }
            }
        }
        for (feedIndex, url) in urls.enumerated() {
            if let feed = try await prepareEPGFeedFile(
                from: url, sourceID: sourceID, feedIndex: feedIndex, timing: timing
            ) {
                prepared.append(feed)
            }
        }
        let failedFeedCount = urls.count - prepared.count

        guard !prepared.isEmpty else {
            logger.error(
                """
                EPG fehlgeschlagen für Quelle \(sourceID, privacy: .public): \
                \(urls.count, privacy: .public) Feed(s), keiner brauchbar — alter EPG-Stand bleibt erhalten
                """
            )
            return EPGStageResult(
                programmeCount: 0, failed: true, usedFeedCount: 0, failedFeedCount: failedFeedCount
            )
        }
        // B-788: Die Messung sitzt HIER und nicht in `writeEPGFeeds` — die Schreibfunktion steht
        // schon an der Parametergrenze, und die Spanne ist von außen dieselbe. Sie enthält das
        // Zerlegen mit: Der XMLTV-Parser speist den Schreiber im Strom (siehe `ImportTimingPhase`).
        let ergebnis = try await timing.measure(stage: .epg, phase: .schreiben) {
            try await writeEPGFeeds(
                prepared.map(\.feedURL), order: order,
                failedFeedCount: failedFeedCount, onEvent: onEvent, epgOrigin: epgOrigin
            )
        }
        timing.note(stage: .epg, count: ergebnis.programmeCount)
        return ergebnis
    }

    /// Die Schreibphase der EPG-Stufe: alle brauchbaren Feeds in EINEM Repository-Aufruf — eine
    /// Generation, ein Umschwenk (B-600 PR 3, die Schleife liegt bewusst im Repository; die Sperre
    /// sitzt dort an der Mutation). `epgOrigin` reist unübersetzt bis in denselben
    /// Umschwenk (Punkt 3): Schlägt der Schreibvorgang fehl, wirft dieser
    /// Aufruf/rollt der Umschwenk zurück — dann bleibt auch die Herkunft unverändert, nie nur die
    /// Sendungen.
    private func writeEPGFeeds(
        _ feedURLs: [URL], order: EPGOrder, failedFeedCount: Int, onEvent: ImportProgressHandler?,
        epgOrigin: EPGOriginUpdate
    ) async throws -> EPGStageResult {
        let sourceID = order.storeID
        do {
            // B-788/B-878: Sendungen, die vor mehr als `EPGRetention.pastWindow` (12 h) geendet
            // haben, entfallen vor dem teuren SwiftData-Insert — Now/Next braucht keine
            // Vergangenheit, das EPG-Raster 12 Stunden. Eine obere Grenze gibt es nicht, damit der
            // Cache auch längere Feed-Ausfälle überbrückt. Die Grenze wird als Argument genau
            // einmal ausgewertet — sie wandert während eines minutenlangen Imports nicht und
            // macht das Ergebnis damit reproduzierbar.
            let programmeCount = try await cache.replaceProgrammes(
                order: order, streamingFromFeeds: feedURLs, batchSize: batchSize,
                onBatch: stageProgressCallback(.epg, onEvent: onEvent),
                epgOrigin: epgOrigin, retainingFrom: EPGRetention.cutoff(now: .now),
                orderGuard: cache.orderCheck
            )
            // B-599-Diagnose (M6): Bisher wurde ausschließlich der Fehlerfall protokolliert — ein
            // erfolgreicher Lauf mit NULL Sendungen hinterließ keine Spur.
            logger.info(
                """
                epg-stage sourceID=\(sourceID, privacy: .public) \
                programmeCount=\(programmeCount, privacy: .public) \
                feedsUsed=\(feedURLs.count, privacy: .public) \
                feedsFailed=\(failedFeedCount, privacy: .public)
                """
            )
            return EPGStageResult(
                programmeCount: programmeCount, failed: false,
                usedFeedCount: feedURLs.count, failedFeedCount: failedFeedCount
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error where error is EPGOrderSuperseded || Self.isSourceRemoved(error) {
            // B-905, Plan §7.2: Ein neuerer Lauf derselben Playlist hat sich angemeldet, oder die
            // Tabelle in §4.4 erlaubt das Schreiben nicht mehr. Die Generation ist verworfen, der
            // bisherige Programmführer bleibt — dasselbe Ergebnis wie ein gescheitertes Schreiben.
            logger.notice("EPG-Auftrag überholt für Quelle \(sourceID, privacy: .public) — kein Umschwenk")
            return EPGStageResult(
                programmeCount: 0, failed: true,
                usedFeedCount: feedURLs.count, failedFeedCount: failedFeedCount, superseded: true
            )
        } catch {
            // KEIN Aufräumen hier (B-600 PR 2): Das Repository verwirft seine Staging-Zeilen selbst,
            // und der bisherige Programmführer soll gerade überleben.
            logger.error(
                """
                EPG-Import mitten im Lauf fehlgeschlagen für Quelle \(sourceID, privacy: .public) — \
                alter Programmführer bleibt erhalten, Kanäle bleiben
                """
            )
            return EPGStageResult(
                programmeCount: 0, failed: true,
                usedFeedCount: feedURLs.count, failedFeedCount: failedFeedCount
            )
        }
    }

    /// **Anmelden eines Import-Auftrags** (B-905, Plan §7.2 Punkt 1) mit der echten Prüfung. `nil`,
    /// wenn die Tabelle in §4.4 das Schreiben nicht erlaubt. Wirft wie die Schreibwege
    /// (`ImportError.sourceRemoved`, Reset, Abbruch).
    ///
    /// `expectedWrite` (B-905 PR 4): der Weg, für den sich der Lauf vor dem Download entschieden hat.
    /// Erlaubt die Tabelle jetzt einen anderen, gibt es keinen Auftrag.
    func beginImportOrder(sourceID: UUID, expectedWrite: EPGStorePolicy.ImportWrite? = nil) async throws -> EPGOrder? {
        try await cache.beginProgrammeAttempt(
            storeID: sourceID, purpose: .import, at: Date(), orderGuard: cache.orderCheck,
            expectedWrite: expectedWrite
        )
    }

    /// Wie `beginImportOrder`, aber im Vertrag der EPG-Stufe: wirft nur bei Abbruch. Jeder andere
    /// Ausgang ohne Auftrag ist ein Fehlschlag ohne Schreiben — dasselbe Ergebnis, das der
    /// Schreibweg bisher für eine gelöschte Quelle oder einen laufenden Reset lieferte.
    private func beginImportOrderOrFail(
        sourceID: UUID, expectedWrite: EPGStorePolicy.ImportWrite?
    ) async throws -> (order: EPGOrder?, refused: Bool) {
        do {
            if let order = try await beginImportOrder(sourceID: sourceID, expectedWrite: expectedWrite) {
                return (order, false)
            }
            logger.notice("EPG-Auftrag nicht zugelassen für Quelle \(sourceID, privacy: .public) — nichts geschrieben")
            // `refused` (B-905 PR 5b): die Prüfung hat verneint — ein überholter Auftrag, kein Fehler.
            return (nil, true)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error where Self.isSourceRemoved(error) {
            // B-905 PR 5b: Die Playlist ist während der Anmeldung verschwunden — überholt, kein Fehler.
            return (nil, true)
        } catch {
            logger.error("EPG-Auftrag nicht angemeldet für Quelle \(sourceID, privacy: .public) — alter Stand bleibt")
            return (nil, false)
        }
    }

    /// Ist das der Fehler „der Besitzer des Bestands ist weg“? Für die offenen Wege der stillen Erneuerung ist er ein
    /// überholter Auftrag (`superseded`), kein Fehler.
    static func isSourceRemoved(_ error: any Error) -> Bool {
        if case ImportError.sourceRemoved = error { return true }
        return false
    }

    /// Ein Feed, fertig zum Parsen — plus alles, was danach zu löschen ist.
    ///
    /// **Die Temp-Dateien gehören dem Importer, nicht dem Repository:** Der Schreib-Block der
    /// Wirbelsäule ist bewusst synchron, alle Dateien müssen also VOR dem Schreiben fertig auf
    /// Platte liegen und bis danach überleben. Bis zu `epgFeedLimit` entpackte Feeds koexistieren
    /// damit transient — das gehört zur Plattenspitzen-Frage des Gerätetests.
    private struct PreparedEPGFeed {
        let feedURL: URL
        let tempURLs: [URL]
    }

    /// Lädt, protokolliert, entpackt und prüft EINEN Feed. Liefert `nil`, wenn dieser Feed
    /// ausfällt (geloggt; seine Temp-Dateien sind dann bereits geräumt) — wirft ausschließlich
    /// bei Abbruch.
    private func prepareEPGFeedFile(
        from url: URL, sourceID: UUID, feedIndex: Int, timing: ImportTimingRecorder
    ) async throws -> PreparedEPGFeed? {
        let epgFileURL: URL
        do {
            epgFileURL = try await timing.measure(stage: .epg, phase: .holen) {
                try await fetchEPGFile(from: url)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error(
                "EPG-Download fehlgeschlagen — Quelle \(sourceID, privacy: .public), Feed \(feedIndex, privacy: .public)"
            )
            return nil
        }
        var tempURLs = [epgFileURL]

        // B-599-Diagnose (M1): Vor dem Auswerten festhalten, WAS überhaupt ankam — je Feed eine
        // Zeile, damit ein einzelner gepackter oder winziger Feed in der Liste erkennbar bleibt.
        logEPGFeedShape(at: epgFileURL, sourceID: sourceID, feedIndex: feedIndex)

        // B-600: Gepackte Feeds entpacken. Läuft NACH der Diagnose, damit die weiterhin die rohe
        // Ankunftsform meldet. Scheitert das Entpacken, ist am Cache noch nichts angefasst.
        let unpackedURL: URL?
        do {
            unpackedURL = try timing.measureSync(stage: .epg, phase: .entpacken) {
                try EPGFeedUnpacker.unpackIfNeeded(at: epgFileURL)
            }
        } catch is CancellationError {
            // Abbruch durchreichen, NICHT in einen Feed-Ausfall verwandeln (dasselbe
            // Muster wie überall in dieser Stufe). Die eigene Temp-Datei räumen — der Aufrufer
            // kennt sie noch nicht.
            try? FileManager.default.removeItem(at: epgFileURL)
            throw CancellationError()
        } catch {
            logger.error(
                "EPG-Feed ließ sich nicht entpacken — Quelle \(sourceID, privacy: .public), Feed \(feedIndex, privacy: .public)"
            )
            try? FileManager.default.removeItem(at: epgFileURL)
            return nil
        }
        if let unpackedURL {
            tempURLs.append(unpackedURL)
            logEPGFeedShape(at: unpackedURL, sourceID: sourceID, feedIndex: feedIndex, unpacked: true)
        }
        let feedURL = unpackedURL ?? epgFileURL

        // B-600, erste Verteidigungslinie: Ein Feed in einem nicht unterstützten Archivformat wird
        // VOR dem Schreiben abgefangen. Die Prüfung lehnt bewusst NUR bei positivem Gegenbeweis ab.
        guard EPGFeedUnpacker.mayContainXMLTV(at: feedURL) else {
            let signature = EPGFeedUnpacker.unsupportedSignatureName(at: feedURL) ?? "unbekannt"
            logger.error(
                """
                EPG-Feed ist kein XMLTV (\(signature, privacy: .public)) — \
                Quelle \(sourceID, privacy: .public), Feed \(feedIndex, privacy: .public)
                """
            )
            for temp in tempURLs { try? FileManager.default.removeItem(at: temp) }
            return nil
        }
        return PreparedEPGFeed(feedURL: feedURL, tempURLs: tempURLs)
    }

    /// Lädt einen XMLTV-Export **auf Platte** (statt in den Speicher) — große Feeds (hunderte MB)
    /// werden nie voll materialisiert. Test-Transports ohne `downloadFile` fallen auf `data` +
    /// Temp-Datei zurück und durchlaufen denselben Streaming-Pfad. Der Aufrufer verantwortet das
    /// Löschen der gelieferten Datei.
    private func fetchEPGFile(from url: URL) async throws -> URL {
        if let downloadFile = transport.downloadFile {
            return try await downloadFile(url)
        }
        let data = try await transport.data(url)
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-\(UUID().uuidString).xml")
        try data.write(to: fileURL)
        return fileURL
    }
}
