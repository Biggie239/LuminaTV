import Foundation
import IPTVDownloads
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Verdrängung durch ein anderes Gerät (B-860 PR 2c): Spielt ein anderes Gerät dasselbe Anbieter-Konto
/// mit Vorfahrt (`PresencePrecedence`: später gewinnt), gibt dieser Player seinen Zugang sofort auf.
///
/// **Abbau statt Pause:** Eine pausierte Verbindung bliebe womöglich beim Anbieter geöffnet und
/// verhungerte das andere Gerät (Nutzerentscheid 3. Nov. 2026). Die Engine wird deshalb abgebaut, die
/// Sperre freigegeben (damit auch die Präsenz wieder idle wird) und die Fläche schwarz.
///
/// **Nie ein Neustart von selbst:** Das Ende des anderen Geräts (`nil` im Strom) ändert nichts, die
/// Selbstheilung des Stalls ist mit dem Abbau entwaffnet, und ein Zap ohne Engine läuft ins Leere.
/// Nur „Hier weiterschauen“ startet — als neuer Versuch mit neuer Sperre und neuer Startzeit.
extension PlayerSessionModel {

    /// Abonniert die Verdrängungsmeldungen des Versuchs, der gerade die Sperre `lease` hält. Nur eine
    /// Wiedergabe-Sperre (`holdSourceID`) hat ein Konto, das verdrängt werden kann; Datei-Leases und
    /// Wiedergabe ohne Sperre abonnieren nichts.
    ///
    /// Ein neuer Versuch (Zappen mit Neuaufbau, nächste Folge, Neustart) abonniert neu und bekommt den
    /// aktuellen Stand sofort — die Übergabe der Sperre braucht dafür keine Sonderbehandlung.
    func startDisplacementObservation(for lease: DownloadLeaseHandle?) {
        stopDisplacementObservation()
        guard let sourceID = lease?.holdSourceID else { return }
        let observationID = displacementObservationID
        let holding = sourceHolding
        displacementTask = Task { [weak self] in
            let updates = await holding.displacementUpdates(sourceID: sourceID)
            for await displacement in updates {
                guard !Task.isCancelled, let self else { return }
                // `nil` ändert nie etwas: Weder startet es nach einer Verdrängung von selbst neu, noch
                // gibt es während des Spielens etwas zu tun.
                guard let displacement else { continue }
                await self.applyDisplacement(displacement, observationID: observationID)
            }
        }
    }

    /// Beendet die Beobachtung und entwertet ihre noch unterwegs befindlichen Meldungen.
    func stopDisplacementObservation() {
        displacementObservationID += 1
        displacementTask?.cancel()
        displacementTask = nil
    }

    /// **Fortschritt sichern → Engine abbauen → `.displaced` → Sperre freigeben.** Wirkt nur, solange
    /// genau diese Beobachtung zu einem spielenden Versuch gehört; eine späte Meldung eines
    /// beendeten oder noch ladenden Versuchs wird verworfen.
    ///
    /// Der Zustandswechsel (`commitDisplacement`) enthält kein `await`: Danach kann kein anderer Pfad
    /// mehr eine Sperre übernehmen. Die Sperre wird hier **ausdrücklich** freigegeben, statt auf das
    /// Ende des Versuchs zu warten — ob jede Engine ihren Zustandsstrom beim Abbau beendet, ist nicht
    /// belegt. Das Handle ist einmalig; die spätere Freigabe am Versuchsende bleibt wirkungslos.
    func applyDisplacement(_ displacement: PlaybackDisplacement, observationID: Int) async {
        guard observationID == displacementObservationID,
              let committed = commitDisplacement(displacement) else { return }
        revokeTitleResumeOffer()
        // Erst freigeben, dann schreiben: Tippt die Nutzerin schon auf „Hier weiterschauen“, darf die
        // alte Sperre nicht erst nach der neuen enden (sonst behielte die neue die alte Startzeit).
        await committed.lease?.release()
        if committed.item.kind != .live, let sourceID = committed.item.sourceID, committed.persistsProgress {
            await WatchProgressWriter.write(
                time: committed.time, container: modelContainer,
                item: committed.item, sourceID: sourceID, rounds: filmRounds
            )
        }
    }

    /// Der eingefrorene Fortschritt eines verdrängten Versuchs, gebunden an den Titel.
    struct DisplacedResume {
        let streamID: String
        /// `nil` ist eine **Entscheidung** („kein Fortsetzpunkt“: zu früh oder fast am Ende), kein Fehlen.
        let position: TimeInterval?
    }

    var isDisplaced: Bool {
        if case .displaced = phase { return true }
        return false
    }

