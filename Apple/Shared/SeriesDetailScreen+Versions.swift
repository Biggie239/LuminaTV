import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Die Fassungswahl der Xtream-Serienseite** (B-908 P4c-1, Plan §26.3). Jede Seite hat genau ein unveränderliches
/// Ziel (`seriesStreamID`, `groupTitle`, die Konstanten der Seite); die Wahl ersetzt die Seite durch die Basisseite der
/// gewählten Fassung (Hülle `SeriesDetailEntry`, `.id` je Fassung) und lenkt keine Aktion um. Dieser Teil liest nur das
/// Deck, bietet die Wahl an und erfasst beim Tipp die Übernahme (nur Zahlen). Wörtlich nach
/// `MovieDetailScreen+Versions` — ohne Titelstand (der kommt für Folgen mit P5).
extension SeriesDetailScreen {
    /// Das Lese-Tor von jetzt. In Debug-Builds beobachtet die Seite den Schlüssel des Debug-Öffners, damit ein
    /// Schließen Knopf und offenes Menü sofort entfernt (B5).
    var versionGateOpen: Bool {
        #if DEBUG
        _ = observedDebugGate
        #endif
        return TitleGroupingReadGate.snapshot.isOpen
    }

    /// Der Stempel von jetzt — an jeder Stelle frisch gelesen, nie gemerkt.
    var deckStamp: TitleDeckStamp {
        TitleDeckStamp(
            entry: .series(sourceID: source.id, streamID: seriesStreamID),
            revision: parentalControl.revision, catalogEpoch: parentalControl.catalogEpoch,
            gateGeneration: TitleGroupingReadGate.snapshot.generation
        )
    }

    var deckTaskKey: DetailVersionDeckTaskKey {
        DetailVersionDeckTaskKey(stamp: deckStamp, gateOpen: versionGateOpen)
    }

    /// **Schreibstelle S1.** `begin` steht vor dem ersten `await`: Ab dem Stempelwechsel zeigt das Fach nichts mehr.
    /// Ein geschlossenes Tor liest nie. Ein Lesefehler ist „kein Deck“, nie eine Freigabe; das Seiten-Tor
    /// entscheidet über den Einstieg unabhängig vom Deck.
    func loadDeck() async {
        guard let versionSwitch else { return }
        let stamp = deckStamp
        let run = versionDeck.begin(stamp)
        guard versionGateOpen else { return }
        let locks = parentalControl.lockSnapshot
        let result: TitleVersionDeckResult?
        do {
            result = try await versionSwitch.readDeck(modelContext.container, stamp.entry, locks, true)
        } catch {
            result = nil
        }
        versionDeck.finish(run: run, now: deckStamp, result: result, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun)
    }

