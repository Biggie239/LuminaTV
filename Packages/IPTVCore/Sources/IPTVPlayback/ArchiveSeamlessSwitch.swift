import Foundation
import IPTVModels

/// **Engine-Regeln für den Anschluss auf derselben Player-Instanz** (B-891 PR 3b, Plan K4b,
/// 10.1, 10.4, 12.3). Reine Logik ohne VLCKit: Die VLC-Engine füttert sie mit ihren Rohzuständen
/// und Bildzählern, entschieden wird hier — so sind die Regeln ohne Player prüfbar.
///
/// Ein Wert lebt genau ein Anschlussfenster lang: vom Medienwechsel bis zum ersten Bild des
/// neuen Mediums. Danach verwirft die Engine ihn.
public struct ArchiveSeamlessSwitch: Sendable, Equatable {
    /// VLCs Rohzustände, auf das reduziert, was die Regeln unterscheiden.
    public enum RawState: Sendable, Equatable {
        case opening
        case buffering
        case playing
        case paused
        case stopped
        case ended
        case error
        /// Die Spurliste hat sich geändert (VLCKit 3: `esAdded`). Kein Zustandswechsel — nur ein
        /// Anlass, die Spurwahl zu prüfen (B-930 D1).
        case tracksChanged
        case other
    }

    public enum Admission: Sendable, Equatable {
        /// Verarbeiten wie gewohnt.
        case process
        /// Nachzügler des alten Mediums: verwerfen, nichts davon erreicht den Zustandsstrom.
        case drop
    }

    /// Noch kein Lebenszeichen des neuen Mediums. Bis dahin stammen „Ende" und „Gestoppt" vom
    /// alten — VLCs Ereignisse lesen den aktuellen Spielerzustand nach, und der steht direkt nach
    /// dem Wechsel noch auf dem Ende des alten Mediums (12.3).
    public private(set) var awaitsOpening = true
    /// Noch kein Bild des neuen Mediums (10.1). So lange gehört auch die Stelle (`position`) des
    /// Players noch nicht sicher dem neuen Medium.
    public private(set) var awaitsPicture = true
    /// Übernahme eines vorausgeladenen Players (PR 3c): Bs Pausenmeldung aus der Vorbereitung
    /// (`:start-paused`) kann nach dem Delegatentausch noch eintreffen und gehört nicht zur
    /// Wiedergabe — bis zum ersten Lebenszeichen nach `play()` wird sie verworfen. Eine
    /// ausdrücklich gewünschte Pause entscheidet die Engine vorher selbst.
    public let dropsStalePause: Bool

    public init(dropsStalePause: Bool = false) {
        self.dropsStalePause = dropsStalePause
    }

    /// Ordnet einen Rohzustand im Fenster ein. Ein Fehler wird nie verworfen: Er gehört dem neuen
    /// Medium (das alte endete regulär), und die Sitzung fällt damit auf den Neuabruf zurück.
    public mutating func admit(_ raw: RawState) -> Admission {
        guard awaitsOpening else { return .process }
        switch raw {
        case .stopped, .ended:
            return .drop
        case .paused where dropsStalePause:
            return .drop
        case .opening, .buffering, .playing, .paused:
            awaitsOpening = false
            return .process
        case .error, .other, .tracksChanged:
            return .process
        }
    }

    /// Bildzähler des aktuellen Mediums. Zählt nur, wenn er sicher vom neuen Medium stammt
    /// (`isCurrentMedia`): Die Statistik hängt am Medienobjekt, nicht am Player.
    /// - Returns: `true` genau in dem Aufruf, der das Fenster schließt.
    public mutating func notePictures(_ displayedPictures: Int, isCurrentMedia: Bool) -> Bool {
        guard awaitsPicture, isCurrentMedia, displayedPictures > 0 else { return false }
        awaitsOpening = false
        awaitsPicture = false
        return true
    }

}