    /// Was `commitDisplacement` für die anschließenden `await`-Schritte festhält.
    struct DisplacementCommit {
        let time: PlaybackTime?
        let item: PlayableItem
        let persistsProgress: Bool
        let lease: DownloadLeaseHandle?
    }

    /// Zustandswechsel „verdrängt“, vollständig ohne `await`: Die Engine ist abgebaut und die Sperre aus
    /// `activePlaybackLease` genommen, bevor irgendetwas anderes laufen kann. `nil`, wenn der Versuch
    /// nicht (mehr) spielt — dann ändert sich nichts.
    func commitDisplacement(_ displacement: PlaybackDisplacement) -> DisplacementCommit? {
        // Im Wartezustand (B-863) gibt es keine Engine: nichts zu sichern, nur Sperre und Phase zu lösen.
        let current: (any PlaybackEngine)?
        switch phase {
        case .playing:
            guard let playing = engine else { return nil }
            current = playing
        case .waitingForProvider:
            current = nil
        default:
            return nil
        }
        // B-907: Gehört die Engine einer gebundenen Folge (Schreibbesitz), schreibt sie nur über deren Buch;
        // im Zwischenfenster nach dem Wechsel gehört sie nicht zu `currentItem` — kein Stand für die neue Folge.
        // **Wer speichert, entscheidet nicht über den Fortsetzpunkt**: Der
        // eingefrorene Stand entsteht aus der Engine, auch wenn das Buch noch schreibt; das Siegel heißt „gesehen“.
        let claim = segmentRuntime.progressClaim
        let inSwitchWindow = isInSwitchWindow
        // Ohne Speicherfreigabe (Erststart wartet noch) ist der Messwert kein Fortschritt: weder Sicherung noch
        // eingefrorener Wiederanlauf — der Neustart liest dann den gespeicherten Stand, als gäbe es keinen Messwert.
        let savesProgress = current.map { canCaptureProgress(of: $0) } == true && !inSwitchWindow
        let time = savesProgress ? current?.progressEvidenceTime : nil
        let commit = DisplacementCommit(
            time: time, item: currentItem, persistsProgress: savesProgress && claim == nil,
            lease: activePlaybackLease
        )
        if savesProgress, let claim { claim.record(time) }
        displacedResume = savesProgress
            ? Self.frozenResume(item: currentItem, time: time, finished: claim?.isSealed ?? false)
            : nil
        // B-891: Verdrängung beendet die zeitversetzte Wiedergabe; „Hier weiterschauen" startet Live.
        endArchivePlayback()
        // Ein offener Autoplay-Countdown wird mit entwertet: Sein Ablauf darf keine Folge starten.
        autoplayPrompt = nil
        endEpisodeAttempt()
        cancelLiveStreamStartupWatch()
        cancelProviderWaitWatch()
        progressTask?.cancel()
        progressTask = nil
        displacedAttemptID = playbackAttemptID
        phase = .displaced(displacement)
        playbackState = .idle
        activeResumePolicy = .automatic
        engine = nil
        activePlaybackLease = nil
        current?.teardown()
        releaseProgressClaim()
        return commit
    }

    /// Die Fortsetzentscheidung, die der Neustart bekommt — nach denselben Regeln wie die gespeicherte
    /// (`resumePosition`: nicht ganz am Anfang, nicht am Ende). Auch ein „kein Fortsetzpunkt“ wird festgehalten;
    /// nur Live und nicht gesicherter Fortschritt haben keinen Schnappschuss.
    private static func frozenResume(item: PlayableItem, time: PlaybackTime?, finished: Bool) -> DisplacedResume? {
        guard item.kind != .live, let time else { return nil }
        let position = PlaybackStartDecision.resumePosition(
            positionSeconds: time.position, durationSeconds: time.duration ?? 0, finished: finished
        )
        return DisplacedResume(streamID: item.streamID, position: position)
    }

    /// „Hier weiterschauen“: ein ganz normaler neuer Versuch. Ohne `activePlaybackLease` übernimmt er
    /// keine Sperre und meldet sich mit neuer Startzeit an.
    func restartAfterDisplacement() {
        guard case .displaced = phase else { return }
        phase = .resolving
        activeResumePolicy = .automatic
        resolveAttempt += 1
        // Der Verdrängungsdialog hat schon gesagt, dass der Film dort anhält: kein zweiter Hinweis (B-860 PR 3a).
        suppressForeignHintForAttempt = resolveAttempt
    }

    /// „Hier weiterschauen“: neuer Start mit neuer Sperre und neuer Startzeit.
    public func resumeHereAfterDisplacement() {
        restartAfterDisplacement()
    }

    /// „Schließen“.
    public func dismissDisplacement() {
        attachedDependencies.onDismissRequested()
    }
}
