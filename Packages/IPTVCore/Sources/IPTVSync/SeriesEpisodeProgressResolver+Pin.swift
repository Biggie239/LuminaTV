import Foundation

public extension SeriesEpisodeProgressResolver {
    /// **Ein festgehaltenes Knopfziel** (B-908 P5d, Plan §29.29.2 A). Die Seite setzt es nach der Weiterschauen-Vorauswahl
    /// (`.preferred`) oder der Übernahme einer Fassungswahl (`.carried`) und hält es auf den abgebildeten Ständen
    /// (Titelstand) fest — das Knopfziel springt dann nicht auf eine andere Folge, nur weil ein fremder Stand dazukam.
    enum Pin: Sendable, Equatable {
        /// Weiterschauen-Vorauswahl (B-495): genau diese Folge, auch bei „fertig“ (dann „Abspielen“).
        case preferred(streamID: String)
        /// Übernahme einer Fassungswahl (F2): für die Folge gilt der Stand; ist sie fertig, die nächste nicht beendete danach.
        case carried(Episode)
    }

    /// Wie `resolve(episodes:snapshots:)`, danach wird das Knopfziel auf den Pin gerichtet. Ohne Pin oder wenn die Folge
    /// des Pins in der Liste fehlt, ist das Ergebnis genau das von `resolve`.
    /// `.preferred` rechnet wie `applyPreferredEpisodeFocus` der Seite, `.carried` wie `retargeted`.
    static func resolve(
        episodes: [Episode], snapshots: [String: WatchProgressSnapshot], pin: Pin?
    ) -> Result {
        let base = resolve(episodes: episodes, snapshots: snapshots)
        switch pin {
        case nil:
            return base
        case .carried(let episode):
            return retargeted(base, to: episode, snapshots: snapshots)
        case .preferred(let streamID):
            guard let row = base.rows.first(where: { $0.episode.streamID == streamID }) else { return base }
            let snapshot = snapshots[streamID]
            let cta: CallToAction
            if PlaybackStartDecision.requiresChoice(for: snapshot) {
                let remaining = snapshot.flatMap {
                    $0.durationSeconds > 0 ? max($0.durationSeconds - $0.positionSeconds, 0) : nil
                }
                cta = CallToAction(episode: row.episode, action: .resume, remainingSeconds: remaining)
            } else {
                cta = CallToAction(episode: row.episode, action: .play, remainingSeconds: nil)
            }
            return Result(rows: base.rows, cta: cta, initialSeasonLabel: row.episode.seasonLabel)
        }
    }
}
