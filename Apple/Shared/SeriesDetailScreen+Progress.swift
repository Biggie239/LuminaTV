import SwiftUI
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVPlayback
import IPTVProviders
import IPTVSync

/// Fortschritts-Auflösung der Xtream-Serien-Detailansicht — ausgelagert aus
/// `SeriesDetailScreen.swift` (B-608, T-007-Muster): Die Datei stand exakt an der
/// `type_body_length`-Grenze, und die Staffel-Auswahlkorrektur hätte sie darübergeschoben.
/// Reine Verschiebung, keine Verhaltensänderung.
extension SeriesDetailScreen {
    /// Rückkehr aus dem Player: Der Fortschritt wird neu gelesen, aber nur übernommen, wenn seither kein neuer Ladelauf
    /// begann (B-908 P4c-1, A2) — sonst schriebe die verspätete Rückkehr den Stand der alten Folgenliste in die
    /// neu ladende Seite.
    func refreshAfterPlayback() {
        guard case .loaded(let info) = phase else { return }
        // Lauf und Anforderungsnummer stehen beim Auslöser fest (nicht erst im Task): Ein dazwischen beginnender Ladelauf
        // reserviert danach eine jüngere Nummer und bleibt gültig; der alte Task fragt dann gar nicht mehr ab.
        let run = loadRun
        let request = reserveProgressRequest()
        let probe = versionSwitch?.probe
        Task {
            defer { probe?.ackReturnTask() }
            await probe?.gateReturnTask()
            // Auch der Besuch gilt: Ein für eine ersetzte Fassung eingeplanter Task liest nicht und schreibt nicht mehr.
            guard run == loadRun, isCurrentVisit else { return }
            let read = await readProgress(for: info, request: request)
            guard isCurrentVisit else { return }
            commitProgress(read, for: info, run: run)
        }
    }

    /// Das Ergebnis einer Fortschrittsanforderung samt ihrer Nummer (B-908 P4c-1): Jede Anforderung hat eine
    /// eigene Nummer, die an der Schreibstelle zusammen mit dem Ladelauf gilt — eine ältere Rückkehr aus dem Player
    /// überschreibt nie eine jüngere.
    struct ProgressRead {
        let snapshots: [String: WatchProgressSnapshot]
        let request: Int
    }

    /// Reserviert die Nummer einer Fortschrittsanforderung — **synchron** beim Auslöser (Ladelauf, gehaltener Stand oder
    /// Rückkehr-Callback). Eine spätere Reservierung macht jede ältere ungültig, nie umgekehrt.
    func reserveProgressRequest() -> Int {
        progressRequest += 1
        return progressRequest
    }

    /// Liest die Fortschrittsstände der Folgen für eine reservierte Anforderung — schreibt **keinen** Zustand der Seite.
    func readProgress(for info: XtreamSeriesInfo, request: Int) async -> ProgressRead {
        let snapshots = await loading.readProgress(
            modelContext.container, episodeEntries(for: info).map(\.resolverEpisode.streamID), source.id
        )
        return ProgressRead(snapshots: snapshots, request: request)
    }

    /// **Die Schreibstelle von Fortschritt und Übernahme** (B-908 P4c-1, A2/S5): synchron, ohne `await`.
    /// - Ladelauf **und** Fortschrittsanforderung müssen die jüngsten und nicht abgebrochen sein (`run == loadRun`,
    ///   `request == progressRequest`); sonst wird nichts übernommen.
    /// - Die Weiterschauen-Vorauswahl (B-495) und die Übernahme einer Fassungswahl gelten **einmal je Ladelauf**; ihr
    ///   Verbrauch wird hier festgehalten (`didApplyPreferredEpisodeFocus`, `carryConsumedRun`).
    /// - Die Übernahme gilt nur beim Sperrzähler ihrer Erfassung und wählt unter den eigenen Folgen dieser Fassung:
    ///   Staffelnummer und Zielfolge werden anhand der Folgen gefunden, nie anhand des Staffeltextes.
    /// - Returns: ob übernommen wurde.
    @discardableResult
    func commitProgress(_ read: ProgressRead, for info: XtreamSeriesInfo, run: Int) -> Bool {
        guard run == loadRun, read.request == progressRequest, !Task.isCancelled else { return false }
        let snapshots = read.snapshots
        let loadedEpisodes = episodeEntries(for: info)
        // Nur der **eigene** Stand wird geschrieben; die Überlagerung entsteht danach an ihrer einen Schreibstelle (S-ES).
        ownProgressSnapshots = snapshots
        ownProgressResult = SeriesEpisodeProgressResolver.resolve(
            episodes: loadedEpisodes.map(\.resolverEpisode), snapshots: snapshots
        )
        standState.pin = nil
        pinCapture = nil
        if !didApplyPreferredEpisodeFocus {
            applyPreferredEpisodeFocus()
            didApplyPreferredEpisodeFocus = true
        }
        if carryConsumedRun != run {
            carryConsumedRun = run
            // Die bevorzugte Folge aus Weiterschauen und die Übernahme schließen einander aus (VS5); gilt jene, bleibt sie.
            if preferredEpisodeStreamID == nil { applyCarry(episodes: loadedEpisodes.map(\.resolverEpisode)) }
        }
        // B-608: siehe `M3USeriesDetailScreen` — dieselbe Wiederverwendungs-Lücke, hier im
        // Xtream-Zwilling. Gelöst wird die **eigene** Wahl (`ownLabel`), nie die Staffel eines Titelstands (SG7).
        seasonSelection.settleOwn(SeasonSelectionResolver.resolved(
            selected: seasonSelection.ownLabel,
            available: orderedSeasonLabels(from: loadedEpisodes),
            initial: ownProgressResult.initialSeasonLabel
        ))
        commitEpisodeStandAndSeason(episodes: loadedEpisodes)
        return true
    }

