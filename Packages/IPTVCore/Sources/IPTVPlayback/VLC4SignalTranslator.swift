import Foundation

/// **Übersetzt die Rohereignisse von VLCKit 4.x in das bestehende Rohzustands-Alphabet**
/// (B-930 D2-1, Plan V1.1, V3.2, V3.3, M2). Reine Logik ohne VLC-Import und ohne Aufrufer.
///
/// `ArchiveSeamlessSwitch`, `ArchivePauseHold` und die Archiv-Lebensläufe bleiben dadurch
/// unverändert: Sie sehen `RawState`, nicht VLC.
///
/// **Was 4.x anders macht** (D0b, M1–M5): Es gibt kein `ended`. Ein unaufgefordertes
/// `Stopping`/`Stopped` ist nur das Ende des *Wiedergabelaufs* (`Output.runEnded`) — ob der Titel
/// fertig war, urteilt erst `PlaybackEndDecision.decideRunEnd` beim Aufrufer (A1: RST, verkürztes
/// FIN und vollständiger Titel haben dieselbe Zustandsfolge). Ein `Error` kommt vor seinem
/// `Stopping`/`Stopped`; das schluckt der Übersetzer, sonst würde aus dem Fehler ein Ende. Nach
/// `buffering → 1.0` kommt kein neues `Playing` (M2) — die Pufferkante ist deshalb reiner
/// Fortschritt (`Output.bufferProgress`), nie ein Zustandswechsel und nie Anlass für `pause()`.
///
/// **Die Schutzbedingung (eine Klasse, drei Wege):** Ein Stopp-, Ende- oder Fehlersignal bestimmt
/// den Lauf nur, wenn es (1) zur aktuellen Epoche und Rolle gehört (`Stamp`), (2) belegt ist und
/// (3) danach durch das Ende-Urteil läuft. Daraus folgt der geschlossene Laufzustand:
/// - **Epoche und Rolle** (V3.2): vom Relais beim Eingang gestempelt, hier an der Schreibstelle
///   verglichen. Gilt ebenso für die Belegbefehle `lifeSignObserved` und `openingSynthesized`.
/// - **Terminal** (V1.1): Fehler, `runEnded` und eigener Stopp beenden den Lauf. Aufgehoben wird
///   das allein durch einen Startbefehl (`opened`, `ownMediaChange`), die eine neue Epoche
///   beginnen — **nie** durch ein `opening`-Ereignis.
/// - **Wechselfenster** (V3.3): Nach einem Start gilt ein unaufgeforderter Stopp erst nach echtem
///   oder ausdrücklich synthetisiertem `opening` **und** nach einem Fortschrittsbeleg, der **nach**
///   diesem Öffnen eintrifft. Ein Beleg davor stammt noch vom alten Medium und wird verworfen. Ein
///   bloßer Zustand (`playing`, `paused`) belegt nichts: `Stopping`/`Stopped` kurz nach einem
///   Medienwechsel zeigen noch den Stand des alten Mediums.
///   **Synthese (V3.4):** Der Befehl `openingSynthesized` gilt selbst als das Öffnen; er bringt
///   keinen Fortschrittsbeleg mit. Der Beleg muss danach neu eintreffen — die Engine hat ihn aus
///   Statistik und Player-Zustand ohnehin erst belegt, wenn sie synthetisiert, und meldet ihn
///   dann ausdrücklich nach.
public struct VLC4SignalTranslator: Sendable, Equatable {
    public enum Role: Sendable, Equatable {
        case active
        case standby
    }

    /// Zustand des Relais zum Zeitpunkt des Eingangs — nicht der der Verarbeitung.
    public struct Stamp: Sendable, Equatable {
        public let epoch: Int
        public let role: Role

        public init(epoch: Int, role: Role) {
            self.epoch = epoch
            self.role = role
        }
    }

    /// Befehle des Hauptaktors, **vor** dem jeweiligen Aufruf an VLC (V3.1).
    public enum Command: Sendable, Equatable {
        /// Ein neuer Lauf beginnt (load, Übernahme, Neuansatz): Epoche steigt, Zustand leer.
        case opened
        /// Der nächste `Stopping`/`Stopped` der aktuellen Epoche ist der eigene Stopp.
        case ownStop
        /// Medienwechsel auf derselben Instanz: neue Epoche, Zustand leer; Nachzügler der alten
        /// Epoche fallen am Stempel.
        case ownMediaChange
        /// Die Engine belegt, dass der Lauf dieser Epoche glaubwürdigen Fortschritt oder ein Bild
        /// hat. Trägt Epoche und Rolle: Ein verspäteter Beleg eines ersetzten Laufs gibt den neuen
        /// nie frei.
        case lifeSignObserved(Stamp)
        /// Die Engine belegt das Öffnen, obwohl `opening` ausblieb (`MissingEventRecovery`, M5b).
        /// Ebenfalls mit Stempel.
        case openingSynthesized(Stamp)
    }

    /// Die 4.x-Rohereignisse (nur Argumente, nie `isPlaying` o. Ä. — D0b Abschnitt 3).
    public enum Event: Sendable, Equatable {
        case nothingSpecial
        case opening
        case playing
        case paused
        case stopping
        case stopped
        case error
        case buffering(Float)
        case trackAdded
        case trackRemoved
        case trackUpdated
        case trackSelected
    }

