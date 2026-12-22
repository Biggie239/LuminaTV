import Foundation
import IPTVModels
import IPTVProviders

extension SourceImporter {
    /// Die Feeds einer stillen Erneuerung samt der Herkunft, die ihr Umschwenk festschreibt.
    struct ProgrammeRefreshFeeds: Sendable {
        let urls: [URL]
        let origin: EPGOriginUpdate
    }

    /// **Erneuert nur den Programmführer** (B-858), Katalog und „Zuletzt aktualisiert" bleiben
    /// unberührt. Nutzt dieselbe Stufe wie der volle Import, also auch dessen Umschwenk: Scheitert
    /// der Lauf oder bricht er ab, bleibt der bisherige Stand vollständig sichtbar.
    ///
    /// **Räumt nie.** Anders als `runM3UEPGStage` sieht dieser Weg den Playlist-Kopf nur aus dem
    /// Gedächtnis des Imports (B-905 PR 5a), „keine Adresse" heißt hier nur „auf diesem Gerät nicht bekannt"
    /// und darf keinen Bestand löschen.
    public func refreshProgrammes(_ source: SourceSnapshot) async throws -> ProgrammeRefreshOutcome {
        let timing = ImportTimingRecorder(sourceID: source.id, route: ImportTimingRoute(source.kind))
        do {
            try ResetGate.allowOrThrow()
            try await ensureSourceExists(source.id)
            let outcome = try await runProgrammeRefresh(source, timing: timing)
            timing.report(outcome: .ok)
            return outcome
        } catch {
            timing.report(outcome: Self.timingOutcome(for: error))
            throw error
        }
    }

    private func runProgrammeRefresh(
        _ source: SourceSnapshot, timing: ImportTimingRecorder
    ) async throws -> ProgrammeRefreshOutcome {
        // B-905 PR 5a (Fix-Plan F5), PR 5b: Der Freigabeschalter wird hier genau einmal gefragt. Geschlossen
        // gilt der Weg von `release/2.0` (§22): eine eigene Funktion, wortgleich zur Basis, ohne
        // Kopf-Mechanismus, ohne Schlüsselbund-Zugriff. Offen läuft M3U über den Kopf-Weg und Xtream/Stalker
        // über die Kopie des Basis-Körpers mit den offenen Ausgängen (E-7).
        guard cache.sourcesGateIsOpen else {
            return try await runProgrammeRefreshClosed(source, timing: timing)
        }
        guard source.kind == .m3uURL else {
            return try await runProviderProgrammeRefreshOpen(source, timing: timing)
        }
        return try await runM3UProgrammeRefreshOpen(source, timing: timing)
    }

    /// **Offener Schalter, M3U:** Wahl der Feeds (samt gemerktem Kopf) und Anmeldung unter demselben Tor.
    private func runM3UProgrammeRefreshOpen(
        _ source: SourceSnapshot, timing: ImportTimingRecorder
    ) async throws -> ProgrammeRefreshOutcome {
        // E-7: „Die Tabelle erlaubt nichts“ ist eine Entscheidung (`nothingToWrite`), „nicht lesbar“ ein Fehler.
        let path: EPGStorePolicy.ImportWrite
        switch try await epgImportDecision(sourceID: source.id) {
        case .nothing: return .nothingToWrite
        case .unreadable: return .failed
        case .write(let decided): path = decided
        }
        let admission = try await cache.beginPlaylistRefreshAttempt(
            storeID: source.id, at: Date(), orderGuard: cache.orderCheck, expectedWrite: path
        ) { [self] in
            try await m3uProgrammeRefreshSelection(for: source, path: path)
        }
        switch admission {
        case .nothingToRefresh: return .unavailable
        case .notAdmitted: return .superseded
        case .admitted(let order, let feeds):
            try Task.checkCancellation()
            let result = try await runEPGStage(
                from: feeds.urls, sourceID: source.id, timing: timing, onEvent: nil, epgOrigin: feeds.origin,
                expectedWrite: path, admittedOrder: order
            )
            return Self.openOutcome(of: result)
        }
    }

    /// **Offener Schalter, Xtream und Stalker:** der Körper des Basis-Wegs (`runProgrammeRefreshClosed`) mit den
    /// offenen Ausgängen aus E-7. Die Wahl der Feeds ist dieselbe Funktion wie dort (unverändert).
    private func runProviderProgrammeRefreshOpen(
        _ source: SourceSnapshot, timing: ImportTimingRecorder
    ) async throws -> ProgrammeRefreshOutcome {
        let path: EPGStorePolicy.ImportWrite
        switch try await epgImportDecision(sourceID: source.id) {
        case .nothing: return .nothingToWrite
        case .unreadable: return .failed
        case .write(let decided): path = decided
        }
        guard let feeds = try await programmeRefreshFeedsClosed(for: source, path: path) else { return .unavailable }
        try Task.checkCancellation()
        let result = try await runEPGStage(
            from: feeds.urls, sourceID: source.id, timing: timing, onEvent: nil, epgOrigin: feeds.origin,
            expectedWrite: path
        )
        return Self.openOutcome(of: result)
    }

    /// Das Ergebnis der EPG-Stufe in den Ausgang der offenen Wege: überholt (Anmeldung nicht zugelassen,
    /// Auftrag vor dem Umschwenk ungültig) ist `superseded`, jedes andere Scheitern `failed`.
    private static func openOutcome(of result: EPGStageResult) -> ProgrammeRefreshOutcome {
        if result.superseded { return .superseded }
        return result.failed ? .failed : .refreshed(programmeCount: result.programmeCount)
    }

