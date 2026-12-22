import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Erstes Bild einer Folge **mit Bindung** (B-907 PR 3). Die Sitzung wartet hier nie auf das
/// Fortschrittsbuch: Der Fortsetzpunkt kommt aus dem Speicher der Schreibkette, und nur wenn dort nichts steht,
/// liest sie die Datenbank. Ohne Bindung läuft der Weg der Basis (`beginFirstPlayback`).
extension PlayerSessionModel {
    /// Aufgerufen, nachdem `beginFirstPlayback` den Start vermerkt hat. Reihenfolge: Bindung prüfen → Fortsetzpunkt bestimmen (im selben Zug wie die Prüfung, wo möglich) → nach
    /// jedem `await` erneut prüfen → erst dann Buch, Sprung, Takt und Abschnittsarbeit.
    func beginFirstBoundPlayback(engine newEngine: any PlaybackEngine, episode: EpisodeAttemptToken) async {
        guard isLive(episode, engine: newEngine) else { return }
        var resume: TimeInterval?
        if activeResumePolicy == .automatic {
            // Ohne `await` vor der Prüfung: `displacedResume` wird nur verbraucht, solange die Bindung lebt.
            var decision = boundResumeFromMemory()
            if decision == nil {
                decision = await boundResumeFromStore(episode: episode, engine: newEngine)
                // Eine inzwischen entwertete Bindung startet nichts und verbraucht nichts.
                guard isLive(episode, engine: newEngine) else { return }
            }
            resume = decision?.position
        }
        guard let attempt = segmentRuntime.attempt,
              grantProgressRelease(for: newEngine, attemptID: episode.attemptID) else { return }
        attempt.ledger.reactivate()
        if let resume { newEngine.seek(to: resume) }
        progressTask?.cancel()
        progressTask = startProgressTrackingIfNeeded(engine: newEngine)
        // B-907: Abschnittsmarken erst beim ersten `.playing` — nie beim Blättern oder auf der Detailseite.
        startSegmentWork(engine: newEngine)
    }

    /// Der eingefrorene Stand eines verdrängten Versuchs geht vor (einmalig, nur für denselben Titel; Regel wie in
    /// `savedResumePosition`), danach der noch nicht geschriebene Stand der Kette. `nil`: beides fehlt.
    private func boundResumeFromMemory() -> ResumeDecision? {
        if let frozen = displacedResume {
            displacedResume = nil
            if frozen.streamID == currentItem.streamID { return frozen.position.map(ResumeDecision.position) ?? .noResume }
        }
        return segmentRuntime.progressChain.unsavedResume(for: EpisodeKey(currentItem))
    }

    /// Liest den gespeicherten Stand. Hat die Kette währenddessen einen neuen Stand dieser Folge eingereiht (oder
    /// schon geschrieben), gilt dessen Entscheidung statt des Gelesenen — das Lesen kann älter sein als das
    /// Schreiben.
    private func boundResumeFromStore(episode: EpisodeAttemptToken, engine: any PlaybackEngine) async -> ResumeDecision {
        let chain = segmentRuntime.progressChain
        let key = EpisodeKey(episode.item)
        let revision = chain.revision(for: key)
        if let access = dependencies?.titleEpisodeResume, let ticket = access.ticket(episode.item) {
            return await readTitleEpisodeBoundResume(
                access: access, ticket: ticket, episode: episode, engine: engine, revision: revision
            )
        }
        let read = await readSavedResume(of: episode.item)
        if let pending = chain.unsavedResume(for: key) { return pending }
        if chain.revision(for: key) != revision, let latest = chain.latestDecision(for: key) { return latest }
        return read.map(ResumeDecision.position) ?? .noResume
    }

    /// Die Lese-Naht: Standard ist das Repository, Tests setzen `segmentRuntime.savedResumeReader`. Liest ungesperrt
    /// und verbraucht nichts.
    private func readSavedResume(of item: PlayableItem) async -> TimeInterval? {
        if let reader = segmentRuntime.savedResumeReader { return await reader(item) }
        guard item.kind != .live, let sourceID = item.sourceID else { return nil }
        do {
            guard let saved = try await WatchProgressRepository.make(modelContainer: modelContainer)
                .progress(streamID: item.streamID, sourceID: sourceID, kind: item.kind)
            else { return nil }
            return PlaybackStartDecision.resumePosition(for: saved)
        } catch {
            logQuietFailure(error, "PlayerSessionModel.readSavedResume")
            return nil
        }
    }
}