    public enum Output: Sendable, Equatable {
        /// Ein Zustandswechsel im Alphabet von `ArchiveSeamlessSwitch`. Der Übersetzer liefert nie
        /// `.ended` und nie `.buffering`: Das Titelende urteilt der Aufrufer, das 4.x-Puffern ist
        /// keine Zustandskante.
        case raw(ArchiveSeamlessSwitch.RawState)
        /// Der Wiedergabelauf ist unaufgefordert zu Ende — einmal je Epoche. Kein Produkturteil:
        /// Der Aufrufer wertet `PlaybackEndDecision.decideRunEnd` aus.
        case runEnded
        /// Pufferstand 0…1, nur zur Anzeige.
        case bufferProgress(Float)
    }

    private enum Phase: Sendable, Equatable {
        /// Seit dem Start noch kein `opening`: Stopps gehören noch dem alten Medium; ein Beleg
        /// in dieser Phase wird nicht übernommen.
        case awaitingOpening
        /// `opening` gesehen oder ausdrücklich belegt, noch kein Fortschritt danach.
        case opened
        /// Fortschrittsbeleg nach dem Öffnen: Ein Stopp gilt jetzt als Lauf-Ende.
        case openedWithProgress
        /// Fehler, `runEnded` oder eigener Stopp ausgegeben. Nur ein Startbefehl löst das.
        case terminal
    }

    /// Aktuelle Epoche. Die Engine stempelt mit genau diesem Wert (`runEpoch`).
    public private(set) var activeEpoch = 0

    private var phase = Phase.awaitingOpening
    private var ownStopAnnounced = false

    public init() {}

    public mutating func apply(_ command: Command) {
        switch command {
        case .opened, .ownMediaChange:
            activeEpoch += 1
            phase = .awaitingOpening
            ownStopAnnounced = false
        case .ownStop:
            ownStopAnnounced = true
        case .lifeSignObserved(let stamp):
            // Nur nach dem Öffnen desselben Laufs: Ein früherer Beleg gehört noch dem alten Medium.
            guard isCurrentActive(stamp), phase == .opened else { return }
            phase = .openedWithProgress
        case .openingSynthesized(let stamp):
            guard isCurrentActive(stamp), phase == .awaitingOpening else { return }
            phase = .opened
        }
    }

    /// - Returns: `nil` — keine Ausgabe für den aktiven Lauf.
    public mutating func receive(_ event: Event, stamp: Stamp) -> Output? {
        // Schreibstelle: Epoche UND Rolle werden hier verglichen, nicht beim Auslöser. Danach die
        // Terminalsperre — auch vor `opening`: Das Ereignis beginnt keinen Lauf.
        guard isCurrentActive(stamp), phase != .terminal else { return nil }
        switch event {
        case .nothingSpecial:
            return .raw(.other)
        case .opening:
            if phase == .awaitingOpening { phase = .opened }
            return .raw(.opening)
        case .playing:
            return .raw(.playing)
        case .paused:
            return .raw(.paused)
        case .error:
            phase = .terminal
            return .raw(.error)
        case .stopping, .stopped:
            return stopEvent()
        case .buffering, .trackAdded, .trackRemoved, .trackUpdated, .trackSelected:
            return nonStateOutput(event)
        }
    }

    /// Puffer und Spuren sind kein Zustandswechsel: Fortschritt bzw. Anlass zum Neulesen.
    private func nonStateOutput(_ event: Event) -> Output? {
        guard case .buffering(let progress) = event else { return .raw(.tracksChanged) }
        guard progress.isFinite else { return nil }
        return .bufferProgress(min(max(progress, 0), 1))
    }

    /// Gehört der Stempel zum aktiven Lauf (Epoche **und** Rolle)? Die eine Herkunftsprüfung, die ein
    /// Aufrufer **vor jedem eigenen Schreibzugriff** auf Grund eines Ereignisses braucht (Protokoll,
    /// Zähler, Beleg-Merker): Ein Ereignis eines ersetzten Laufs oder einer Reserve ändert nichts.
    /// Sagt nichts über die Terminalsperre — die gilt erst in `receive`.
    public func accepts(_ stamp: Stamp) -> Bool {
        isCurrentActive(stamp)
    }

    private func isCurrentActive(_ stamp: Stamp) -> Bool {
        stamp.role == .active && stamp.epoch == activeEpoch
    }

    /// Der erste Stopp des Laufs. Fehler, Lauf-Ende und eigener Stopp machen den Lauf terminal
    /// (Wächter in `receive`): Das zweite `Stopping`/`Stopped` und das auf einen `Error` folgende
    /// ergeben deshalb nichts.
    private mutating func stopEvent() -> Output? {
        if ownStopAnnounced {
            phase = .terminal
            return .raw(.stopped)
        }
        // Wechselfenster: ohne belegtes Öffnen UND belegten Fortschritt ist es ein Nachzügler
        // des vorigen Mediums (V3.3, M5b).
        guard phase == .openedWithProgress else { return nil }
        phase = .terminal
        return .runEnded
    }
}
