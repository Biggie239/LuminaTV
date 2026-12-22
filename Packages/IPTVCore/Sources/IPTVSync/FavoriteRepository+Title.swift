import Foundation
import SwiftData
import IPTVModels

/// **Der Titel-Favorit eines Films oder einer Serie** (B-908 P5b-2a, Plan §29.17.3 und §29.21.6; Serien seit P5b-3a,
/// §29.23.3 A): eine **Mengenoperation mit Absicht**, kein Umschalten. `on` legt ohne Mitgliedszeile eine neue Zeile mit
/// dem Ursprung als Anker an und füllt ihre Kennung über den Trichter (`SyncedTitleFields`); `off` löscht alle Duplikate
/// aller Mitgliedszeilen. **Eine bestehende Favoritenzeile wird nie geändert.** Öffentlich seit P5b-2b.
///
/// **Drei Ankerformen, ein Ablauf:** Film (Art `.vod`) und Xtream-Serie (Art `.series`) tragen einen Stream-Anker, die
/// M3U-Serie einen Verzeichnis-Anker (`seriesKey` und Gruppe, Stream-Kennung leer, dieselbe Form wie `toggleSeries`). Art
/// und Form kommen aus dem Ursprung des Tickets; das Deck wird je Form in derselben `LockedRead`-Klammer gelesen
/// (Schritt 5), die Mitglieder bestimmt allein `TitleFavoriteMembership` (Schritt 6). Das Repository vergleicht nie
/// selbst eine Kennung, Gruppe oder einen Anker.
///
/// **Ablauf im Nutzerdatentor, hinter dem Tor-`await`, synchron** (Schreiberregeln aus #867, Typkopf von
/// `ContentLockSnapshotBox`):
/// 1. Reset-Epoche gleich (früher Ausstieg).
/// 2. `TitleTarget.make` mit dem Schalter von jetzt, dazu **eine** Lesung des Schreib-Öffners: offen, Generation gleich.
/// 3. Die Runde ist die jüngste (früher Ausstieg, **nicht verbindlich**).
/// 4. `reading` der Kiste: Zähler gleich. „Alles gesperrt“ lehnt ab.
/// 5. Das Deck in der `LockedRead`-Klammer mit dem Stand aus 4: gleiche Kennung, gleicher Marker, Ursprung frei. **In derselben
///    Klammer** (und nur ohne greifende Sperre, bei offenem Lese-Tor) die entfernten Anker (`TitleFavoriteGoneRead`, P6-7a):
///    Favoritenzeilen auf Ankern ohne Katalogzeile, die die Kennung des Titels tragen.
/// 6. Favoritenzeilen frisch lesen (je Form: Stream-Anker des Decks und der entfernten Anker oder Verzeichniszeilen der Quelle);
///    Mitglieder über die **eine** Regel `TitleFavoriteMembership`.
/// 7. Nur `on` ohne Mitglied: `requireSourceExists`. Die Lesung liegt **vor** dem Abschnitt; die Quellenlöschung hält
///    dasselbe Tor.
/// 8. `ActivityQuiesce.performGuardedWrite(sinceEpoch:)` **außen**, `performOrderedMutation(at:)` **innen**. Beide nehmen
///    an oder lehnen ab; keine wartet.
/// 9. Im Abschnitt, erste Anweisung: **`rounds.accept`** (der verbindliche Annahmepunkt, B3). Dann die Gate-Generation
///    erneut, Ändern, `fill` nur an der neuen Zeile, **ein** `saveUnlessResetting`.
///
/// **Der Abschnitt** enthält nur Annehmen, Gate-Generation, Ändern und das eine Speichern: keine Lesung aus dem
/// Speicher, kein Warten, kein Rückruf in den Hauptakteur, kein `store`. Zwischen Schritt 1 und dem Speichern steht
/// kein `await`; das Repository entsteht je Tipp neu, sein Kontext liest Favoritenzeilen zum ersten Mal in Schritt 6.
/// Ordnung gibt es nur über Zähler, Generation, Epoche und Runde, nie über die Uhr.
///
/// **Reset (B4, D-20):** Reset-Sperre außen, Kiste innen. Beginnt der Reset nach der Annahme, gibt es zwei Ausgänge:
/// Entweder ist gespeichert, bevor `engage` zurückkehrt, und die Löschläufe nehmen die Zeile mit; oder
/// `saveUnlessResetting` lehnt ab und rollt zurück. Nach dem Reset bleibt keine Zeile dieses Tipps. Scheitert ein Reset,
/// bleibt die Sperre auf `.resetIncomplete`, und kein weiterer Schreibvorgang kommt durch.
/// Die Lesungen des Titel-Favoriten, die die Zählnaht meldet (nur Tests).
enum TitleFavoriteRead: Sendable, Equatable { case deckAttempt, favoriteRows, sourceExists }

