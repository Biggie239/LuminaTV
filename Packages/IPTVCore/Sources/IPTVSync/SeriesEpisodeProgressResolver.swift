import Foundation

/// Legt fest, ob der Player einen gespeicherten Fortschritt beim ersten Abspielen anwenden darf.
public enum PlaybackResumePolicy: Sendable, Equatable {
    case automatic
    case fromStart
}

/// Gemeinsame Entscheidung für alle VOD-/Episoden-Einstiege: Nur ein tatsächlich nutzbarer
/// Resume-Punkt bietet „Fortsetzen“/„Neu beginnen“ an. Dieselbe Wahrheit liefert dem Player die
/// Zielsekunde und schützt einen gewählten Neustart vor einem 0-Sekunden-Schreibvorgang, solange
/// die Engine noch nicht wirklich abgespielt hat.
public enum PlaybackStartDecision {
    private static let minimumResumePosition: TimeInterval = 10
    private static let finishedThreshold = 0.95

    public static func requiresChoice(for snapshot: WatchProgressSnapshot?) -> Bool {
        resumePosition(for: snapshot) != nil
    }

    public static func requiresChoice(
        positionSeconds: TimeInterval,
        durationSeconds: TimeInterval,
        finished: Bool
    ) -> Bool {
        resumePosition(
            positionSeconds: positionSeconds,
            durationSeconds: durationSeconds,
            finished: finished
        ) != nil
    }

    public static func resumePosition(for snapshot: WatchProgressSnapshot?) -> TimeInterval? {
        guard let snapshot, !snapshot.finished else { return nil }
        return resumePosition(
            positionSeconds: snapshot.positionSeconds,
            durationSeconds: snapshot.durationSeconds,
            finished: snapshot.finished
        )
    }

    public static func resumePosition(
        positionSeconds: TimeInterval,
        durationSeconds: TimeInterval,
        finished: Bool
    ) -> TimeInterval? {
        guard !finished else { return nil }
        let position = positionSeconds
        guard position.isFinite, position > minimumResumePosition else { return nil }

        let duration = durationSeconds
        if duration.isFinite, duration > 0, position >= duration * finishedThreshold {
            return nil
        }
        return position
    }

    public static func shouldPersistProgress(
        resumePolicy: PlaybackResumePolicy,
        didBeginPlayback: Bool
    ) -> Bool {
        resumePolicy == .automatic || didBeginPlayback
    }
}

/// Leitet den sichtbaren Fortschritt und das primäre Wiedergabe-Ziel einer geordneten
/// Episodenliste deterministisch aus den gespeicherten Fortschrittsständen ab.
public enum SeriesEpisodeProgressResolver {
    public enum Action: Sendable, Equatable {
        case resume
        case play
        case restart
    }

    public struct Episode: Sendable, Equatable {
        /// Stabile Zeilenidentität. Mehrere Providerzeilen dürfen dieselbe `streamID` teilen,
        /// lesen dann denselben Fortschritt, bleiben in Auswahl und Darstellung aber getrennt.
        public let id: String
        public let streamID: String
        public let seasonLabel: String
        public let seasonNumber: Int?
        public let episodeLabel: String
        public let episodeNumber: Int?

        public init(
            id: String? = nil,
            streamID: String,
            seasonLabel: String,
            seasonNumber: Int?,
            episodeLabel: String,
            episodeNumber: Int?
        ) {
            self.id = id ?? streamID
            self.streamID = streamID
            self.seasonLabel = seasonLabel
            self.seasonNumber = seasonNumber
            self.episodeLabel = episodeLabel
            self.episodeNumber = episodeNumber
        }
    }

    public struct RowState: Sendable, Equatable {
        public let episode: Episode
        public let isFinished: Bool
        public let progressFraction: Double?

        public init(episode: Episode, isFinished: Bool, progressFraction: Double?) {
            self.episode = episode
            self.isFinished = isFinished
            self.progressFraction = progressFraction
        }
    }

    public struct CallToAction: Sendable, Equatable {
        public let episode: Episode
        public let action: Action
        public let remainingSeconds: Double?

        public init(episode: Episode, action: Action, remainingSeconds: Double?) {
            self.episode = episode
            self.action = action
            self.remainingSeconds = remainingSeconds
        }
    }

    public struct Result: Sendable, Equatable {
        public let rows: [RowState]
        public let cta: CallToAction?
        public let initialSeasonLabel: String?

        public init(rows: [RowState], cta: CallToAction?, initialSeasonLabel: String?) {
            self.rows = rows
            self.cta = cta
            self.initialSeasonLabel = initialSeasonLabel
        }
    }

    public static func resolve(
        episodes: [Episode],
        snapshots: [String: WatchProgressSnapshot]
    ) -> Result {
        guard !episodes.isEmpty else {
            return Result(rows: [], cta: nil, initialSeasonLabel: nil)
        }

        let rows = episodes.map { episode in
            let progress = snapshots[episode.streamID]
            let isFinished = progress?.finished == true
            let fraction: Double?
            if let progress,
               !isFinished,
               let duration = knownDuration(progress.durationSeconds) {
                fraction = min(normalizedPosition(progress.positionSeconds) / duration, 1)
            } else {
                fraction = nil
            }
            return RowState(episode: episode, isFinished: isFinished, progressFraction: fraction)
        }

        var newestPartial: (index: Int, snapshot: WatchProgressSnapshot)?
        for (index, episode) in episodes.enumerated() {
            guard let progress = snapshots[episode.streamID],
                  PlaybackStartDecision.requiresChoice(for: progress) else { continue }
            let newestDate = newestPartial?.snapshot.updatedAt ?? .distantPast
            if progress.updatedAt > newestDate {
                newestPartial = (index, progress)
            }
        }

        let cta: CallToAction
        if let newestPartial {
            let episode = episodes[newestPartial.index]
            let position = normalizedPosition(newestPartial.snapshot.positionSeconds)
            let remaining = knownDuration(newestPartial.snapshot.durationSeconds).map {
                max($0 - position, 0)
            }
            cta = CallToAction(
                episode: episode,
                action: .resume,
                remainingSeconds: remaining
            )
        } else if let firstUnwatched = episodes.first(where: { snapshots[$0.streamID]?.finished != true }) {
            cta = CallToAction(episode: firstUnwatched, action: .play, remainingSeconds: nil)
        } else {
            cta = CallToAction(episode: episodes[0], action: .restart, remainingSeconds: nil)
        }

        return Result(rows: rows, cta: cta, initialSeasonLabel: cta.episode.seasonLabel)
    }

    private static func normalizedPosition(_ position: Double) -> Double {
        guard position.isFinite else { return 0 }
        return max(position, 0)
    }

    private static func knownDuration(_ duration: Double) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        return duration
    }
}

public extension SeriesEpisodeProgressResolver.Action {
    var playbackResumePolicy: PlaybackResumePolicy {
        switch self {
        case .resume: .automatic
        case .play, .restart: .fromStart
        }
    }
}
