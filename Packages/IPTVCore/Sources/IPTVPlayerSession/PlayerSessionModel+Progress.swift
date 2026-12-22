import Foundation
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Fortschritt der Wiedergabe: Fortsetzposition lesen, Schreib-Entscheidung, 10-Sekunden-Takt.
/// (Aus `PlayerSessionModel.swift` herausgelöst, B-860 PR 2c — Dateilängen-Gate; unverändert.)
extension PlayerSessionModel {
    func savedResumePosition() async -> TimeInterval? {
        // Der eingefrorene Stand eines verdrängten Versuchs geht vor: Seine Sicherung kann noch hängen,
        // der gespeicherte Stand wäre dann älter. Einmalig, nur für denselben Titel.
        if let frozen = displacedResume {
            displacedResume = nil
            if frozen.streamID == currentItem.streamID, activeResumePolicy == .automatic { return frozen.position }
        }
        guard activeResumePolicy == .automatic, currentItem.kind != .live, let sourceID = currentItem.sourceID else { return nil }
        do {
            guard let saved = try await WatchProgressRepository.make(modelContainer: modelContainer)
                .progress(streamID: currentItem.streamID, sourceID: sourceID, kind: currentItem.kind)
            else { return nil }
            return PlaybackStartDecision.resumePosition(for: saved)
        } catch {
            logQuietFailure(error, "PlayerSessionModel.savedResumePosition")
            return nil
        }
    }
    var shouldPersistProgress: Bool {
        PlaybackStartDecision.shouldPersistProgress(
            resumePolicy: activeResumePolicy,
            didBeginPlayback: didBeginPlayback
        )
    }

    func startProgressTrackingIfNeeded(engine: any PlaybackEngine) -> Task<Void, Never>? {
        // Kein Takt ohne Speicherfreigabe: Jeder Start folgt dem Erteilen (Sprung und Takt im selben Zug).
        guard currentItem.kind != .live, let sourceID = currentItem.sourceID,
              releasesProgress(of: engine) else { return nil }
        let container = modelContainer
        let capturedItem = currentItem
        let rounds = filmRounds
        // B-907: Eine Engine mit Schreibbesitz schreibt nur über das Buch — geordnet gegen „gesehen“ (A1).
        if let ledger = segmentRuntime.progressClaim {
            return Task {
                while !Task.isCancelled {
                    try? await attachedDependencies.sleep(.seconds(10))
                    guard !Task.isCancelled else { break }
                    ledger.record(engine.progressEvidenceTime)
                }
            }
        }
        return Task {
            while !Task.isCancelled {
                try? await attachedDependencies.sleep(.seconds(10))
                guard !Task.isCancelled else { break }
                await WatchProgressWriter.write(
                    time: engine.progressEvidenceTime, container: container,
                    item: capturedItem, sourceID: sourceID, rounds: rounds
                )
            }
        }
    }
}
