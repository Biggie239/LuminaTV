import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-3b-2 (Plan §30.b C „Tab, Entfernen“, §30.o, §30.p): Das Entfernen einer Poster-Karte des Favoriten-Tabs. Hinter
// Lese-Tor und Nutzerschalter entfernt es den **Titel** (alle Fassungen), über das unveränderte `setTitleFavorite`; sonst
// wörtlich das heutige `toggle` bzw. `toggleSeries` auf dem Anker der Karte. Der einzige Schreibweg über Fassungen bleibt
// `setTitleFavorite`; die Löschmenge bestimmt dessen Repository **beim Schreiben frisch** unter seiner Prüfung, nie die Seite
// aus dem gelesenen Stand.

extension FavoritesContent {
    /// Der Eintrag im Kontextmenü einer Poster-Karte in Betriebsart (derselbe Text wie heute).
    func removeTitleButton(_ card: FavoriteGridEntry) -> some View {
        Button("Aus Favoriten entfernen", systemImage: "star.slash") { removeCard(card) }
    }

    /// Entfernt die Karte. Reihenfolge (Async-Tabelle R5, Plan F-3):
    /// 1. Keine Lesung in Betriebsart (`held == nil`): wörtlich der heutige Weg.
    /// 2. Eintrag ohne Identität, Lesung ohne Marke, Schreib-Tor zu oder Nutzerschalter aus: der heutige Weg auf dem Anker der
    ///    Karte, **ohne Vergleich** (eigener Wert).
    /// 3. Nur der Ticket-Weg beginnt mit dem Vergleich von Erfassung und Marke der Lesung gegen den Stand von jetzt: Weicht
    ///    einer ab oder ist die Marke nicht lesbar, wird nichts geschrieben und die Seite lädt neu.
    func removeCard(_ card: FavoriteGridEntry, onFailure: (@MainActor () -> Void)? = nil) {
        guard let held = titleList.held, let sourceID = activeSourceID,
              let pair = titleCards().first(where: { $0.card.id == card.id }) else { return removeToggling(card, onFailure: onFailure) }
        // Bewusst die echte Torlesung (nicht `goneGate`): Das Ticket trägt deren Generation, und die Prüfnaht des Lese-Tors
        // gilt nur der Liste.
        guard let identity = pair.entry.identity, let heldMark = held.hiddenMark,
              TitleGroupingReleaseGate.snapshot.isOpen, TitleGroupingUserSetting.isEnabled()
        else { return removeToggling(card, onFailure: onFailure) }
        // Erste Anweisung des Ticket-Wegs: die Erfassung und die Marke von jetzt, synchron gelesen.
        guard TitleListCapture.fresh(sourceID: sourceID, parentalControl: parentalControl, repair: .shared) == held.capture,
              freshHiddenMark(sourceID) == heldMark
        else { onFailure?(); return reloadAfterRemove(.stale) }
        let tickets = tickets(for: pair.entry, identity: identity, generation: held.generation, sourceID: sourceID)
        guard !tickets.isEmpty else { onFailure?(); return reloadAfterRemove(.stale) }
        let container = modelContext.container
        Task {
            var outcomes: [TitleFavoriteOutcome] = []
            for ticket in tickets {
                do {
                    outcomes.append(try await FavoriteRepository.make(modelContainer: container).setTitleFavorite(ticket))
                } catch {
                    logQuietFailure(error, "FavoritesScreen.removeTitle")
                    outcomes.append(.rejected(.deck))
                }
                // Scheitert ein Ticket, läuft das nächste nicht; gemeldet wird nie ein Teilerfolg.
                if case .rejected? = outcomes.last { break }
            }
            let done = outcomes.count == tickets.count && outcomes.allSatisfy { $0 == .applied || $0 == .unchanged }
            if done { notifyProbeRemoved(.applied) } else {
                onFailure?()
                reloadAfterRemove(.failed(outcomes))
            }
        }
    }

    // MARK: - Tickets