/// **Eine Pause im Archiv hält in der Engine bis zur ausdrücklichen Wiedergabe** (B-891 PR 3b,
/// Plan 10.2/12.2). VLC kann eine Pause verlieren, die vor dem Start eines Mediums
/// kommt (Öffnen nach dem Anschluss, Neuabruf, Abdeckung während des Puffers) — dann liefe Ton
/// unter der Jugendschutz-Abdeckung oder im Hintergrund. Meldet VLC trotz gehaltener Pause
/// Wiedergabe oder Puffer, pausiert die Engine erneut und verwirft die Meldung.
public struct ArchivePauseHold: Sendable, Equatable {
    public private(set) var isHeld = false

    public init() {}

    public mutating func notePauseRequest() { isHeld = true }

    /// Nur eine ausdrückliche Wiedergabe (`play()`) oder ein neues Medium (`load`) gibt frei.
    public mutating func release() { isHeld = false }

    /// Hält eine Pause bis zur ausdrücklichen Wiedergabe? Im Archiv immer; sonst (B-899) nur
    /// während des Ladens oder Puffernds — dort kann VLC die Pause beim Aufbau verlieren, und die
    /// Jugendschutz-Abdeckung oder der Hintergrund liefen mit Ton weiter. Eine Pause im laufenden
    /// Bild und eine Nutzerpause bleiben unberührt.
    public static func holdsPause(isArchive: Bool, state: PlaybackState) -> Bool {
        if isArchive { return true }
        switch state {
        case .loading, .buffering: return true
        default: return false
        }
    }

    /// `true`: Meldung verwerfen und VLC pausieren (über `PauseIntentPlan`, das `pause()` erst ab dem
    /// ersten `Playing` zulässt).
    ///
    /// **Nur `.playing`** (B-930 V2.3): Die Pufferkante ist unter 4.x Fortschrittsanzeige, kein
    /// Zustand, und löst nie ein `pause()` aus — ein `pause()` vor dem ersten `Playing` stoppt den
    /// Player (M1, Z1).
    public func requiresRepeatedPause(after raw: ArchiveSeamlessSwitch.RawState) -> Bool {
        isHeld && raw == .playing
    }
}

/// **Wann die Engine ein Standbild für den Anschluss nimmt** (B-891 PR 3b, Plan 13, R3).
///
/// M0: Am Ende einer Aufnahme baut VLC die Bildausgabe ab, der Wechsel auf derselben Instanz zeigt
/// rund 0,4 s Schwarz. Das Standbild entsteht deshalb vorher, solange es eine Bildausgabe gibt —
/// ohne sie gäbe es nichts festzuhalten. Die Restlaufzeit kommt aus Position × zugesagter Länge,
/// nicht aus VLCs Zeit (Plan 13).
public enum ArchiveFreezeFramePolicy {
    /// Restlaufzeiten, ab denen je ein Schnappschuss fällig ist; der spätere ersetzt den früheren
    /// (jüngeres Bild). Zwei statt einem: Endet die Datei etwas früher als zugesagt, gibt es
    /// trotzdem ein Bild.
    public static let captureLeadTimes: [TimeInterval] = [6, 2.5]
    /// Näher am Ende nie: Dort kann die Bildausgabe jeden Moment wegfallen.
    public static let minimumLeadTime: TimeInterval = 1

    /// Wie viele Schnappschüsse bei dieser Stelle insgesamt fällig sind (0…2). Nimmt die Engine
    /// einen, merkt sie sich diese Zahl; fällig ist ein neuer erst, wenn sie steigt.
    public static func capturesDue(
        positionFraction: Double?, promisedDuration: TimeInterval?,
        hasVideoOutput: Bool, isPlaying: Bool
    ) -> Int {
        guard hasVideoOutput, isPlaying,
              let positionFraction, positionFraction.isFinite, positionFraction > 0, positionFraction <= 1,
              let promisedDuration, promisedDuration.isFinite, promisedDuration > 0 else { return 0 }
        let remaining = (1 - positionFraction) * promisedDuration
        guard remaining >= minimumLeadTime else { return 0 }
        return captureLeadTimes.filter { remaining <= $0 }.count
    }
}
