import Foundation

/// **Pausenwunsch, Stummschaltung und tatsächlicher `pause()`-Befehl, getrennt geführt**
/// (B-930 D2-1, Plan V2, A2, M1). Reine Logik ohne Aufrufer.
///
/// **Der Fehler, den das verhindert (Z1/M1):** Ein `pause()` vor dem ersten `Playing` stoppt den
/// 4.x-Player (Opening, Stopping, Stopped) — und aus dem Stopp würde ein falsches Titelende.
/// Deshalb gibt es drei Größen:
/// - `pauseIntent`: der Wunsch von Nutzer oder Sitzung,
/// - `muteHold`: die Stummschaltung, die den Wunsch bis zur Pause überbrückt,
/// - `sawPlayingThisRun`: das erste `Playing` dieser Epoche wurde gesehen.
///
/// `pause()` darf nur gesendet werden, wenn `sawPlayingThisRun` gilt. Sonst bleibt es beim Wunsch
/// und der Stummschaltung; beim ersten `Playing` folgt **genau ein** `pause()`. Pufferkante und
/// `.buffering` lösen nie eine Pause aus. Nach `.failed` startet kein automatischer Pfad mehr
/// `play()` oder einen Neuansatz.
public struct PauseIntentPlan: Sendable, Equatable {
    /// Welcher Befehl an VLC jetzt zulässig ist.
    public enum Command: Sendable, Equatable {
        /// `player.pause()` jetzt.
        case pauseNow
        /// Nichts senden; stumm halten, beim ersten `Playing` pausieren.
        case pauseOnFirstPlaying
        /// `player.stop()` statt `pause()` (nach Aufgeben, V2.4).
        case stop
        /// Kein Befehl.
        case never
    }

    /// Antwort auf eine ausdrückliche Wiedergabe (`play()`).
    public struct ResumeAction: Sendable, Equatable {
        public let playAllowed: Bool
        /// Die Stummschaltung dieses Plans wieder aufheben.
        public let unmute: Bool
    }

    /// Wie ein Lauf beginnt.
    public enum RunOrigin: Sendable, Equatable {
        /// Neues Medium auf ausdrücklichen Wunsch (`load`): vergisst Wunsch, Stumm und Fehler.
        case load
        /// Übernahme, Wiederanlauf nach Stillstand oder Neuansatz: Der Wunsch bleibt.
        case automatic
    }

    public enum RunStart: Sendable, Equatable {
        /// Normal öffnen.
        case open
        /// Stumm öffnen und beim ersten `Playing` pausieren — nie mit `:start-paused` (V2.5: Die
        /// Uhr läuft dabei weiter, D0b 4b).
        case openMutedPauseOnFirstPlaying
        /// Nach `.failed` startet kein automatischer Pfad.
        case refused
    }

    public private(set) var pauseIntent = false
    public private(set) var muteHold = false
    public private(set) var sawPlayingThisRun = false
    public private(set) var hasFailed = false

    public init() {}

    /// Pause gewünscht (Nutzer, Sitzung, Abdeckung). `holdMute`: Auch bei bereits laufendem Bild
    /// stumm halten (Archiv).
    public mutating func requestPause(holdMute: Bool = false) -> Command {
        guard !hasFailed else { return .never }
        pauseIntent = true
        if sawPlayingThisRun {
            if holdMute { muteHold = true }
            return .pauseNow
        }
        muteHold = true
        return .pauseOnFirstPlaying
    }

    /// Ausdrückliche Wiedergabe. Nach `.failed` kein `play()` — das Medium braucht ein neues `load`.
    public mutating func resume() -> ResumeAction {
        guard !hasFailed else { return ResumeAction(playAllowed: false, unmute: false) }
        let unmute = muteHold
        pauseIntent = false
        muteHold = false
        return ResumeAction(playAllowed: true, unmute: unmute)
    }

    /// Ein neuer Lauf beginnt (Epoche steigt).
    public mutating func startRun(_ origin: RunOrigin) -> RunStart {
        switch origin {
        case .load:
            self = PauseIntentPlan()
            return .open
        case .automatic:
            guard !hasFailed else { return .refused }
            sawPlayingThisRun = false
            muteHold = pauseIntent
            return pauseIntent ? .openMutedPauseOnFirstPlaying : .open
        }
    }

    /// Ein Rohzustand der aktiven Epoche. Nur das erste `Playing` mit gesetztem Wunsch ergibt
    /// `.pauseNow`; Puffern, Öffnen, ein weiteres `Playing` und Ende nie.
    public mutating func note(_ raw: ArchiveSeamlessSwitch.RawState) -> Command {
        switch raw {
        case .playing:
            let first = !sawPlayingThisRun
            sawPlayingThisRun = true
            return first && pauseIntent && !hasFailed ? .pauseNow : .never
        case .error:
            hasFailed = true
            return .never
        default:
            return .never
        }
    }

    /// Der Stillstandsschutz gibt auf (`giveUpAfterStall`): `stop()` statt `pause()`, danach kein
    /// automatischer Neuansatz mehr.
    public mutating func giveUpAfterStall() -> Command {
        hasFailed = true
        return .stop
    }

    /// Ein Sprung im pausierten Zustand bleibt pausiert (M2: kein `Playing` bis `play()`): Er
    /// darf kein `play()` auslösen. Ohne Wunsch läuft die Wiedergabe wie gewohnt weiter.
    public var seekMayCallPlay: Bool { !pauseIntent && !hasFailed }
}
