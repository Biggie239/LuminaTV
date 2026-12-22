import Foundation
import IPTVModels

/// Die jetzige Playlist-Identität einer Quelle, wie der Zugangsspeicher sie führt. `unreadable` ist **nicht**
/// „Kopf fehlt“: Ein Rücklauf ohne bestätigte Identität darf nichts verändern.
enum PlaylistIdentity: Sendable, Equatable {
    case current(digest: String)
    case unreadable
}

/// Eingaben des M3U-EPG-Starts (alles, was die Auflösung braucht).
struct M3UEPGStartInput: Sendable {
    let customAddress: String?
    let overrideExpected: Bool
    let rawHeaderValue: String?
    let playlistURL: URL
    let playlistDigest: String
    /// Das Ticket dieses Vollimports (`EPGHeaderLedger.issueTicket`), gezogen **vor** dem Playlist-Abruf.
    let headerTicket: UInt64
}

/// Die Stellen im getorten Start, an denen ein Test einen Fehler einspeisen kann.
enum M3UEPGStartPhase: Sendable { case beforeKeychain, beforeRegistration }

/// Ausgang des getorten M3U-EPG-Starts.
enum M3UEPGStart: Sendable {
    /// Auftrag ist angemeldet; `outcome` sagt, ob Feeds abzurufen (`.feeds`) oder der Bestand zu räumen
    /// (`.none`) ist. Der Auftrag trägt den unter dem Tor entschiedenen Weg (`expectedWrite`).
    case run(order: EPGOrder, outcome: M3UEPGAddressResolution.Outcome)
    /// Eine eigene Adresse ist laut Marker gesetzt, liegt hier aber nicht vor: nichts zu tun, kein Auftrag.
    case customAddressMissing
    /// Die Tabelle erlaubt nichts: weder Kopf-Abgleich noch Kennung (C8, C9).
    case quiet
    /// Die Tabelle ließ sich nicht lesen.
    case unreadable
    /// Der Lauf ist überholt (andere Playlist, unlesbare Identität, Auftrag nicht zugelassen): nichts geändert.
    case superseded
}

/// **Gemerkte Kopf-Adressen** (B-905 PR 5a, Plan §7.1, E8 b): Der volle Import merkt sich die
/// `url-tvg`-Adresse(n) aus dem Playlist-Kopf gerätelokal; die stille Erneuerung liest sie von dort und
/// ruft nur das EPG ab, nicht die Playlist.
///
/// **Die Klasse:** Ein Kopf-Abgleich wird nur wirksam (Merken, Löschen, Auftragskennung),
/// wenn er zum aktuellen Playlist-Stand **und** zum aktuellen Auftrag gehört; jeder Fehler auf dem Weg
/// sperrt den alten Kopf für alle Leser.
extension ChannelCacheRepository {
    /// Der Speicher der Kopf-Adressen auf diesem Gerät (in der App immer `EPGHeaderAddressStore.live()`).
    nonisolated var epgHeaderAddresses: any EPGHeaderAddressStoring { epgHeaderAddressStore.withLock { $0 } }

    /// Ersetzt den Speicher der Kopf-Adressen; nur Tests rufen das, mit der Attrappe ihres Geräts.
    nonisolated func setEPGHeaderAddressStoreForTesting(_ store: any EPGHeaderAddressStoring) {
        epgHeaderAddressStore.withLock { $0 = store }
    }