extension FavoriteRepository {
    /// Prüfnähte (nur Tests, Muster `WatchProgressRepository.TitleStampProbe`): Produktionscode bindet sie nie.
    struct TitleFavoriteProbe: Sendable {
        /// Ersetzt die Lesung des Generationsmarkers der Klammer.
        var generationReader: ChannelFetch.GenerationReader?
        /// Vor dem Tor (noch vor dem ersten `await`).
        var beforeGate: (@Sendable () -> Void)?
        /// Nach der Rundenprüfung (Schritt 3).
        var afterRoundCheck: (@Sendable () -> Void)?
        /// Nach der Deck-Lesung (Schritt 5).
        var afterDeck: (@Sendable () -> Void)?
        /// Nach der Mitgliederlesung (Schritt 6).
        var afterMembers: (@Sendable () -> Void)?
        /// Im angemeldeten Abschnitt, unmittelbar nach der Annahme.
        var afterAccept: (@Sendable () -> Void)?
        /// Zählnaht: jede **eigene** Lesung aus dem Speicher dieses Wegs (Favoritenzeilen, Quellenprüfung) und je Versuch
        /// der Deck-Klammer. Im Abschnitt darf nichts mehr zählen.
        var read: (@Sendable (TitleFavoriteRead) -> Void)?

        @TaskLocal static var current: TitleFavoriteProbe?
    }

    @discardableResult
    public func setTitleFavorite(_ ticket: TitleFavoriteTicket) async throws -> TitleFavoriteOutcome {
        TitleFavoriteProbe.current?.beforeGate?()
        return try await SourceWriteGate.withExclusiveAccess(sourceID: ticket.sourceID, on: .syncedUserData) {
            try setTitleFavoriteLocked(ticket)
        }
    }

    private func setTitleFavoriteLocked(_ ticket: TitleFavoriteTicket) throws -> TitleFavoriteOutcome {
        let probe = TitleFavoriteProbe.current
        // 1. Reset-Epoche (früh, nicht verbindlich: verbindlich ist die Anmeldung in Schritt 8).
        guard ActivityQuiesce.current.epoch == ticket.resetEpoch else { return .rejected(.reset) }
        // 2. Ziel (Build-Gate, Schalter, Kennung, Art) und eine Lesung des Öffners.
        guard TitleTarget.make(
            sourceID: ticket.sourceID, kind: ticket.origin.kind, titleKey: ticket.titleKey, userEnabled: TitleGroupingUserSetting.isEnabled()
        ) != nil else { return .rejected(.gate) }
        let gate = TitleGroupingReleaseGate.snapshot
        guard gate.isOpen, gate.generation == ticket.gateGeneration else { return .rejected(.gate) }
        // 3. Runde (früh).
        guard ticket.rounds.isCurrent(ticket.round) else { return .rejected(.round) }
        probe?.afterRoundCheck?()
        // 4. Kiste: Zähler gleich, „alles gesperrt“ lehnt ab.
        let reading = ticket.lockBox.reading
        guard reading.revision == ticket.lockRevision else { return .rejected(.lockChanged) }
        if case .lockEverything = reading.snapshot { return .rejected(.lockEverything) }
        // 5. Deck in der Klammer mit dem Stand aus 4 (ein ungültiger Ursprung liefert vor jeder Lesung keines).
        guard let (deck, gone) = try readDeck(ticket, locks: reading.snapshot, probe: probe),
              deck.titleKey == ticket.titleKey, deck.generation == ticket.deckGeneration, deck.contains(ticket.origin)
        else { return .rejected(.deck) }
        probe?.afterDeck?()
        // 6. Favoritenzeilen frisch lesen, Mitglieder über die gemeinsame Regel (mit den entfernten Ankern derselben Klammer).
        let members = TitleFavoriteMembership.members(
            rows: try favoriteRows(deck: deck, gone: gone, probe: probe), deck: deck, gone: gone
        )
        probe?.afterMembers?()
        switch ticket.intent {
        case .on where !members.isEmpty, .off where members.isEmpty:
            return .unchanged
        case .on:
            // 7. Die Lesung liegt vor dem Abschnitt (`requireSourceExists` wirft `sourceRemoved`).
            probe?.read?(.sourceExists)
            try requireSourceExists(ticket.sourceID, in: modelContext)
        case .off:
            break
        }
        return try writeTitleFavorite(ticket, members: members, probe: probe)
    }

