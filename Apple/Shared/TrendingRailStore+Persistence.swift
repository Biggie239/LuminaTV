import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData

// B-826 — Der Beliebt-Abgleich über den Neustart: Datei lesen, Katalog-Scan als Rückfall, schreiben,
// und die Ruhigstellung bei App-Reset und gelöschter Quelle. Muster `CatalogHeroStore+Persistence`.

/// Die dauerhaften Zutaten des Dateischlüssels beider Arten samt der Frage, ob eine Datei überhaupt
/// gelten darf.
struct TrendingDurableParts: Equatable {
    let vodGeneration: UUID?
    let seriesGeneration: UUID?
    let seriesDerivationVersion: Int
    /// `false`, wenn die Lesung scheiterte (`nil` hieße sonst „nie umgeschaltet") oder die
    /// Serien-Nachpflege noch aussteht: Sie ändert Serien-Schlüssel unter derselben Generation, eine
    /// Datei wäre währenddessen weder lesens- noch schreibenswert. Das Memo der Sitzung bleibt
    /// davon unberührt.
    let canPersist: Bool
    let sourceExists: Bool

    /// Der Dateischlüssel — `nil`, wenn nichts gelesen oder geschrieben werden darf: Nachpflege
    /// ausstehend, Lesung gescheitert oder die Quelle gibt es nicht (mehr).
    func matchKey(sourceID: UUID, listFetchedAt: Date) -> TrendingMatchKey? {
        guard canPersist, sourceExists else { return nil }
        return TrendingMatchKey(
            sourceID: sourceID, vodGeneration: vodGeneration, seriesGeneration: seriesGeneration,
            seriesDerivationVersion: seriesDerivationVersion, listFetchedAt: listFetchedAt
        )
    }
}

extension TrendingRailStore {
    /// **Ein Abgleich für (Quelle, Katalogstand, Liste).** Reihenfolge: dauerhaften Stand lesen →
    /// passende Datei wiederherstellen → sonst scannen → Nachbedingung prüfen → merken → schreiben.
    ///
    /// **Fehlschlag = nichts veröffentlicht** (E4): Wirft der Scan oder wird er abgebrochen, gibt es
    /// weder Memo noch `revision` noch Datei — ein leeres Ergebnis wäre von „keine Treffer" nicht zu
    /// unterscheiden und stünde sonst eine Woche lang falsch in der Datei. Der nächste
    /// `railRebuildTaskID`-Tick versucht es erneut.
    ///
    /// **Die Nachbedingung vor dem Schreiben:** gleicher dauerhafter Stand wie am Start, Quelle lebt
    /// (beides über `matchKey`), Epoche unverändert, Reset-Sperre offen und dieselbe Liste. Das Memo
    /// entsteht schon ohne die dauerhaften Bedingungen unter seinem alten Schlüssel — dort ist es
    /// harmlos; eine gelöschte Quelle räumt `reconcile`.
    func resolve(list: TrendingWeekSnapshot, key: MemoKey) async {
        let sourceID = key.sourceID
        let startEpoch = epoch
        guard isCurrent(startEpoch) else { return }
        let ticket = await matchStore.currentTicket()
        // Auch nach dem Hop zum Datei-Actor: Das Tor kann dort zugefallen sein.
        guard isCurrent(startEpoch) else { return }
        guard let before = await durableParts(sourceID: sourceID, startEpoch: startEpoch),
              isCurrent(startEpoch)
        else { return }
        let matchKey = before.matchKey(sourceID: sourceID, listFetchedAt: list.fetchedAt)

        if let matchKey, let restored = await restoreStored(matchKey, startEpoch: startEpoch) {
            guard isCurrent(startEpoch) else { return }
            publish(restored, for: key)
            Log.trendingMatches.info("trending-matches-restored")
            return
        }
        guard isCurrent(startEpoch) else { return }

        let scanned: Matches
        do {
            scanned = try await resolveCatalog(container, list, sourceID)
        } catch {
            Log.trendingMatches.info(
                "trending-matches-scan-failed movies=\(list.movies.count, privacy: .public) series=\(list.series.count, privacy: .public)"
            )
            return
        }
        guard isCurrent(startEpoch) else { return }
        guard let after = await durableParts(sourceID: sourceID, startEpoch: startEpoch),
              isCurrent(startEpoch)
        else { return }
        publish(scanned, for: key)

        guard let matchKey, after == before, cachedSnapshot?.fetchedAt == list.fetchedAt,
              isCurrent(startEpoch)
        else { return }
        await persist(scanned, list: list, key: matchKey, ticket: ticket)
    }

    /// Veröffentlicht ein fertiges Ergebnis: Memo plus `revision`.
    private func publish(_ matches: Matches, for key: MemoKey) {
        store(matches, for: key)
        revision += 1
    }