    /// **Der eine getorte Einstieg des M3U-EPG-Starts**. Unter dem Quellen-Tor, in
    /// dieser Reihenfolge: Quelle lebt → Abbruch → Tabellenentscheidung §4.4 (jetzt, nicht die vor dem Tor) →
    /// aktuelle Playlist-Identität → Auflösung → Kopf-Abgleich → Auftragsanmeldung. Kopf und Kennung stammen
    /// damit aus einem Stand; ein überholter Lauf (`.superseded`) endet **ohne jede Mutation**.
    ///
    /// Jeder Fehler ab dem Kopf-Abgleich (auch vor dem Schlüsselbund) sperrt die Playlist und entwertet
    /// gebundene Aufträge (`EPGHeaderLedger.block`), bis ein Abgleich gelingt. Abbruch und Reset
    /// (`ActivityQuiesced`) laufen durch und sperren nicht. **Nur der offene Weg ruft diesen Einstieg**
    /// (Fix-Plan F5): Bei geschlossenem Freigabeschalter bleibt der Kopf-Mechanismus unberührt.
    func beginM3UEPGStage(
        sourceID: UUID, input: M3UEPGStartInput, identity: @Sendable () -> PlaylistIdentity
    ) async throws -> M3UEPGStart {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                try Task.checkCancellation()
                let path: EPGStorePolicy.ImportWrite
                do {
                    switch try programmeImportWrite(sourceID: sourceID) {
                    case .nothing: return .quiet
                    case let decided: path = decided
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let quiesced as ActivityQuiesced {
                    throw quiesced
                } catch {
                    return .unreadable
                }
                guard case .current(let now) = identity(), now == input.playlistDigest else { return .superseded }
                // Ein Abbruch während der Identitätslesung beendet den Lauf, bevor Ticket oder Kopf angefasst werden.
                try Task.checkCancellation()
                // Ein früher gestarteter Vollimport kommt nach einem später gestarteten, der schon abgeglichen
                // hat: ohne jede Mutation beenden (Fix-Plan F3, I2).
                guard EPGHeaderLedger.accept(sourceID, ticket: input.headerTicket) else { return .superseded }
                // Das Altfeld gilt nur auf dem Altweg (§5.2): nach einer Übernahme bleiben Kopf und Ableitung.
                let readsLegacyField = path == .legacyPath
                let outcome = M3UEPGAddressResolution.resolve(
                    customAddress: readsLegacyField ? input.customAddress : nil,
                    overrideExpected: readsLegacyField && input.overrideExpected,
                    rawHeaderValue: input.rawHeaderValue, playlistURL: input.playlistURL
                )
                return try reconcileAndRegister(sourceID: sourceID, input: input, outcome: outcome, path: path)
            }
        }
    }

    private func reconcileAndRegister(
        sourceID: UUID, input: M3UEPGStartInput, outcome: M3UEPGAddressResolution.Outcome,
        path: EPGStorePolicy.ImportWrite
    ) throws -> M3UEPGStart {
        do {
            try startFailureForTest?(.beforeKeychain)
            try reconcileHeaderLocked(sourceID: sourceID, input: input)
            try startFailureForTest?(.beforeRegistration)
            if case .none(.customAddressMissingOnDevice) = outcome {
                try invalidateProgrammeOrderLocked(storeID: sourceID)
                return .customAddressMissing
            }
            // Die Anmeldung trägt die aktuelle Generation: Jeder spätere Abgleich entwertet diesen Auftrag.
            // Verweigert sie (`nil`), ist die Generation bereits weiter, falls geschrieben wurde — keine Sperre.
            guard let order = try registerOrderLocked(
                storeID: sourceID, purpose: .import, at: Date(), orderGuard: orderGuardForTest ?? orderCheck,
                expectedWrite: path,
                headerGeneration: EPGHeaderLedger.snapshot(sourceID).generation
            ) else { return .superseded }
            return .run(order: order, outcome: outcome)
        } catch is CancellationError {
            throw CancellationError()
        } catch let quiesced as ActivityQuiesced {
            throw quiesced
        } catch {
            EPGHeaderLedger.block(sourceID)
            throw error
        }
    }

    /// Gleicht den gemerkten Kopf mit dem Kopf dieses Imports ab: überschreiben oder vergessen, mit Rückfall
    /// auf Löschen, Grabstein und Sperre. Unter dem Tor des Aufrufers; nur der offene Weg kommt hierher.
    private func reconcileHeaderLocked(sourceID: UUID, input: M3UEPGStartInput) throws {
        let trimmed = input.rawHeaderValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let usable = !trimmed.isEmpty && !M3UEPGAddressResolution.headerFeeds(from: trimmed).feeds.isEmpty
        let wanted = usable ? trimmed : nil
        let known = try? epgHeaderAddresses.recall(sourceID: sourceID, playlistDigest: input.playlistDigest)
        // Ein unveränderter Kopf bei freier Playlist: nichts zu schreiben, kein Auftrag wird berührt.
        if let wanted, wanted == known, !EPGHeaderLedger.snapshot(sourceID).blocked { return }
        try syncHeaderAddress(sourceID: sourceID, playlistDigest: input.playlistDigest, wanted: wanted)
    }