    /// Das Deck des Ursprungs in der `LockedRead`-Klammer, in der Form seiner Seite, **mit den entfernten Ankern derselben
    /// Klammer**; `nil`, wenn es kein Deck gibt. Unter greifender Sperre und bei geschlossenem Lese-Tor sind die entfernten
    /// Anker `.none` (E30 a: der Stern einer entfernten Fassung bleibt dann liegen, die Lesung unterbleibt).
    private func readDeck(
        _ ticket: TitleFavoriteTicket, locks: ContentLockSnapshot, probe: TitleFavoriteProbe?
    ) throws -> (deck: TitleFavoriteDeck, gone: TitleFavoriteGone)? {
        guard Self.hasValidAnchor(ticket.origin) else { return nil }
        let (sourceID, kind) = (ticket.sourceID, ticket.origin.kind)
        let read = LockedRead(sourceID: sourceID, kind: kind, locks: locks, generationReader: probe?.generationReader)
        return try read.run(in: modelContext) { generation, filter -> (TitleFavoriteDeck, TitleFavoriteGone)? in
            probe?.read?(.deckAttempt)
            let found: TitleFavoriteDeck?
            switch ticket.origin {
            case .film, .series:
                let hidden = try ChannelCacheRepository.hiddenKeys(sourceID: sourceID, kind: kind, context: modelContext)
                found = try ChannelCacheRepository.readDeck(
                    entry: ticket.origin, in: .init(generation: generation, filter: filter, hiddenKeys: hidden),
                    probe: .init(), context: modelContext
                ).deck.map(TitleFavoriteDeck.stream)
            case .directory(let entry):
                let hidden = try ChannelCacheRepository.hiddenSeriesKeys(sourceID: sourceID, context: modelContext)
                found = try ChannelCacheRepository.readDirectoryDeck(
                    entry: entry, titleKey: ticket.titleKey, in: .init(generation: generation, filter: filter, hiddenKeys: hidden),
                    probe: .init(), context: modelContext
                ).deck.map(TitleFavoriteDeck.directory)
            }
            guard let deck = found else { return nil }
            guard TitleGroupingReadGate.isOpen, !locks.isEnforcing else { return (deck, .none) }
            let scope = ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
            return (deck, try TitleFavoriteGoneRead.read(deck: deck, scope: scope, in: modelContext))
        }
    }

    /// Ob der Ursprung einen Anker trägt, den die Mitgliedsregel je wieder als Mitglied wertet: eine nicht leere
    /// Stream-Kennung (Film, Xtream-Serie) oder ein nicht leerer Serienschlüssel (M3U-Serie). Ein leerer Anker käme sonst
    /// durch den Deck-Abgleich (leer = leer), würde angelegt, aber nie als Mitglied erkannt (`TitleFavoriteMembership`).
    /// Gilt für `on` und `off`; eine Fehlform schreibt und löscht nichts.
    private static func hasValidAnchor(_ origin: TitleEntryRef) -> Bool {
        switch origin {
        case .film(_, let streamID), .series(_, let streamID): !streamID.isEmpty
        case .directory(let ref): !ref.seriesKey.isEmpty
        }
    }