    /// Wiederherstellung aus der Datei — nur bei exakt gleichem Schlüssel. `nil` heißt „scannen":
    /// keine Datei, anderer Schlüssel, abweichende Generation beim Wiederaufbau oder ein Lesefehler
    /// (etwa ein Import mitten im Lesen).
    ///
    /// **Das Lese-Tor wird nach der Dateilesung erneut geprüft**: Wird das Opt-in
    /// ausgeschaltet, während die Datei gelesen wird, beginnt die Katalog-Lesung gar nicht erst.
    private func restoreStored(_ matchKey: TrendingMatchKey, startEpoch: Int) async -> Matches? {
        guard let file = await readStored(matchStore, matchKey.sourceID), file.key == matchKey,
              isCurrent(startEpoch),
              let rehydrated = try? await TrendingMatchRehydrator.rehydrate(
                  file.record, sourceID: matchKey.sourceID, movieGeneration: matchKey.vodGeneration,
                  seriesGeneration: matchKey.seriesGeneration, modelContainer: container
              )
        else { return nil }
        return Matches(movies: rehydrated.movies, series: rehydrated.series)
    }

    /// Schreibt den Datensatz in der Rangfolge der Liste. Ticket, Reset-Sperre oder Schreibfehler
    /// kosten nur den Neustart-Cache und werden nur protokolliert.
    private func persist(
        _ matches: Matches, list: TrendingWeekSnapshot, key: TrendingMatchKey,
        ticket: TrendingMatchWriteTicket
    ) async {
        let record = TrendingMatchRecord(
            resolvedMovies: list.movies.map { ($0.id, matches.movies[$0.id] ?? .miss) },
            resolvedSeries: list.series.map { ($0.id, matches.series[$0.id] ?? .miss) }
        )
        do {
            try await matchStore.write(record: record, key: key, ticket: ticket)
        } catch {
            Log.trendingMatches.info("trending-matches-not-persisted")
        }
    }

    /// Der Katalog-Scan: genau EIN Aufruf je Art — das Paket schaut dafür selbst nur einmal je
    /// (Quelle, Art, Generation) in den Katalog (Befund B des Plans). Wirft einer der beiden Aufrufe,
    /// wirft die Funktion (E4: ganz oder gar nicht).
    nonisolated static func scanCatalog(
        container: ModelContainer, list: TrendingWeekSnapshot, sourceID: UUID
    ) async throws -> Matches {
        let resolver = TrendingCatalogResolver(modelContainer: container)
        var built = Matches()
        if !list.movies.isEmpty {
            let results = try await resolver.resolveMovies(entries: list.movies, sourceID: sourceID)
            for (movie, result) in zip(list.movies, results) { built.movies[movie.id] = result }
        }
        if !list.series.isEmpty {
            let results = try await resolver.resolveSeries(entries: list.series, sourceID: sourceID)
            for (series, result) in zip(list.series, results) { built.series[series.id] = result }
        }
        return built
    }

    /// Der Produktionsweg der Dateilesung (`readStored`).
    nonisolated static func storedMatchFile(
        _ store: TrendingMatchFileStore, _ sourceID: UUID
    ) async -> TrendingMatchFile? {
        await store.stored(sourceID: sourceID)
    }

    /// **Die eine Gültigkeitsprüfung des Startkontexts:** Epoche unverändert, Reset-Sperre offen
    /// und das Lese-Tor (Opt-in) weiterhin offen. Das Tor wird bei jeder Fortsetzung neu gefragt:
    /// Wer das Opt-in während eines Abgleichs ausschaltet, bekommt nach dem Warten weder Lesung noch
    /// Veröffentlichung (ADR 0007 Punkt 4). Dateien bleiben liegen.
    func isCurrent(_ startEpoch: Int) -> Bool {
        epoch == startEpoch && ResetGate.refuse() == nil && isReadAllowed()
    }

    /// Der dauerhafte Katalog-Stand beider Arten, abseits des Hauptakteurs gelesen. Scheitert eine
    /// Lesung, darf nichts gelesen oder geschrieben werden (`canPersist == false`), die Quelle gilt
    /// aber weiter als vorhanden — im Zweifel kein Grund, die Reihen zu verweigern.
    ///
    /// **`nil` heißt: Der Startkontext ist entwertet** (Epoche, Reset-Sperre oder Lese-Tor) — geprüft
    /// vor der Film- und nach deren Warten vor der Serien-Lesung. Der Aufrufer bricht dann ab.
    func durableParts(sourceID: UUID, startEpoch: Int) async -> TrendingDurableParts? {
        guard isCurrent(startEpoch) else { return nil }
        do {
            let vod = try await readDurableState(container, sourceID, .vod)
            guard isCurrent(startEpoch) else { return nil }
            let series = try await readDurableState(container, sourceID, .series)
            return TrendingDurableParts(
                vodGeneration: vod.generation, seriesGeneration: series.generation,
                seriesDerivationVersion: series.derivationVersion,
                canPersist: series.derivationIsCurrent,
                sourceExists: vod.sourceExists && series.sourceExists
            )
        } catch {
            return TrendingDurableParts(
                vodGeneration: nil, seriesGeneration: nil, seriesDerivationVersion: 0,
                canPersist: false, sourceExists: true
            )
        }
    }

