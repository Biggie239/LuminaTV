import Foundation
import IPTVSync

/// Die Fortsetzentscheidung eines Stands, solange er noch nicht in der Datenbank steht (B-907 PR 3).
/// Drei Zustände zusammen mit „kein Eintrag“ (`nil` in `EpisodeProgressChain.unsavedResume`):
/// - `.position`: ab hier fortsetzen;
/// - `.noResume`: ausdrücklich **von vorn** (Folge gesehen, Stand zu früh oder zu spät) — ein „kein Fortsetzen“
///   ist eine Entscheidung und darf nicht mit „kein Eintrag, die Datenbank entscheidet“ verwechselt werden.
enum ResumeDecision: Equatable {
    case position(TimeInterval)
    case noResume

    /// Nach derselben Regel wie `PlaybackStartDecision.resumePosition(positionSeconds:durationSeconds:finished:)`.
    init(positionSeconds: TimeInterval, durationSeconds: TimeInterval, finished: Bool) {
        let position = PlaybackStartDecision.resumePosition(
            positionSeconds: positionSeconds, durationSeconds: durationSeconds, finished: finished
        )
        self = position.map(Self.position) ?? .noResume
    }

    /// Die Sprungposition; `nil` heißt „kein Sprung“.
    var position: TimeInterval? {
        if case .position(let seconds) = self { return seconds }
        return nil
    }
}

/// **Die eine Schreibkette einer Sitzung** (B-907 PR 3).
///
/// Alle Fortschrittsschreiber der gebundenen Folgen einer Sitzung laufen der Reihe nach durch diese Kette, auch
/// über Bücher und Versuche hinweg — ein „gesehen“ eines alten Versuchs wird so nie von einem späteren
/// `reactivate` des Neustarts überholt. **Die Sitzung wartet nie auf die Kette:** Ein hängender Schreiber (etwa
/// hinter der Quellensperre) hält so weder Zustandsschleife noch Takt an. Statt zu warten, liest die Sitzung den
/// noch nicht geschriebenen Stand aus dem Speicher (`unsavedResume`).
///
/// **Restrisiken:**
/// - Schreibvorgänge laufen ohne Warten aus; endet der Prozess vorher, gehen sie verloren.
/// - `WatchProgressWriter.write` und `markFinished` verschlucken Fehler. Ein fehlgeschlagenes Schreiben entfernt
///   seinen Eintrag ebenso wie ein erfolgreiches; der Speicherstand gilt dann nicht weiter, und die Datenbank
///   entscheidet (mit dem älteren Stand).
@MainActor
final class EpisodeProgressChain {
    private struct Pending {
        let serial: Int
        let decision: ResumeDecision
    }

    /// Ende der Kette; die nächste Operation wartet darauf.
    private var tail: Task<Void, Never>?
    private var nextSerial = 0
    /// Je Folge der jüngste Stand, dessen Schreiben noch aussteht.
    private var pending: [EpisodeKey: Pending] = [:]
    /// Je Folge die Zahl aller bisher eingereihten Stände — das Lesen aus der Datenbank vergleicht sie vor und nach.
    private var revisions: [EpisodeKey: Int] = [:]
    /// Je Folge die jüngste Entscheidung, auch nach dem Schreiben (für ein Lesen, das ein Schreiben überholt hat).
    private var latest: [EpisodeKey: ResumeDecision] = [:]

    /// Reiht eine Operation ans Ende der Kette.
    func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        let previous = tail
        tail = Task {
            await previous?.value
            await operation()
        }
    }

    /// Reiht einen Fortschrittsstand ein, der die Fortsetzentscheidung `decision` hinterlässt. Der Eintrag gilt, bis
    /// geschrieben ist — und nur, solange kein neuerer Stand derselben Folge folgt.
    func enqueueWrite(
        for key: EpisodeKey, leaving decision: ResumeDecision, _ operation: @escaping @Sendable () async -> Void
    ) {
        nextSerial += 1
        let serial = nextSerial
        pending[key] = Pending(serial: serial, decision: decision)
        revisions[key, default: 0] += 1
        latest[key] = decision
        let previous = tail
        tail = Task {
            await previous?.value
            await operation()
            settle(key, serial: serial)
        }
    }

    /// `nil` genau dann, wenn für die Folge kein Schreiben aussteht.
    func unsavedResume(for key: EpisodeKey) -> ResumeDecision? {
        pending[key]?.decision
    }

    /// Zahl aller für die Folge eingereihten Stände.
    func revision(for key: EpisodeKey) -> Int {
        revisions[key, default: 0]
    }

    /// Die jüngste Entscheidung der Folge, auch wenn sie schon geschrieben ist; `nil`, wenn nie ein Stand kam.
    func latestDecision(for key: EpisodeKey) -> ResumeDecision? {
        latest[key]
    }

    /// Nur für Tests: wartet, bis alles bisher Eingereihte geschrieben ist. Die Sitzung ruft das nie.
    func flush() async {
        await tail?.value
    }

    /// Entfernt den Eintrag, wenn kein neuerer Stand derselben Folge nachkam.
    private func settle(_ key: EpisodeKey, serial: Int) {
        if pending[key]?.serial == serial { pending[key] = nil }
    }
}
