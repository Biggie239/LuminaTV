import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

/// Fortschritts-Auflösung der M3U-Serien-Detailansicht — ausgelagert aus `M3USeriesDetailScreen.swift` (B-908 P5d-3a,
/// Muster `SeriesDetailScreen+Progress`, B-608): Die folgenden Seiten bekommen Zustand für die Überlagerung des
/// Folgenstands, und die Datei läge sonst über der Typlängen-Grenze. **Reine Verschiebung, keine
/// Verhaltensänderung** — die Funktionen stehen wörtlich wie vorher; nur `didApplyPreferredEpisodeFocus` ist nicht
/// mehr `private`, weil der Zustand in der Hauptdatei und die Schreibstelle hier in zwei Dateien liegen (SE-0169).
extension M3USeriesDetailScreen {
    /// Das Ergebnis einer Fortschrittsanforderung samt ihrer Nummer: Jede Anforderung hat eine eigene Nummer, die an der
    /// Schreibstelle zusammen mit dem Ladelauf gilt — eine ältere Rückkehr aus dem Player überschreibt nie eine jüngere.
    struct ProgressRead {
        let snapshots: [String: WatchProgressSnapshot]
        let request: Int
    }

    /// Reserviert die Nummer einer Fortschrittsanforderung — **synchron**, damit sie beim Auslöser (Ladelauf oder
    /// Rückkehr-Callback) feststeht und nicht erst, wenn ein eingeplanter Task läuft. Eine spätere Reservierung macht
    /// jede ältere ungültig; eine ältere Reservierung darf dagegen nie eine jüngere entwerten.
    func reserveProgressRequest() -> Int {
        progressRequest += 1
        return progressRequest
    }

    /// Liest die Fortschrittsstände der Folgen (je Stream-Adresse) für eine reservierte Anforderung — schreibt
    /// **keinen** Zustand der Seite.
    func readProgress(request: Int) async -> ProgressRead {
        var snapshots: [String: WatchProgressSnapshot] = [:]
        if let source {
            snapshots = await loading.readProgress(
                modelContext.container, episodeEntries.map(\.resolverEpisode.streamID), source.id
            )
        }
        return ProgressRead(snapshots: snapshots, request: request)
    }

    /// **Die Schreibstelle von Fortschritt und Übernahme** (A2/S5): synchron, ohne `await`.
    /// - Ladelauf **und** Fortschrittsanforderung müssen die jüngsten und nicht abgebrochen sein; sonst wird nichts
    ///   übernommen.
    /// - Die Weiterschauen-Vorauswahl (B-495) und die Übernahme einer Fassungswahl gelten **einmal je Ladelauf**; ihr
    ///   Verbrauch wird hier festgehalten.
    /// - Die Übernahme gilt nur beim Sperrzähler ihrer Erfassung und wählt unter den eigenen Folgen dieser Fassung:
    ///   Staffelnummer und Zielfolge werden anhand der Folgen gefunden, nie anhand des Staffeltextes.
    /// - Returns: ob übernommen wurde.
    @discardableResult
    func commitProgress(_ read: ProgressRead, run: Int) -> Bool {
        guard run == loadRun, read.request == progressRequest, !Task.isCancelled else { return false }
        // Nur der **eigene** Stand wird geschrieben; die Überlagerung entsteht danach an ihrer einen Schreibstelle (S-ES).
        ownProgressSnapshots = read.snapshots
        ownProgressResult = SeriesEpisodeProgressResolver.resolve(
            episodes: episodeEntries.map(\.resolverEpisode), snapshots: read.snapshots
        )
        standState.pin = nil
        pinCapture = nil
        if !didApplyPreferredEpisodeFocus {
            applyPreferredEpisodeFocus()
            didApplyPreferredEpisodeFocus = true
        }
        if carryConsumedRun != run {
            carryConsumedRun = run
            // Die bevorzugte Folge aus Weiterschauen und die Übernahme schließen einander aus; gilt jene, bleibt sie.
            if preferredEpisodeStreamID == nil { applyCarry(episodes: episodeEntries.map(\.resolverEpisode)) }
        }
        // B-608: gegen den TATSÄCHLICH geladenen Bestand auflösen statt nur bei `nil` zu setzen. Gelöst wird die **eigene**
        // Wahl (`ownLabel`), nie die Staffel eines Titelstands (SG7).
        seasonSelection.settleOwn(SeasonSelectionResolver.resolved(
            selected: seasonSelection.ownLabel,
            available: orderedSeasonLabels,
            initial: ownProgressResult.initialSeasonLabel
        ))
        commitEpisodeStandAndSeason()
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

    /// Rückkehr aus dem Player: Der Fortschritt wird neu gelesen, aber nur übernommen, wenn seither kein neuer Ladelauf
    /// begann (A2) — sonst schriebe die verspätete Rückkehr den Stand der alten Folgenliste in die neu ladende Seite.
    /// Während eines Ladelaufs gilt dessen eigener Abruf.
    func refreshAfterPlayback() {
        guard !isLoading else { return }
        // Lauf und Anforderungsnummer stehen beim Auslöser fest (nicht erst im Task): Ein dazwischen beginnender Ladelauf
        // reserviert danach eine jüngere Nummer und bleibt gültig; der alte Task fragt dann gar nicht mehr ab.
        let run = loadRun
        let request = reserveProgressRequest()
        let probe = versionSwitch?.probe
        Task {
            defer { probe?.ack(.returnTask) }
            await probe?.gateReturnTask()
            // Auch der Besuch gilt: Ein für eine ersetzte Fassung eingeplanter Task liest nicht und schreibt nicht mehr.
            guard run == loadRun, isCurrentVisit else { return }
            let read = await readProgress(request: request)
            guard isCurrentVisit else { return }
            commitProgress(read, run: run)
        }
    }
}