    /// **Abgleich mit der Quellenliste** — dieselbe Naht wie beim Kopf (`AppRootView`,
    /// `.task(id: allSources…)`). Kandidaten: Quellen mit laufendem Abgleich, Memo-Eintrag oder
    /// Datei; erst danach wird die lebende Menge gelesen (`LiveSourceIDsReader`), und nur
    /// Kandidaten, die dort fehlen, werden geräumt. Ein Lesefehler heißt nicht „keine Quellen":
    /// Dann geschieht nichts. Entwertet (Epoche, Tickets) wird genau dann, wenn Totes gefunden
    /// wurde.
    func reconcile(
        readLiveSources: (ModelContainer) async throws -> Set<UUID> = {
            try await LiveSourceIDsReader.read(modelContainer: $0)
        }
    ) async {
        // Nur der jüngste Abgleich wirkt (B-985): Ein älterer, der seine Quellen vor einem jüngeren las, ändert nach dem Lesen nichts.
        // Ein schon abgebrochener oder überholter Lauf zieht keine Nummer und verdrängt so keinen gültigen Abgleich.
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        reconcileSequence &+= 1
        let sequence = reconcileSequence
        var candidates = Set(warmTask.keys.map(\.sourceID))
        candidates.formUnion(memo.keys.map(\.sourceID))
        candidates.formUnion(await matchStore.sourceIDsOnDisk())
        let live: Set<UUID>
        do {
            live = try await readLiveSources(container)
        } catch {
            Log.trendingMatches.info("trending-matches-reconcile-skipped")
            return
        }
        let dead = candidates.subtracting(live)
        guard !dead.isEmpty, sequence == reconcileSequence, !Task.isCancelled, RestartingTaskRun.isCurrentRun else { return }
        epoch &+= 1
        for key in warmTask.keys where dead.contains(key.sourceID) {
            warmTask[key]?.cancel()
            warmTask[key] = nil
        }
        memo = memo.filter { !dead.contains($0.key.sourceID) }
        memoOrder.removeAll { dead.contains($0.sourceID) }
        await matchStore.reconcile(removing: dead, invalidateTickets: true, confirmingDead: { [container] dead in
            // Gegenprüfung im Dateispeicher: eine inzwischen wieder lebende Quelle behält ihre Dateien.
            guard let live = try? LiveSourceIDsReader.readNow(modelContainer: container) else { return [] }
            return dead.subtracting(live)
        })
    }
}

/// **Ruhigstellung beim App-Reset** — dieselbe Schnittstelle wie `CatalogHeroStore`. Die
/// Schreibsperre selbst liegt im Dateispeicher (`ResetGate`); hier geht es um laufende Abgleiche.
extension TrendingRailStore {
    /// Der Speicher, den `AppResetController.makeParticipants` ruhigstellt. Von `AppBootstrapView`
    /// gesetzt; schwach, weil der Besitzer die Ansicht ist.
    static weak var registered: TrendingRailStore?

    /// Bricht laufende Abgleiche ab, leert das Memo, zählt die Epoche hoch und macht alle
    /// Schreib-Tickets ungültig: Ein Abgleich, der vor dem Reset begann, merkt nichts mehr (Epoche)
    /// und schreibt nichts mehr (Ticket) — auch dann nicht, wenn sein Auftrag den Datei-Actor erst
    /// nach der Freigabe erreicht. Das Ungültigmachen ist zugleich die Barriere: Ein Schreiben, das
    /// schon läuft, ist fertig, bevor diese Methode zurückkehrt.
    func cancelInFlightWork() async {
        // Zuerst der Lader (eigener, unstrukturierter Task, sonst liefe er weiter); ein Abruf, der in
        // diesem Fenster beginnt, trägt noch die alte Epoche und wird unten entwertet.
        await loader.cancelInFlight()
        epoch &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        refreshRun &+= 1
        for task in warmTask.values { task.cancel() }
        warmTask.removeAll()
        memo.removeAll()
        memoOrder.removeAll()
        await matchStore.invalidateTickets()
        await fileStore.invalidateTickets()
    }
}
