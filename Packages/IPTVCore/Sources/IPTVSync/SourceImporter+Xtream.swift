import Foundation
import IPTVModels
import IPTVParsing
import IPTVProviders

/// Xtream-Importpfad des Koordinators — ausgelagert aus `SourceImporter.swift` (B-609,
/// T-007-Muster wie B-528/B-594). Reine Verschiebung, keine Verhaltensaenderung: Die Datei war
/// bereits vor diesem PR ueber der 400-Zeilen-Grenze, und die Import-Klammer fuer die
/// Heal-Sperre hat sie weiter wachsen lassen. `private` wurde dabei zu `fileprivate`-freiem
/// `internal`, weil die Helfer nun ueber die Dateigrenze gerufen werden.
extension SourceImporter {
    // MARK: - Xtream

    func importXtream(
        _ source: SourceSnapshot, timing: ImportTimingRecorder, onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary {
        let client: XtreamClient
        do {
            client = try ProviderAccess.xtreamClient(source: source, store: store, transport: transport)
        } catch XtreamAccessError.missingCredential {
            throw ImportError.missingCredential
        } catch {
            throw ImportError.invalidURL
        }
        // B-765: Xtream-Pendant zu `loadM3UAccess` — dieselbe EINE Schema-Prüfung
        // (`M3UEPGAddressResolution.validHTTPURL`, hier über `ProviderAccess.
        // isValidXtreamServerAddress` auf `host`/`port`/`https` rekombiniert) VOR der ersten
        // Anfrage an den Server. Ein gespeichertes Secret mit leerem/kaputtem Host (Altbestand
        // von vor B-765 oder ein Secret, das nie durchs Formular lief) scheitert ab jetzt hier
        // statt mit einem für den Nutzer irreführenden Netz-/Auth-Fehler.
        guard ProviderAccess.isValidXtreamServerAddress(host: client.host, port: client.port, https: client.https) else {
            throw ImportError.invalidURL
        }

        var partialFailures: Set<ImportStage> = []
        var totalChannelCount = 0

        // Live-Streams sind die einzige Pflichtstufe: scheitert diese, wirft `import(_:)` — der
        // Cache wird in dem Fall NICHT angefasst (scoped Replace läuft erst nach erfolgreichem
        // Fetch), alte Live-Einträge bleiben also ebenfalls unangetastet.
        totalChannelCount += try await importXtreamLive(
            source: source, client: client, timing: timing, onEvent: onEvent
        )

        // VOD (Filme) UND Serien sind best-effort, gemeinsam über `importBestEffortChannels`
        // (B-414: extrahiert, weil `importXtream` inline sonst die harte
        // `function_body_length`-Schwelle reißt) — siehe deren Doc für die genaue Semantik
        // (Fetch best-effort, Cache-Write fatal).
        let vodClient = client.measuring(into: timing.sink(for: .vod))
        if let vodCount = try await importBestEffortChannels(
            kind: .vod, sourceID: source.id, timing: timing, onEvent: onEvent,
            unavailableLogMessage:
                "VOD-Streams nicht verfügbar für Quelle \(source.id) — vorhandener VOD-Bestand bleibt erhalten",
            fetch: {
                let streams = try await vodClient.vodStreams()
                let categoryNames = categoryNameMap((try? await vodClient.vodCategories()) ?? [])
                return timing.measureSync(stage: .vod, phase: .umformen) {
                    streams.map { ImportMapping.xtreamVOD($0, categoryNames: categoryNames) }
                }
            }
        ) {
            totalChannelCount += vodCount
        } else {
            partialFailures.insert(.vod)
        }

        let seriesClient = client.measuring(into: timing.sink(for: .series))
        if let seriesCount = try await importBestEffortChannels(
            kind: .series, sourceID: source.id, timing: timing, onEvent: onEvent,
            unavailableLogMessage:
                "Serien nicht verfügbar für Quelle \(source.id) — vorhandener Serien-Bestand bleibt erhalten",
            fetch: {
                let series = try await seriesClient.series()
                let categoryNames = categoryNameMap((try? await seriesClient.seriesCategories()) ?? [])
                return timing.measureSync(stage: .series, phase: .umformen) {
                    series.map { ImportMapping.xtreamSeries($0, categoryNames: categoryNames) }
                }
            }
        ) {
            totalChannelCount += seriesCount
        } else {
            partialFailures.insert(.series)
        }

        logger.info("Xtream-Import erfolgreich: \(totalChannelCount, privacy: .public) Kanäle für Quelle \(source.id, privacy: .public)")

        // EPG-Stufe (gemeinsam mit M3U, siehe runEPGStage) — nie fatal, Kanäle bleiben immer.
        onEvent?(.stageStarted(.epg))
        // B-905 PR 4, Plan §4.4: Erlaubt die Tabelle nichts, bleibt der Bestand, ohne Hinweis (C8).
        if let early = try await xtreamEPGEarlyExit(
            sourceID: source.id, channelCount: totalChannelCount, partialFailures: partialFailures, onEvent: onEvent
        ) { return early }
        let epgURL: URL
        do {
            try Task.checkCancellation()
            epgURL = try client.xmltvURL()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            partialFailures.insert(.epg)
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(channelCount: totalChannelCount, programmeCount: 0, epgSkipped: true, partialFailures: partialFailures)
        }
        // Genau EIN Feed — Xtream berechnet seine xmltv-Adresse selbst, der Mehr-Feed-Pfad aus
        // B-600 PR 3 ändert hier nichts außer der Listenform.
        let epgResult = try await runEPGStage(
            from: [epgURL], sourceID: source.id, timing: timing, onEvent: onEvent
        )
        try Task.checkCancellation()
        if epgResult.failed {
            partialFailures.insert(.epg)
            onEvent?(.stageSkipped(.epg))
        } else {
            onEvent?(.stageCompleted(.epg, count: epgResult.programmeCount))
        }
        return ImportSummary(
            channelCount: totalChannelCount,
            programmeCount: epgResult.programmeCount,
            epgSkipped: epgResult.failed,
            partialFailures: partialFailures
        )
    }

    /// Die Vorentscheidung der EPG-Stufe bei Xtream (B-905 PR 4, Plan §4.4). `nil`: Die Stufe läuft. Bei
    /// Xtream meinen Altweg und Anbieter-Feeds dieselbe Adresse; der Auftrag verlangt deshalb keinen
    /// bestimmten Weg, nur „irgendein Schreiben".
    private func xtreamEPGEarlyExit(
        sourceID: UUID, channelCount: Int, partialFailures: Set<ImportStage>, onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary? {
        switch try await epgImportDecision(sourceID: sourceID) {
        case .write: return nil
        case .nothing:
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(
                channelCount: channelCount, programmeCount: 0, epgSkipped: false, partialFailures: partialFailures
            )
        case .unreadable:
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(
                channelCount: channelCount, programmeCount: 0, epgSkipped: true,
                partialFailures: partialFailures.union([.epg])
            )
        }
    }

    /// **Die Pflichtstufe des Xtream-Imports: Anmeldung, Live-Kategorien, Live-Streams, Schreiben.**
    ///
    /// Aus `importXtream` herausgezogen (B-788), weil die Phasenmessung sie über die harte
    /// `function_body_length`-Schwelle gehoben hätte — dieselbe Auslagerung, die
    /// `importBestEffortChannels` schon für Filme und Serien ist. Das Fehlerverhalten wandert
    /// unverändert mit: Jeder Ausgang wirft wie zuvor, nichts wird hier zu einem Teilfehler.
    private func importXtreamLive(
        source: SourceSnapshot, client: XtreamClient,
        timing: ImportTimingRecorder, onEvent: ImportProgressHandler?
    ) async throws -> Int {
        onEvent?(.stageStarted(.channels))
        // B-788: Der Client bekommt einen an DIESE Stufe gebundenen Messempfänger. Damit landen
        // Leitungs- und JSON-Zeit im richtigen Topf, ohne dass irgendwo ein veränderlicher
        // „aktuelle Stufe"-Merker steht, der bei nebenläufigen Abrufen falsch buchen könnte.
        let liveClient = client.measuring(into: timing.sink(for: .channels))
        do {
            try Task.checkCancellation()
            // Die Anmeldung zählt eigens: Sie läuft einmal je Import und ist die erste Anfrage
            // überhaupt — steckte sie in `holen`, wäre nicht erkennbar, ob ein Anbieter beim
            // Verbindungsaufbau bremst oder bei der Datenmenge.
            let authentication = try await timing.measure(stage: .channels, phase: .anmelden) {
                try await client.authenticateWithServerInfo()
            }
            let userInfo = authentication.userInfo
            // B-859: Dieselbe Antwort trägt die Verbindungsgrenze — keine zweite Anfrage. Best-effort:
            // Ein Schreibfehler hier darf den Import nie scheitern lassen.
            try? await cache.storeConnectionLimit(
                sourceID: source.id,
                accountDigest: ConnectionAccountKey.digest(
                    host: client.host, port: client.port, username: client.username
                ),
                maxConnections: userInfo.maxConnections,
                subscription: ProviderSubscription(userInfo),
                // B-891: Der Import kennt die Antwort — fehlt die Zeitzone dort, fällt der alte Wert weg.
                serverTimeZone: ServerTimeZoneUpdate(serverInfo: authentication.serverInfo)
            )

            // Kategorien best-effort: ohne sie fehlt nur die Gruppierung (groupTitle nil),
            // der Kanal-Import selbst darf daran nicht scheitern.
            let liveCategoryNames = categoryNameMap((try? await liveClient.liveCategories()) ?? [])

            let liveStreams = try await liveClient.liveStreams()
            let liveChannels = timing.measureSync(stage: .channels, phase: .umformen) {
                liveStreams.map { ImportMapping.xtreamLive($0, categoryNames: liveCategoryNames) }
            }
            try Task.checkCancellation()
            try await timing.measure(stage: .channels, phase: .schreiben) {
                try await cache.replaceChannels(
                    sourceID: source.id, kind: .live, liveChannels, batchSize: batchSize,
                    onBatch: stageProgressCallback(.channels, onEvent: onEvent)
                )
            }
            timing.note(stage: .channels, count: liveChannels.count)
            onEvent?(.stageCompleted(.channels, count: liveChannels.count))
            return liveChannels.count
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as XtreamError {
            throw Self.importError(for: error)
        } catch let error as ImportError {
            throw error
        } catch {
            throw ImportError.network((error as? URLError)?.code)
        }
    }

    /// Fehlerklassen sauber trennen, damit die UI die richtige Recovery-Botschaft zeigt:
    /// offline/Server weg ≠ abgelehnte Zugangsdaten ≠ kaputte Antwort.
    private static func importError(for error: XtreamError) -> ImportError {
        switch error {
        case .transport(let underlying): .network((underlying as? URLError)?.code)
        case .authFailed: .authentication
        case .accountExpired: .accountExpired
        case .loginNotAccepted: .loginNotAccepted
        case .decoding, .invalidURL: .parse(error)
        }
    }

    /// Best-effort Fetch + fataler Cache-Write für EINE Xtream-Kanal-Stufe (VOD/Serien, B-414:
    /// extrahiert aus `importXtream`, das sonst inline die harte `function_body_length`-Schwelle
    /// reißt — beide Stufen teilten exakt dieses Muster). `fetch` liefert die bereits gemappten
    /// Kanäle; scheitert es (Panel bietet die Stufe nicht an), bleibt der vorhandene Bestand
    /// UNANGETASTET (kein Replace) — kein transienter Endpoint-Fehler ist fatal. Der anschließende
    /// Cache-Write dagegen IST fatal (wirft aus `import(_:)` heraus, siehe Aufrufer) — ein
    /// Fehlschlag dort (z.B. Store kann nicht sichern) ist kein Endpoint-Problem.
    /// Rückgabe `nil` bedeutet „Stufe nicht verfügbar" (Aufrufer meldet `partialFailures`);
    /// bei Erfolg der geschriebene Kanal-Count.
    ///
    /// **`stage` wird aus `kind` abgeleitet statt daneben übergeben** (B-788): Beide Aufrufer
    /// setzten sie schon immer paarweise (`.vod`/`.vod`, `.series`/`.series`), und zwei Parameter,
    /// die sich nie unabhängig ändern dürfen, sind eine Gelegenheit, sie einmal falsch zu paaren.
    func importBestEffortChannels(
        kind: ChannelKind, sourceID: UUID,
        timing: ImportTimingRecorder, onEvent: ImportProgressHandler?,
        unavailableLogMessage: String, fetch: () async throws -> [CachedChannelDTO]
    ) async throws -> Int? {
        let stage = ImportStage(kind)
        onEvent?(.stageStarted(stage))
        try Task.checkCancellation()
        let channels: [CachedChannelDTO]
        do {
            channels = try await fetch()
        } catch is CancellationError {
            // **Ein Abbruch ist keine fehlende Stufe** (B-612 PR 3). Das frühere `try?` schluckte
            // ihn: Die Stufe galt als „beim Anbieter nicht verfügbar", der Import lief weiter und
            // hätte den Abbruch obendrein als Teilausfall bilanziert. Der Unterschied ist für den
            // Nutzer sichtbar — „dieser Anbieter hat keine Filme" statt „du hast abgebrochen".
            throw CancellationError()
        } catch {
            logger.info("\(unavailableLogMessage, privacy: .public)")
            onEvent?(.stageSkipped(stage))
            return nil
        }
        try Task.checkCancellation()
        try await timing.measure(stage: stage, phase: .schreiben) {
            try await cache.replaceChannels(
                sourceID: sourceID, kind: kind, channels, batchSize: batchSize,
                onBatch: stageProgressCallback(stage, onEvent: onEvent)
            )
        }
        timing.note(stage: stage, count: channels.count)
        onEvent?(.stageCompleted(stage, count: channels.count))
        return channels.count
    }

}
