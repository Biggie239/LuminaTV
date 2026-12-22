import Foundation

extension SourceImporter {
    /// Eingaben der M3U-EPG-Stufe — gebündelt, damit `runM3UEPGStage` unter dem
    /// Parameter-Deckel bleibt.
    struct M3UEPGStageRequest: Sendable {
        let playlistURL: URL
        let customAddress: String?
        let overrideExpected: Bool
        let rawEPGAddress: String?
        let channelCount: Int
        let sourceID: UUID
        /// Die Quelle samt Abdruck ihrer Playlist-Adresse beim Abruf — für die gemerkte Kopf-Adresse
        /// (B-905 PR 5a): Sie gehört zu genau dieser Playlist.
        let source: SourceSnapshot
        let playlistDigest: String
        /// Das Ticket dieses Vollimports (nur bei offenem Schalter gezogen, `EPGHeaderLedger`).
        let headerTicket: UInt64?
    }

    /// Die EPG-Stufe des M3U-Imports (B-733): Auflösung eigene Adresse → Kopf → Ableitung,
    /// danach derselbe Fetch-/Staging-Pfad wie bisher.
    ///
    /// **Eine Wahrheit für die Feed-Liste**: `feeds` aus der Auflösung wird
    /// in JEDEM Zweig unverändert benutzt — auch beim Kopf-Ursprung. Vorher berechnete der
    /// Kopf-Zweig dieselbe Kette ein zweites Mal (`epgFeedCandidates`), nur um die Deckel-
    /// Protokollzeile zu erzeugen; das Ergebnis der Auflösung wurde dabei verworfen. Die Auflösung
    /// liefert `droppedHeaderCandidates` jetzt mit, `logHeaderCap` protokolliert nur noch.
    ///
    /// **Herkunft im selben Umschwenk wie der Marker** (Punkt 3): `.set(origin.storageRaw)` reist als
    /// `EPGOriginUpdate` bis in `withProgrammeGenerationSwap` (`runEPGStage` → `writeEPGFeeds` →
    /// `cache.replaceProgrammes(...epgOrigin:)`). Ein separater, nachgelagerter `setEPGOrigin`-Aufruf
    /// mit eigener Sperre entfällt damit — genau das Fenster, in dem ein überlappender Import
    /// dazwischenfunken und eine inzwischen überholte Herkunft festschreiben konnte.
    ///
    /// `timing` steht bewusst NEBEN dem Request und nicht darin (B-788): Der Request ist ein
    /// Datenwert, der Zähler ein Mitarbeiter mit Lebensdauer. In den Wert gepackt wäre er bei
    /// jedem künftigen Vergleich oder Protokollieren des Requests mit dabei.
    func runM3UEPGStage(
        _ request: M3UEPGStageRequest, timing: ImportTimingRecorder, onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary {
        // B-905 PR 5a (Fix-Plan F5): Der Freigabeschalter wird hier genau einmal gefragt. Geschlossen geht der
        // Import den Weg von `release/2.0` (§22) — eine eigene Funktion, wortgleich zur Basis, ohne
        // Kopf-Mechanismus und ohne Schlüsselbund-Zugriff.
        guard cache.sourcesGateIsOpen else {
            return try await runM3UEPGStageClosed(request, timing: timing, onEvent: onEvent)
        }
        return try await runM3UEPGStageOpen(request, timing: timing, onEvent: onEvent)
    }

    /// **Geschlossener Schalter: der Weg von `release/2.0`**, wortgleich zur Basis (Beleg im PR: `git diff`).
    func runM3UEPGStageClosed(
        _ request: M3UEPGStageRequest, timing: ImportTimingRecorder, onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary {
        // B-905 PR 4, Plan §4.4: Zuerst die Tabelle. „Nichts" heißt: kein Download, kein Leerpfad, der
        // Bestand bleibt — und weil der Nutzer es so wollte, auch kein Teilfehler-Hinweis (C8).
        let path: EPGStorePolicy.ImportWrite
        switch try await epgImportDecision(sourceID: request.sourceID) {
        case .write(let decided): path = decided
        case .nothing: return quietEPGSummary(channelCount: request.channelCount, onEvent: onEvent)
        case .unreadable: return failedEPGSummary(channelCount: request.channelCount, onEvent: onEvent)
        }
        // Das Altfeld gilt nur auf dem Altweg. Nach einer Übernahme liest 2.0 es nie wieder (§5.2
        // „einmalig"); es bleiben Kopf und Ableitung.
        let readsLegacyField = path == .legacyPath
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: readsLegacyField ? request.customAddress : nil,
            overrideExpected: readsLegacyField && request.overrideExpected,
            rawHeaderValue: request.rawEPGAddress,
            playlistURL: request.playlistURL
        )
        logEPGResolve(outcome, sourceID: request.sourceID)

        switch outcome {
        case .feeds(let feeds, let origin, let droppedHeaderCandidates):
            if origin == .playlistHeader {
                logHeaderCap(
                    rawHeaderValue: request.rawEPGAddress, usedCount: feeds.count,
                    droppedCount: droppedHeaderCandidates, sourceID: request.sourceID
                )
            }
            try Task.checkCancellation()
            let epgResult = try await runEPGStage(
                from: feeds, sourceID: request.sourceID, timing: timing, onEvent: onEvent,
                epgOrigin: .set(origin.storageRaw), expectedWrite: path
            )
            try Task.checkCancellation()
            return feedSummary(epgResult, channelCount: request.channelCount, onEvent: onEvent)

        case .none(.customAddressMissingOnDevice):
            try Task.checkCancellation()
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(
                channelCount: request.channelCount, programmeCount: 0, epgSkipped: true,
                epgSkipReason: .customAddressMissingOnDevice, partialFailures: []
            )

        case .none(let noFeedReason):
            try Task.checkCancellation()
            // Der Grund steht durch die Auflösung oben
            // bereits fest (`noFeedReason`) — dieselbe Unterscheidung, die schon über diesen Zweig
            // entschieden hat, statt ihn in `skipEPGStage` ein zweites Mal aus `rawEPGAddress` zu
            // raten. `customAddressMissingOnDevice` ist in dieser Stufe unerreichbar (siehe Zweig
            // oben) und bleibt deshalb ohne eigenen Fall.
            return try await skipEPGStage(
                reason: Self.epgSkipReason(for: noFeedReason), channelCount: request.channelCount,
                sourceID: request.sourceID, onEvent: onEvent, expectedWrite: path
            )
        }
    }

    /// **Offener Schalter:** getorter Start mit Kopf-Abgleich und Auftrag (Fix-Plan F3).
    func runM3UEPGStageOpen(
        _ request: M3UEPGStageRequest, timing: ImportTimingRecorder, onEvent: ImportProgressHandler?
    ) async throws -> ImportSummary {
        // B-905 PR 5a: Tabelle (§4.4), aktuelle Playlist, Kopf-Abgleich und
        // Auftragsanmeldung stehen in EINEM getorten Schritt. „Nichts“ heißt: kein Download, kein Leerpfad,
        // der Bestand bleibt — und weil der Nutzer es so wollte, auch kein Teilfehler-Hinweis (C8).
        let started = try await startM3UEPG(request)
        let order: EPGOrder
        let outcome: M3UEPGAddressResolution.Outcome
        switch started {
        case .quiet: return quietEPGSummary(channelCount: request.channelCount, onEvent: onEvent)
        case .unreadable:
            logger.error("EPG-Tabelle nicht lesbar für Quelle \(request.sourceID, privacy: .public) — alter Stand bleibt")
            return failedEPGSummary(channelCount: request.channelCount, onEvent: onEvent)
        case .superseded: return failedEPGSummary(channelCount: request.channelCount, onEvent: onEvent)
        case .customAddressMissing:
            try Task.checkCancellation()
            onEvent?(.stageSkipped(.epg))
            return ImportSummary(
                channelCount: request.channelCount, programmeCount: 0, epgSkipped: true,
                epgSkipReason: .customAddressMissingOnDevice, partialFailures: []
            )
        case .run(let admitted, let resolved):
            order = admitted
            outcome = resolved
        }
        logEPGResolve(outcome, sourceID: request.sourceID)

        switch outcome {
        case .feeds(let feeds, let origin, let droppedHeaderCandidates):
            if origin == .playlistHeader {
                logHeaderCap(
                    rawHeaderValue: request.rawEPGAddress, usedCount: feeds.count,
                    droppedCount: droppedHeaderCandidates, sourceID: request.sourceID
                )
            }
            try Task.checkCancellation()
            let epgResult = try await runEPGStage(
                from: feeds, sourceID: request.sourceID, timing: timing, onEvent: onEvent,
                epgOrigin: .set(origin.storageRaw), expectedWrite: order.expectedWrite, admittedOrder: order
            )
            try Task.checkCancellation()
            return feedSummary(epgResult, channelCount: request.channelCount, onEvent: onEvent)

        case .none(let noFeedReason):
            try Task.checkCancellation()
            // Der Grund steht durch die Auflösung bereits fest (`noFeedReason`, PR #386).
            // `customAddressMissingOnDevice` kommt hier nie an (eigener Ausgang des Starts).
            return try await skipEPGStage(
                reason: Self.epgSkipReason(for: noFeedReason), channelCount: request.channelCount,
                sourceID: request.sourceID, onEvent: onEvent, admittedOrder: order
            )
        }
    }

    /// Das Ergebnis eines Laufs über Feeds: Ereignis und Zusammenfassung.
    private func feedSummary(
        _ result: EPGStageResult, channelCount: Int, onEvent: ImportProgressHandler?
    ) -> ImportSummary {
        if result.failed {
            onEvent?(.stageSkipped(.epg))
        } else {
            onEvent?(.stageCompleted(.epg, count: result.programmeCount))
        }
        return ImportSummary(
            channelCount: channelCount, programmeCount: result.programmeCount, epgSkipped: result.failed,
            partialFailures: result.failed || result.failedFeedCount > 0 ? [.epg] : []
        )
    }

    /// Der Lauf schreibt laut Tabelle nichts: kein Hinweis, kein Teilfehler, nichts geräumt.
    func quietEPGSummary(channelCount: Int, onEvent: ImportProgressHandler?) -> ImportSummary {
        onEvent?(.stageSkipped(.epg))
        return ImportSummary(channelCount: channelCount, programmeCount: 0, epgSkipped: false, partialFailures: [])
    }

    /// Die Tabelle ließ sich nicht lesen: wie ein gescheiterter EPG-Abruf, der alte Stand bleibt.
    func failedEPGSummary(channelCount: Int, onEvent: ImportProgressHandler?) -> ImportSummary {
        onEvent?(.stageSkipped(.epg))
        return ImportSummary(channelCount: channelCount, programmeCount: 0, epgSkipped: true, partialFailures: [.epg])
    }

    /// Reine Übersetzung ohne eigene Auflösung — hält `runM3UEPGStage` unter der Zeilen-Schwelle.
    /// `.customAddressMissingOnDevice` tritt hier nie auf (eigener `case` oben, wirft nie in
    /// `skipEPGStage`); der Fallback existiert nur, damit die Funktion `EPGSkipReason` und nicht
    /// `EPGSkipReason?` zurückgibt.
    private static func epgSkipReason(
        for noFeedReason: M3UEPGAddressResolution.NoFeedReason
    ) -> ImportSummary.EPGSkipReason {
        switch noFeedReason {
        case .noAddress: .noAddressInPlaylist
        case .unusableHeaderAddress: .unusableAddress
        case .customAddressMissingOnDevice: .customAddressMissingOnDevice
        }
    }

    /// Diagnosezeile ohne Adresse (ADR 0002): nur Kennung, Herkunftsstufe, Anzahl.
    private func logEPGResolve(_ outcome: M3UEPGAddressResolution.Outcome, sourceID: UUID) {
        let origin: String
        let feeds: Int
        switch outcome {
        case .feeds(let urls, let value, _):
            origin = value.storageRaw
            feeds = urls.count
        case .none:
            origin = "none"
            feeds = 0
        }
        epgDiagnosticsLogger.info(
            """
            epg-resolve sourceID=\(sourceID, privacy: .public) \
            origin=\(origin, privacy: .public) \
            feeds=\(feeds, privacy: .public)
            """
        )
    }
}