    /// Wendet die Übernahme an (S5): Knopfziel auf die übernommene Folge, wenn es sie hier genau einmal gibt — für sie
    /// gilt der eigene Stand dieser Fassung —, und die übernommene Staffel, wenn es sie hier gibt. Fehlt eines davon,
    /// gilt die Kette wie beim direkten Öffnen (Staffel der Folge, auf die der Knopf zielt, sonst die erste).
    /// **Herkunft (F3, E14):** Ein Ziel aus einem Titelstand wird nur als Pin der Überlagerung gehalten, nie im eigenen
    /// Ergebnis; eine Staffel aus einem Titelstand wird nicht fest übernommen (die Zielseite leitet sie selbst ab).
    private func applyCarry(episodes: [SeriesEpisodeProgressResolver.Episode]) {
        guard let carry = SeriesVersionCarryResolution.applicable(versionSwitch?.carry, lockRevision: parentalControl.revision)
        else { return }
        if let target = SeriesVersionCarryResolution.targetEpisode(for: carry, episodes: episodes) {
            if carry.targetOrigin == .own {
                ownProgressResult = SeriesEpisodeProgressResolver.retargeted(
                    ownProgressResult, to: target, snapshots: ownProgressSnapshots
                )
            }
            if carry.targetOrigin == .titleStand {
                // Ein fremdes Ziel gilt nur mit **seiner ursprünglichen** Erfassung: Sie wird nie neu gebildet und muss der Lage
                // der Zielseite nach der Auffrischung gleichen (Sperrrevision, Katalog, Tor, Ausblendungen der Quelle des Spenders).
                if let received = versionSwitch?.receivedPin, freshHiddenGroups(), received == currentPinCapture {
                    standState.pin = .carried(target)
                    pinCapture = received
                }
            } else {
                standState.pin = .carried(target)
            }
        }
        if carry.seasonOrigin == .own, let label = SeriesVersionCarryResolution.seasonLabel(for: carry, episodes: episodes) {
            seasonSelection.setCarried(label)
        }
    }

    /// Weiterschauen (B-495): laufende Episode/Staffel vorauswählen, Fortsetzen-CTA priorisieren.
    func applyPreferredEpisodeFocus() {
        guard let streamID = preferredEpisodeStreamID else { return }
        guard let row = ownProgressResult.rows.first(where: { $0.episode.streamID == streamID }) else { return }
        seasonSelection.setPreferred(row.episode.seasonLabel)
        standState.pin = .preferred(streamID: streamID)
        let snapshot = ownProgressSnapshots[streamID]
        let action: SeriesEpisodeProgressResolver.Action
        let remaining: Double?
        if PlaybackStartDecision.requiresChoice(for: snapshot) {
            action = .resume
            remaining = snapshot.flatMap {
                $0.durationSeconds > 0
                    ? max($0.durationSeconds - $0.positionSeconds, 0)
                    : nil
            }
        } else {
            action = .play
            remaining = nil
        }
        ownProgressResult = SeriesEpisodeProgressResolver.Result(
            rows: ownProgressResult.rows,
            cta: SeriesEpisodeProgressResolver.CallToAction(
                episode: row.episode, action: action, remainingSeconds: remaining
            ),
            initialSeasonLabel: row.episode.seasonLabel
        )
    }
}