    /// **Die Wahl der stillen Erneuerung** (Fix-Plan F4), unter dem Tor der Anmeldung. Reihenfolge wie beim
    /// Import: brauchbare eigene Adresse (ungebunden) → „erwartet, fehlt hier“ (nichts) → gemerkter Kopf
    /// (gebunden an die Generation) → Ableitung (gebunden). Ein fehlender Kopf bei Herkunft `header` sperrt
    /// nur die Ableitung, nie die eigene Adresse. Sie gilt nur für **diese** Playlist-Adresse (Abdruck) und
    /// nur nach bestätigtem Abgleich.
    private func m3uProgrammeRefreshSelection(
        for source: SourceSnapshot, path: EPGStorePolicy.ImportWrite
    ) async throws -> PlaylistRefreshSelection<ProgrammeRefreshFeeds>? {
        let state = try await cache.programmeRefreshState(sourceID: source.id)
        guard let (payload, playlistURL) = try? loadM3UAccess(source) else { return nil }
        let generation = EPGHeaderLedger.snapshot(source.id).generation
        let rememberedHeader = cache.recalledHeaderAddress(
            sourceID: source.id, playlistDigest: ImportMapping.stableDigest(playlistURL.absoluteString)
        )
        // Das Altfeld gilt nur auf dem Altweg (Plan §5.2): nach einer Übernahme bleibt die Ableitung.
        let readsLegacyField = path == .legacyPath
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: readsLegacyField ? payload.epgOverrideURL : nil,
            overrideExpected: readsLegacyField && source.epgOverrideSetAt != nil,
            rawHeaderValue: rememberedHeader,
            playlistURL: playlistURL
        )
        guard case .feeds(let urls, let origin, _) = outcome else { return nil }
        let storedFromHeader = state.originRaw == M3UEPGAddressResolution.Origin.playlistHeader.storageRaw
        if origin == .derived, storedFromHeader { return nil }
        return PlaylistRefreshSelection(
            value: ProgrammeRefreshFeeds(urls: urls, origin: .set(origin.storageRaw)),
            headerGeneration: origin == .custom ? nil : generation
        )
    }

    // MARK: - Weg von release/2.0 (Schalter geschlossen, Xtream)

    private func runProgrammeRefreshClosed(
        _ source: SourceSnapshot, timing: ImportTimingRecorder
    ) async throws -> ProgrammeRefreshOutcome {
        // B-905 PR 4, Plan §4.4 (C9): Erlaubt die Tabelle nichts, wird weder geladen noch geräumt. Das
        // Ergebnis bleibt `.failed` wie in PR 2 — die Erneuerung läuft ohne Oberfläche, es gibt keinen
        // Hinweis, der davon abhinge.
        guard case .write(let path) = try await epgImportDecision(sourceID: source.id) else { return .failed }
        guard let feeds = try await programmeRefreshFeedsClosed(for: source, path: path) else { return .unavailable }
        try Task.checkCancellation()
        let result = try await runEPGStage(
            from: feeds.urls, sourceID: source.id, timing: timing, onEvent: nil, epgOrigin: feeds.origin,
            expectedWrite: path
        )
        return result.failed ? .failed : .refreshed(programmeCount: result.programmeCount)
    }

    private func programmeRefreshFeedsClosed(
        for source: SourceSnapshot, path: EPGStorePolicy.ImportWrite
    ) async throws -> ProgrammeRefreshFeeds? {
        switch source.kind {
        case .xtream:
            let client = try? ProviderAccess.xtreamClient(source: source, store: store, transport: transport)
            guard let url = try? client?.xmltvURL() else { return nil }
            return ProgrammeRefreshFeeds(urls: [url], origin: .unchanged)
        case .m3uURL:
            return try await m3uProgrammeRefreshFeedsClosed(for: source, path: path)
        case .stalker:
            return nil
        }
    }

    /// Eine Adresse aus dem Playlist-Kopf ist nur über den Abruf der ganzen Playlist zu haben. Das
    /// wäre der Katalog-Import, den dieser Weg gerade vermeidet, deshalb ändert sich dort nichts.
    private func m3uProgrammeRefreshFeedsClosed(
        for source: SourceSnapshot, path: EPGStorePolicy.ImportWrite
    ) async throws -> ProgrammeRefreshFeeds? {
        let state = try await cache.programmeRefreshState(sourceID: source.id)
        guard state.originRaw != M3UEPGAddressResolution.Origin.playlistHeader.storageRaw,
              let (payload, playlistURL) = try? loadM3UAccess(source) else { return nil }
        // Das Altfeld gilt nur auf dem Altweg (Plan §5.2): nach einer Übernahme bleibt die Ableitung.
        let readsLegacyField = path == .legacyPath
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: readsLegacyField ? payload.epgOverrideURL : nil,
            overrideExpected: readsLegacyField && source.epgOverrideSetAt != nil,
            rawHeaderValue: nil,
            playlistURL: playlistURL
        )
        guard case .feeds(let urls, let origin, _) = outcome else { return nil }
        return ProgrammeRefreshFeeds(urls: urls, origin: .set(origin.storageRaw))
    }
}
