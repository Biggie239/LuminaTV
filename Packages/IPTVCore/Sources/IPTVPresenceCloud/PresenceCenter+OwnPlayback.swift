import Foundation
import IPTVModels
import IPTVPresence

/// Die eigene Wiedergabe als Teil der Tätigkeit des Geräts.
extension PresenceCenter {

    /// Die eigene Wiedergabe (PR 2c: `PlaybackPresencePublisher` der App meldet sie bei Grenze 1).
    ///
    /// **Die Zuweisung geschieht atomar unter der Startfreigabe** (B-907 PR 3b, S10a): Im Körper stehen
    /// nur Vergleich und Zuweisung, der Anstoß zum Schreiben folgt danach im selben Zug. `false` heißt:
    /// Die Freigabe war widerrufen, der Zustand blieb unberührt, und niemand soll mehr anstoßen.
    /// `true` auch dann, wenn sich nichts geändert hat.
    @discardableResult
    public func setOwnPlayback(_ claim: PresenceClaim?, permit: PlaybackStartPermit) -> Bool {
        var changed = false
        let performed = permit.performIfValid {
            guard ownPlayback != claim else { return }
            ownPlayback = claim
            changed = true
        }
        if changed { ownActivityChanged() }
        return performed
    }
}