    /// Je Deckform des Eintrags ein Ticket (`off`): der Ursprung kommt aus `entry.origins` der Lesung — die **vorhandene** Fassung
    /// der Form (erstes gezeigtes Mitglied, sonst die erste freie, gelistete Fassung), **nie** eine entfernte Zeile (F-2). Das
    /// Ticket trägt nur Ursprung und Kennung; **welche Zeilen verschwinden, bestimmt das Repository beim Schreiben** (Mitglieder
    /// des frischen Decks samt entfernten Fassungen). Alle Tickets entstehen synchron, mit je einer eigenen Runde der Form.
    private func tickets(
        for entry: TitleFavoriteListing.Entry, identity: TitleListIdentity, generation: UUID?, sourceID: UUID
    ) -> [TitleFavoriteTicket] {
        var origins: [(TitleEntryRef, TitleFavoriteRounds)] = []
        if case .stream(let streamID)? = entry.origins[.stream] {
            origins.append((
                identity.kind == .vod ? .film(sourceID: sourceID, streamID: streamID) : .series(sourceID: sourceID, streamID: streamID),
                titleList.streamRounds
            ))
        }
        if case .series(let seriesKey, let groupTitle)? = entry.origins[.directory] {
            origins.append((
                .directory(SeriesDirectoryRef(sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey)),
                titleList.directoryRounds
            ))
        }
        let (gate, box) = (TitleGroupingReleaseGate.snapshot, parentalControl.snapshotBox)
        // P7-4: Die Epoche des Nutzerschalters gilt vom Tipp an (alle Tickets entstehen synchron vor dem ersten `await`).
        let userGeneration = TitleGroupingUserSetting.generation
        return origins.map { origin, rounds in
            TitleFavoriteTicket(
                origin: origin, titleKey: identity.titleKey, deckGeneration: generation, intent: .off,
                lockBox: box, lockRevision: box.reading.revision, gateGeneration: gate.generation,
                resetEpoch: ActivityQuiesce.current.epoch, rounds: rounds, round: rounds.begin(),
                userGeneration: userGeneration
            )
        }
    }

    // MARK: - Heutiger Weg, Neuladen

    /// Nichts geschrieben oder nicht alles geschrieben: Die Seite lädt **ausdrücklich** neu (Zähler im Ladeschlüssel).
    private func reloadAfterRemove(_ result: FavoritesRemoveResult) {
        titleList.hiddenTick += 1
        notifyProbeRemoved(result)
    }

    /// Wörtlich der heutige Weg: `toggle` bzw. `toggleSeries` auf dem Anker der Karte.
    ///
    /// **Erste Anweisung (F-3, L-36):** Eine Karte ohne eigene Favoritenzeile (ein Titel nur über entfernte Fassungen) geht nie diesen
    /// Weg: `toggle` legte dort einen neuen Favoriten an. Alle drei Abzweige aus `removeCard` landen hier; die Prüfung steht
    /// deshalb **hier**, synchron und frisch aus den Favoriten-Zeilen, nicht an den Aufrufern. Ohne eigene Zeile wird nichts
    /// geschrieben und die Seite lädt ausdrücklich neu.
    private func removeToggling(_ card: FavoriteGridEntry, onFailure: (@MainActor () -> Void)?) {
        guard hasOwnRow(card) else { onFailure?(); return reloadAfterRemove(.stale) }
        let container = modelContext.container
        let lockBox = parentalControl.snapshotBox
        switch card {
        case .channel(let channel):
            guard let sourceID = channel.sourceID else { onFailure?(); return }
            let (streamID, kind) = (channel.streamID, channel.kind)
            Task {
                do {
                    let isFavorite = try await FavoriteRepository.make(modelContainer: container).toggle(
                        channelStreamID: streamID, sourceID: sourceID, kind: kind, lockBox: lockBox
                    )
                    if isFavorite { onFailure?() }
                } catch {
                    onFailure?()
                    logQuietFailure(error, "FavoritesScreen.removeToggling")
                }
                notifyProbeRemoved(.toggled)
            }
        case .series(let series):
            guard let sourceID = series.sourceID else { onFailure?(); return }
            let (groupTitle, seriesKey) = (series.groupTitle, series.seriesKey)
            Task {
                do {
                    let isFavorite = try await FavoriteRepository.make(modelContainer: container).toggleSeries(
                        sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey, lockBox: lockBox
                    )
                    if isFavorite { onFailure?() }
                } catch {
                    onFailure?()
                    logQuietFailure(error, "FavoritesScreen.removeToggling")
                }
                notifyProbeRemoved(.toggled)
            }
        }
    }

    /// Ob die Karte eine eigene Favoritenzeile hat (Anker wie der heutige Weg: Stream-Kennung beziehungsweise Gruppe und
    /// Serienschlüssel, jeweils mit Quelle).
    private func hasOwnRow(_ card: FavoriteGridEntry) -> Bool {
        switch card {
        case .channel(let channel):
            return favorites.contains {
                $0.sourceID == channel.sourceID && $0.channelStreamID == channel.streamID && $0.seriesKey == nil
            }
        case .series(let series):
            let group = FavoriteRepository.foldedSeriesGroup(series.groupTitle)
            return favorites.contains {
                $0.sourceID == series.sourceID && $0.seriesKey == series.seriesKey
                    && FavoriteRepository.foldedSeriesGroup($0.seriesGroupTitle) == group
            }
        }
    }
}
