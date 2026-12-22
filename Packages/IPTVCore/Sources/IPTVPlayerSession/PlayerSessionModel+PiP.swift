import SwiftData
import IPTVPlayback

extension PlayerSessionModel {
    /// Der Player verschwindet (View-Rückruf). Beendet Hilfsaufgaben, sichert den Fortschritt und
    /// schließt den Besitz ab — nur, wenn das Modell ihn noch schuldet (`holdsOwnership`).
    ///
    /// **Nachbedingung:** Wurde der Player nicht an Bild-in-Bild übergeben, ist die Anwesenheit
    /// genau einmal abgemeldet (`finishOwnership`). Ein zweiter Aufruf, etwa nach
    /// `terminateForParentalLock`, findet keine Besitzmarke und schließt nichts ab; die Reihenfolge
    /// der beiden View-Rückrufe spielt deshalb keine Rolle.
    public func handleDisappear(isPiPActive: Bool) {
        stopLifecycleWork()
        guard holdsOwnership else { return }
        // B-907: Gehört die Engine einer gebundenen Folge, schreibt sie nur über deren Buch (Schreibbesitz).
        persistClosingProgress()
        finishOwnership(allowPiPHandoff: isPiPActive)
    }

    /// **Der eine Abschlussweg der Jugendschutz-Sperre** (B-876 PR 6): Das Tor ruft nur diese
    /// Methode. Sie ist idempotent und schließt in jedem Besitzzustand genau einmal ab:
    /// - **Modell besitzt** (montiert, übernommener Restore, Kandidat, Zap): `finishOwnership` ohne
    ///   Übergabe an Bild-in-Bild; ein bereits laufendes PiP-Fenster endet mit der Engine.
    /// - **Der Holder besitzt** (eben übergeben, Verschwinden kam vor der Sperre): der Holder
    ///   beendet über seinen eigenen Abschlussweg.
    ///
    /// Danach ist das Modell für die PIN-Freigabe frisch: kein Restore-Kandidat, keine Engine, kein
    /// Countdown; die Fortsetzregel ist `.automatic`, sobald eine Wiedergabe begonnen hatte.
    ///
    /// **Bekannte, dokumentierte Grenze (Nutzerentscheid 2026-11-15):** Bild-in-Bild, das der Nutzer
    /// vor der Sperre selbst abgedockt hat (Player geschlossen, Fenster läuft), gehört dem Holder
    /// und läuft nach der Rückkehr in die gesperrte App weiter. Das ist hier bewusst nicht
    /// abgefangen; Antippen führt durch das Tor.
    public func terminateForParentalLock() {
        var endedUnadoptedRestore = false
        // B-891: Die Sperre beendet die zeitversetzte Wiedergabe; nach der PIN startet Live.
        endArchivePlayback()
        archiveOffer = nil
        if holdsOwnership {
            endedUnadoptedRestore = unadoptedRestore != nil
            stopLifecycleWork()
            persistClosingProgress()
            finishOwnership(allowPiPHandoff: false)
        } else if let engine, let holder = dependencies?.pipHolder, holder.isHolding(engine) {
            holder.terminateHeld(engine: engine)
        }
        activeResumeSession = nil
        unadoptedRestore = nil
        // Die Wiedergabe ist beendet: Die nächste Engine startet nicht unter einer Abdeckung (B-899).
        intentState.isCovered = false
        intentState.coverPausedEngine = false
        if engine != nil {
            engine = nil
            phase = .resolving
            playbackState = .idle
        }
        autoplayPrompt = nil
        endEpisodeAttempt()
        revokeTitleResumeOffer()
        releaseProgressClaim()
        if didBeginPlayback || endedUnadoptedRestore {
            activeResumePolicy = .automatic
        }
    }

    /// Schließt nur einen **nicht übernommenen** Restore-Kandidaten ab (der Bildschirm geht weg,
    /// während das Tor noch prüft). Nach der Übernahme ein No-op; dann gehört der Abschluss
    /// `handleDisappear`.
    public func finishUnadoptedRestore() {
        guard unadoptedRestore != nil else { return }
        finishOwnership(allowPiPHandoff: false)
    }

    /// **Die einzige Stelle, die Besitz abschließt.** Der Wächter ist die Besitzmarke; sie wird
    /// sofort gelöscht, ein zweiter Aufruf bleibt wirkungslos. Zweige in dieser Reihenfolge:
    /// 1. Restore-Kandidat: Engine abbauen, Download-Schutz freigeben, Anwesenheit abmelden.
    /// 2. Keine Engine: nur die Anwesenheit abmelden.
    /// 3. Übergabe an Bild-in-Bild erlaubt und angenommen: nichts weiter (die Marke wandert mit).
    /// 4. Sonst: Holder lösen, Engine abbauen, Anwesenheit abmelden.
    ///
    /// Der Zugriff auf den Holder läuft nur dort, wo eine Engine existiert; ein Abbau vor dem
    /// Anhängen der Abhängigkeiten ist kein Programmfehler.
    func finishOwnership(allowPiPHandoff: Bool) {
        guard holdsOwnership else { return }
        holdsOwnership = false
        // B-907: Im Zwischenfenster nach dem Wechsel geht die Engine der alten Folge nie an Bild-in-Bild.
        // Ohne Speicherfreigabe (Erststart wartet noch auf den Stand) bekäme der Holder eine Engine, deren Takt den
        // Messwert vor dem Sprung schriebe: keine Übergabe, die Engine wird abgebaut.
        let allowPiPHandoff = allowPiPHandoff && !isInSwitchWindow && engine.map { !didBeginPlayback || releasesProgress(of: $0) } == true
        endEpisodeAttempt()
        revokeTitleResumeOffer()
        // Die Engine wird gleich abgebaut oder an Bild-in-Bild abgegeben: Ihr Schreibbesitz endet hier.
        releaseProgressClaim()
        if let candidate = unadoptedRestore {
            unadoptedRestore = nil
            activeResumeSession = nil
            candidate.engine.teardown()
            if let lease = candidate.downloadLease {
                Task { await lease.release() }
            }
            presence.ended()
            return
        }
        guard let engine, let dependencies else {
            presence.ended()
            return
        }
        if allowPiPHandoff, dependencies.pipHolder.detachForPiP(
            engine: engine, container: dependencies.modelContainer
        ) {
            return
        }
        dependencies.pipHolder.release(engine: engine)
        engine.teardown()
        presence.ended()
    }

    /// Beendet Hilfsaufgaben und offene Rückfragen des Players.
    private func stopLifecycleWork() {
        revokeTitleResumeOffer()
        resolvePauseDownloadRequest(confirmed: false)
        resolveForeignStartRequest(confirmed: false)
        stopDisplacementObservation()
        endEpisodeAttempt()
        stopZapLifecycleRefreshes()
        progressTask?.cancel()
        progressTask = nil
        cancelLiveStreamStartupWatch()
        cancelProviderWaitWatch()
        refusalProbeTask?.cancel()
        refusalProbeTask = nil
        cancelArchiveWork()
        archiveRuntime.offerTask?.cancel()
    }

    /// Letzter Fortschritts-Schnappschuss vor dem Abschluss (nicht für Live).
    func persistProgressBeforeClosing() {
        guard currentItem.kind != .live,
              let sourceID = currentItem.sourceID,
              let engine,
              canCaptureProgress(of: engine) else { return }
        let time = engine.progressEvidenceTime
        let container = modelContainer
        let rounds = filmRounds
        Task {
            await WatchProgressWriter.write(
                time: time, container: container, item: currentItem, sourceID: sourceID, rounds: rounds
            )
        }
    }
}