    /// Überschreiben bzw. Vergessen, mit Rückfall auf Löschen und Grabstein. **Die Generation steigt vor
    /// jeder Schreibung**; ein Reset (`ActivityQuiesced`) wird nie verschluckt (und sperrt nichts).
    private func syncHeaderAddress(sourceID: UUID, playlistDigest: String, wanted: String?) throws {
        let store = epgHeaderAddresses
        EPGHeaderLedger.advance(sourceID)
        do {
            if let wanted {
                try store.remember(sourceID: sourceID, playlistDigest: playlistDigest, rawValue: wanted)
            } else {
                try store.forget(sourceID: sourceID)
            }
            EPGHeaderLedger.lift(sourceID)
            return
        } catch let quiesced as ActivityQuiesced {
            throw quiesced
        } catch {
            logQuietFailure(error, "epg-header-sync")
        }
        EPGHeaderLedger.block(sourceID)
        do {
            try store.forget(sourceID: sourceID)
            return
        } catch let quiesced as ActivityQuiesced {
            throw quiesced
        } catch {
            logQuietFailure(error, "epg-header-sync-forget")
        }
        EPGHeaderLedger.block(sourceID)
        do {
            try store.remember(sourceID: sourceID, playlistDigest: playlistDigest, rawValue: "")
        } catch let quiesced as ActivityQuiesced {
            // Ein Reset im Grabstein-Zweig wird wie beim ersten Schreibversuch durchgereicht; die Sperre aus den
            // bereits eingetretenen Schlüsselbundfehlern bleibt.
            throw quiesced
        } catch {
            logQuietFailure(error, "epg-header-sync-tombstone")
        }
    }

    /// Der gemerkte Kopfwert für die stille Erneuerung. `nil` bei gesperrter Playlist, ohne gemerkten Wert (etwa eine Playlist eines anderen Geräts), bei fremdem
    /// Playlist-Abdruck und bei einem Lesefehler — die Erneuerung überspringt dann wie bisher.
    nonisolated func recalledHeaderAddress(sourceID: UUID, playlistDigest: String) -> String? {
        guard !EPGHeaderLedger.snapshot(sourceID).blocked else { return nil }
        do {
            return try epgHeaderAddresses.recall(sourceID: sourceID, playlistDigest: playlistDigest)
        } catch {
            logQuietFailure(error, "epg-header-recall")
            return nil
        }
    }

    /// Räumt die gemerkte Kopf-Adresse einer gelöschten Playlist — aus `removeAllLocked` (Fix-Plan F6).
    /// **Scheitert nie die Löschung der Playlist:** Ein Fehler (etwa ein Paket-Testbündel ohne
    /// Schlüsselbund-Zugriff) wird ohne Adresse protokolliert. Die Generation steigt vor dem Löschen; gelingt
    /// es, ist der Kopf frei, scheitert es, bleibt er gesperrt.
    func forgetHeaderAddress(sourceID: UUID) {
        EPGHeaderLedger.advance(sourceID)
        do {
            try epgHeaderAddresses.forget(sourceID: sourceID)
            EPGHeaderLedger.lift(sourceID)
        } catch {
            logQuietFailure(error, "epg-header-forget")
            EPGHeaderLedger.block(sourceID)
        }
    }

    /// **Anmelden der stillen Playlist-Erneuerung samt Wahl der Feeds — in EINEM Bereich unter dem Tor**
    /// (Muster `beginExternalProgrammeAttempt`). `select` liest Herkunft, Nutzlast und
    /// gemerkten Kopf und wählt die Feeds; nur wenn es welche liefert, wird die Kennung geschrieben. Ein
    /// Abbruch während `select` schreibt nichts: Die Kennung eines bestehenden Auftrags bleibt.
    func beginPlaylistRefreshAttempt<T: Sendable>(
        storeID: UUID, at date: Date, orderGuard: any EPGOrderGuard, expectedWrite: EPGStorePolicy.ImportWrite?,
        select: @Sendable () async throws -> PlaylistRefreshSelection<T>?
    ) async throws -> PlaylistRefreshAdmission<T> {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: storeID, on: sourceWriteGate) {
                try requireEPGOwnerRow(storeID)
                guard let selection = try await select() else { return .nothingToRefresh }
                try Task.checkCancellation()
                guard let order = try registerOrderLocked(
                    storeID: storeID, purpose: .import, at: date, orderGuard: orderGuard,
                    expectedWrite: expectedWrite, headerGeneration: selection.headerGeneration
                ) else { return .notAdmitted }
                return .admitted(order: order, selection: selection.value)
            }
        }
    }
}

/// Was die Auswahl eines stillen Laufs liefert: die Wahl selbst und — nur, wenn sie von der gemerkten
/// Kopf-Adresse abhängt (Kopf, Ableitung) — die Generation des Hauptbuchs, unter der sie getroffen wurde.
struct PlaylistRefreshSelection<Value: Sendable>: Sendable {
    let value: Value
    let headerGeneration: UInt64?
}

/// Ausgang von `beginPlaylistRefreshAttempt`.
enum PlaylistRefreshAdmission<Selection: Sendable>: Sendable {
    case nothingToRefresh
    case notAdmitted
    case admitted(order: EPGOrder, selection: Selection)
}