    /// Die Darstellung unter dem Stempel von jetzt; ohne Deck, mit geschlossenem Tor oder mit nur einer Fassung `nil`.
    var versionPresentation: DetailVersionPresentation? {
        guard let versionSwitch else { return nil }
        var presentation: DetailVersionPresentation?
        if versionGateOpen, let deck = versionDeck.deck(now: deckStamp) {
            presentation = DetailVersionPresentation.make(
                deck: deck, entryStreamID: versionSwitch.entry.streamID, shownStreamID: seriesStreamID,
                token: DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: deckStamp)
            )
        }
        versionSwitch.probe?.observe(presentation, choose: chooseVersion)
        return presentation
    }

    /// **Schreibstelle S2:** Der Tipp wird gegen den Stand von jetzt aufgelöst — Besuch, Deck-Lauf, Stempel, Lese-Tor
    /// und Mitgliedschaft im jetzt gezeigten Deck —, die Übernahme **synchron von der sichtbaren Seite** erfasst und
    /// beides ohne `await` an die Hülle übergeben.
    func chooseVersion(_ choice: DetailVersionChoice) {
        guard let versionSwitch else { return }
        let stamp = deckStamp
        let deck = versionDeck.deck(now: stamp)
        guard let row = choice.resolve(
            deck: deck,
            current: DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: stamp),
            shownStreamID: seriesStreamID, gateOpen: TitleGroupingReadGate.snapshot.isOpen
        ), versionSwitch.switchTo(row, versionSwitch.visit, capturedCarry()), let deck else { return }
        // S-M1: nur im Erfolgszweig von S2, im selben synchronen Zug, mit dem Scope des gerade geprüften Decks.
        VersionRemembering.afterChoice(versionSwitch.remember, container: modelContext.container, deck: deck, chosen: row)
    }

    /// Erfasst, was diese Seite jetzt zeigt: sichtbare Staffel (Nummer aus der Folge) und Zielfolge des Knopfes. Ohne
    /// geladene Folgenliste (Laden, Fehler, offline, keine Folgen) reicht die Seite die empfangene Übernahme weiter.
    private func capturedCarry() -> SeriesVersionCarry? {
        guard let versionSwitch else { return nil }
        // B-908 P4e-2 (E4, A6): Aus der Fehleransicht zielt die Übernahme auf die gescheiterte Folge. Herkunft **und Erfassung** des
        // Ziels stammen aus dem angenommenen Start (F3, N2) und gehen unverändert weiter.
        if let failed = otherVersion.carryTarget {
            versionSwitch.pinHandoff.setNext(otherVersion.carryOrigin == .titleStand ? otherVersion.carryCapture : nil)
            return SeriesVersionCarry(
                seasonNumber: failed.season, targetEpisode: .init(season: failed.season, episode: failed.episode),
                lockRevision: parentalControl.revision,
                targetOrigin: otherVersion.carryOrigin, seasonOrigin: otherVersion.carryOrigin
            )
        }
        // Die Gültigkeit jetzt steht vor dem Erfassen: Was die Überlagerung gewählt hat, gilt nur, wenn sie nach der Auffrischung
        // noch gilt; sonst (auch bei einem Fehler des Abrufs) trägt die Übernahme das eigene Ziel.
        let fresh = freshHiddenGroups()
        let result = fresh ? progressResult : ownProgressResult
        var episodes: [SeriesEpisodeProgressResolver.Episode] = []
        if case .loaded = phase { episodes = result.rows.map(\.episode) }
        let buttonOrigin: SeriesVersionCarry.Origin = fresh ? shownTargetOrigin : .own
        let carry = SeriesVersionCarryResolution.capture(
            episodes: episodes, selectedSeasonLabel: fresh ? selectedSeasonLabel : seasonSelection.ownLabel,
            buttonEpisode: result.cta?.episode, received: versionSwitch.carry, lockRevision: parentalControl.revision,
            targetOrigin: buttonOrigin, seasonOrigin: fresh ? seasonOrigin : .own
        )
        // Fremdes Ziel und seine ursprüngliche Erfassung bilden einen Wert: Eine durchgereichte Übernahme (Zielseite lädt noch) trägt die
        // empfangene Erfassung weiter, eine frisch erfasste die von jetzt.
        if carry?.targetOrigin == .titleStand {
            versionSwitch.pinHandoff.setNext(episodes.isEmpty ? versionSwitch.receivedPin : currentPinCapture)
        } else {
            versionSwitch.pinHandoff.setNext(nil)
        }
        return carry
    }

    /// **Wächter S4 (Plan §26.4):** Ein Start gilt nur, solange dieser Besuch der jetzige der Hülle ist. Ein alter Dialog
    /// oder ein verspäteter Rückruf einer ersetzten Seite öffnet keinen Player. Ohne Fassungswahl gilt jeder Start.
    var isCurrentVisit: Bool { versionSwitch?.isCurrentVisit() ?? true }

    /// Hält einen Start fest statt einen Player zu öffnen (nur Tests mit `recordsOnly`); sonst `false`.
    func recordsPlayback(_ selection: PlaybackSelection) -> Bool {
        guard let probe = versionSwitch?.probe, probe.recordsOnly else { return false }
        probe.noteOpened(.init(
            streamID: selection.item.streamID, parent: selection.item.parentSeriesStreamID,
            policy: selection.resumePolicy,
            autoplayEpisodes: currentAutoplayQueue()?.entries.map(\.item.streamID) ?? []
        ))
        let start = selection.item
        probe.began = makeMemoClaim(startItemID: start.id).map { id in { began in playbackBegan(began ?? start, memoID: id) } }
        probe.otherVersion.recordedPresentation = selection.closeID
        probe.otherVersion.recordedOrigin = selection.targetOrigin
        probe.otherVersion.recordedCapture = selection.targetCapture
        return true
    }

    /// Meldet die sichtbaren Tatsachen der Seite an die Prüfnaht (nur Tests; sonst nichts).
    func observeProbe() {
        guard let probe = versionSwitch?.probe else { return }
        observeStandImage()
        probe.observe(seasonSetter: { seasonSelectionBinding.wrappedValue = $0 })
        var phaseKind = SeriesProbePhase.loading
        var episodes: [SeriesDetailScreen.LoadedEpisode] = []
        switch phase {
        case .loading: phaseKind = .loading
        case .loaded(let info):
            phaseKind = .loaded
            episodes = episodeEntries(for: info)
        case .failed(_, let offline): phaseKind = offline ? .offline : .error
        }
        observeDownloads(probe, episodes: episodes)
        let labels = orderedSeasonLabels(from: episodes)
        let visible = progressResult.rows.map(\.episode).filter { labels.count <= 1 || $0.seasonLabel == selectedSeasonLabel }
        let first = presentations(entries: episodes).first.flatMap { episodeDownloadSeed(for: $0, entries: episodes) }
        let parents = Set(currentAutoplayQueue()?.entries.compactMap(\.item.parentSeriesStreamID) ?? [])
        let play: PlayableItem? = episodes.first.flatMap {
            PlayableItem(
                episode: $0.providerEpisode, seriesTitle: seriesTitle, sourceID: source.id,
                parentSeriesStreamID: seriesStreamID, titleKey: titleKey
            )
        }
        probe.observe(
            page: .init(
                seriesStreamID: seriesStreamID, groupTitle: groupTitle, phase: phaseKind, selectedSeason: selectedSeasonLabel,
                visibleEpisodes: visible.map(\.streamID), buttonEpisode: progressResult.cta?.episode.streamID,
                buttonAction: progressResult.cta?.action, versionMenuShown: versionPresentation != nil,
                playParent: play?.parentSeriesStreamID, autoplayParents: parents,
                seedParent: first?.parentSeriesStreamID, seedGroupTitle: first?.groupTitle, favoriteStreamID: seriesStreamID,
                externalRatingsShown: ratingsState.ratings(for: ratingsRun) != nil
            ),
            playButton: { playCallToAction(resumePolicy: .automatic) },
            reload: { loadAttempt += 1 },
            playerDismissed: { refreshAfterPlayback() },
            playEpisode: { streamID, policy in
                guard case .loaded(let info) = phase else { return }
                let entries = episodeEntries(for: info)
                if let entry = entries.first(where: { $0.resolverEpisode.streamID == streamID }) {
                    playEpisode(episodeID: entry.resolverEpisode.id, in: entries, resumePolicy: policy)
                }
            }
        )
    }

    /// Meldet die Download-Wege der Seite an die Prüfnaht (nur Tests).
    private func observeDownloads(_ probe: SeriesVersionProbe, episodes: [LoadedEpisode]) {
        let all = presentations(entries: episodes)
        let labels = orderedSeasonLabels(from: episodes)
        let visible = all.filter { labels.count <= 1 || $0.episode.seasonLabel == selectedSeasonLabel }
        let menu = { seasonDownloadMenu(for: visible, entries: episodes, snapshots: downloadSupport.snapshots()) }
        func item(_ streamID: String) -> SeriesEpisodePresentation? { all.first { $0.episode.streamID == streamID } }
        probe.observe(downloads: .init(
            prompt: downloadPrompt, season: seasonDownloadPrompt,
            startEpisode: { id in item(id).map { handleEpisodeDownload(.start, for: $0, entries: episodes) } },
            retryEpisode: { id in item(id).map { handleEpisodeDownload(.retry, for: $0, entries: episodes) } },
            seasonStart: { menu()?.action(.start) },
            seasonRemove: { menu()?.action(.remove) }
        ))
    }

    /// Der Merk-Anspruch lebt in der Hülle (`PlaybackMemoBox`), nicht in der Seite und nicht im Player-Inhalt (A3).
    var memoClaim: PlaybackMemoClaim? {
        get { versionSwitch?.memo.claim }
        nonmutating set { versionSwitch?.memo.claim = newValue }
    }

    /// Der Player ist geschlossen: der Anspruch verfällt, dann wie bisher.
    func playerDismissed() {
        memoClaim = nil
        refreshAfterPlayback()
        notePlayerDismissed()
    }

    /// **Der Merk-Anspruch beim Tipp** (B-908 P4e-1, A3): nur mit arbeitender Fassungswahl und offenem Lese-Tor.
    func makeMemoClaim(startItemID: String) -> UUID? {
        guard let versionSwitch, versionGateOpen else { memoClaim = nil; return nil }
        let claim = PlaybackMemoClaim(
            presentation: UUID(), startItemID: startItemID, visit: versionSwitch.visit,
            release: PlaybackMemoRelease(stamp: deckStamp, gate: parentalControl.contentGate), chosenAt: Date()
        )
        memoClaim = claim
        return claim.presentation
    }

    /// **S-M2, synchron** (siehe `MovieDetailScreen.playbackBegan`).
    func playbackBegan(_ began: PlayableItem, memoID: UUID) {
        guard let versionSwitch else { return }
        let deck = versionDeck.deck(now: deckStamp)
        let shown = deck?.versions.first { $0.streamID == seriesStreamID }
        let decision = PlaybackMemoRouting.decide(claim: memoClaim, facts: .init(
            memoID: memoID, itemID: began.id, visitIsCurrent: versionSwitch.isCurrentVisit(),
            release: PlaybackMemoRelease(stamp: deckStamp, gate: parentalControl.contentGate),
            deckHoldsShown: (deck?.versions.count ?? 0) > 1 && shown != nil, gateOpen: versionGateOpen
        ))
        guard decision != .ignore, let claim = memoClaim else { return }
        memoClaim = nil // einmaliger Verbrauch
        guard decision == .remember, let deck, let shown else { return }
        VersionRemembering.afterChoice(
            versionSwitch.remember, container: modelContext.container, deck: deck, chosen: shown, at: claim.chosenAt
        )
    }
}