    /// Die Kandidaten: Favoritenzeilen der Quelle und Art. Stream-Form: auf den Ankern des Decks (höchstens `versionCap`) und,
    /// wenn die entfernten Anker zu diesem Deck gehören, auf diesen. Verzeichnis-Form: alle Zeilen mit Serienschlüssel (durch
    /// die M3U-Serienfavoriten der Quelle begrenzt, die entfernten Anker sind darin enthalten); den Gruppenvergleich macht
    /// allein die Regel.
    private func favoriteRows(deck: TitleFavoriteDeck, gone: TitleFavoriteGone, probe: TitleFavoriteProbe?) throws -> [FavoriteChannel] {
        probe?.read?(.favoriteRows)
        let sourceID = deck.sourceID
        let kindRaw = deck.kind.rawValue
        switch deck {
        case .stream(let stream):
            let anchors = stream.versions.map(\.streamID) + (gone.applies(to: deck) ? Array(gone.streams) : [])
            return try modelContext.fetch(FetchDescriptor<FavoriteChannel>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && anchors.contains($0.channelStreamID)
                }
            ))
        case .directory:
            return try modelContext.fetch(FetchDescriptor<FavoriteChannel>(
                predicate: #Predicate {
                    $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.seriesKey != nil
                }
            ))
        }
    }

    /// Die neue Zeile eines `on` in der Ankerform ihres Ursprungs. Nur der Initialisierer weist die Ankerfelder zu.
    private static func titleFavoriteRow(for origin: TitleEntryRef) -> FavoriteChannel {
        switch origin {
        case .film(let sourceID, let streamID), .series(let sourceID, let streamID):
            FavoriteChannel(channelStreamID: streamID, sourceID: sourceID, kind: origin.kind)
        case .directory(let entry):
            FavoriteChannel(
                channelStreamID: "", sourceID: entry.sourceID, kind: .series,
                seriesKey: entry.seriesKey, seriesGroupTitle: entry.groupTitle
            )
        }
    }

    /// Schritte 8 und 9. Der Abschnitt steht zwischen den Markierungen; der Quelltext-Test hält ihn frei von Lesung,
    /// Warten und Rückrufen.
    private func writeTitleFavorite(
        _ ticket: TitleFavoriteTicket, members: [FavoriteChannel], probe: TitleFavoriteProbe?
    ) throws -> TitleFavoriteOutcome {
        var outcome: TitleFavoriteOutcome?
        let guarded = try ActivityQuiesce.current.performGuardedWrite(sinceEpoch: ticket.resetEpoch) {
            try ticket.lockBox.performOrderedMutation(at: ticket.lockRevision) {
                // BEGIN-ABSCHNITT
                guard ticket.rounds.accept(ticket.round) else { outcome = .rejected(.round); return }
                probe?.afterAccept?()
                let gate = TitleGroupingReleaseGate.snapshot
                guard gate.isOpen, gate.generation == ticket.gateGeneration else { outcome = .rejected(.gate); return }
                // P7-4: Der Nutzerschalter gilt an der Schreibstelle, mit seiner Wechsel-Epoche (nicht erst beim späten Neuzeichnen).
                guard TitleGroupingUserSetting.isEnabled(), TitleGroupingUserSetting.generation == ticket.userGeneration else {
                    outcome = .rejected(.gate); return
                }
                do {
                    switch ticket.intent {
                    case .on:
                        let row = Self.titleFavoriteRow(for: ticket.origin)
                        modelContext.insert(row)
                        SyncedTitleFields.fill(row, titleKey: ticket.titleKey)
                    case .off:
                        for member in members { modelContext.delete(member) }
                    }
                    try modelContext.saveUnlessResetting()
                    outcome = .applied
                } catch is ActivityQuiesced {
                    outcome = .rejected(.reset)
                }
                // END-ABSCHNITT
            }
        }
        if let outcome { return outcome }
        return .rejected(guarded ? .lockChanged : .reset)
    }
}
