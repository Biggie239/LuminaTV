import Foundation
import IPTVModels

/// **Was der Titelstand-Leser über den Stand eines Titels sagt** (B-908 P4b, Plan §25.2, Korrekturen T1 bis T7).
///
/// Ein gelesener **Wert**, nie ein Ziel: Seite und Player-Sitzung behalten ihr Ziel (`item`). Der Wert wirkt nur an
/// zwei Schreibstellen — `TitleStandSlot.finish` (Seite, S-D) und dem synchronen Sprung im Player (S-P).
public struct TitleStandReading: Sendable, Equatable {
    public enum Title: Sendable, Equatable {
        /// Kein fremder Stand gilt (Tor zu, „alles gesperrt“, keine zweite Fassung, eigener Stand ist der
        /// jüngste, Klammerfehler): Der Aufrufer geht den Weg der Basis und liest den eigenen Stand selbst.
        case own
        /// Eine andere Fassung hat den jüngsten, nicht fertigen Stand des Titels.
        case foreign(WatchProgressSnapshot)
        /// Der jüngste Stand des Titels ist „fertig“, aber nicht der eigene: kein Fortsetzen.
        case seen
    }

    public let title: Title
    /// Der eigene Stand derselben Lesung (wie `WatchProgressRepository.progress`: `nil` bei „fertig“ oder ohne
    /// Zeile) — nur bei `.foreign` und `.seen` gefüllt, als Rückfall, wenn der fremde Stand nicht trägt.
    public let ownSnapshot: WatchProgressSnapshot?

    public init(title: Title, ownSnapshot: WatchProgressSnapshot?) {
        self.title = title
        self.ownSnapshot = ownSnapshot
    }

    public static let own = TitleStandReading(title: .own, ownSnapshot: nil)
}

/// **Die Entscheidungen über einen gelesenen Titelstand** als reine Funktionen (Plan §25.2, Entscheide E1/T2).
public enum TitleStandResolution {
    public enum Start: Sendable, Equatable {
        /// Der Titel sagt nichts Fremdes: der Basisleser des Aufrufers entscheidet.
        case baseRead
        /// Kein Fortsetzen.
        case noResume
        /// Genau dorthin springen.
        case jump(seconds: Double)
        /// Der fremde Stand trägt nicht: der eigene Stand derselben Lesung gilt (Rückfall).
        case ownStand(WatchProgressSnapshot?)
        /// B-908 P5e (K13, D5): Länge weicht um mehr als 10 % ab, Zieldauer bekannt und Position vor dem Ende —
        /// eigener Stand startet, dazu das Angebot „Bei … fortsetzen“.
        case offer(own: WatchProgressSnapshot?, atSeconds: Double)
    }

    /// Was beim ersten Bild der Fassung `playingStreamID` geschieht. **Nicht springen** (Rückfall auf den eigenen
    /// Stand), wenn die Länge um mehr als 10 % abweicht, die Zieldauer unbekannt ist oder die Position am bzw.
    /// hinter dem Zielende läge (Nutzerentscheid 2026-11-30, E1/T2). `TitleResumeDecision` erlaubt Letzteres
    /// bei unbekannter Dauer; diese Regel setzt die Grenze davor.
    public static func start(
        _ reading: TitleStandReading, playingStreamID: String, targetDuration: Double?
    ) -> Start {
        switch reading.title {
        case .own:
            return .baseRead
        case .seen:
            return .noResume
        case .foreign(let foreign):
            guard PlaybackStartDecision.resumePosition(for: foreign) != nil else { return .noResume }
            switch TitleResumeDecision.decide(
                authoritative: foreign, playingStreamID: playingStreamID, playingDuration: targetDuration
            ) {
            case .none:
                return .noResume
            case .offer(let seconds):
                guard let target = targetDuration, target.isFinite, target > 0,
                      PlaybackStartDecision.resumePosition(
                        positionSeconds: seconds, durationSeconds: target, finished: false
                      ) != nil
                else { return .ownStand(reading.ownSnapshot) }
                return .offer(own: reading.ownSnapshot, atSeconds: seconds)
            case .resume(let seconds):
                guard let target = targetDuration, target.isFinite, target > 0,
                      PlaybackStartDecision.resumePosition(
                        positionSeconds: seconds, durationSeconds: target, finished: false
                      ) != nil
                else { return .ownStand(reading.ownSnapshot) }
                return .jump(seconds: seconds)
            }
        }
    }

    /// Was beim ersten Bild einer Serienfolge geschieht (B-908 P5e, D6): dieselbe 10-%-Regel wie bei Filmen,
    /// bekannte Zieldauer, Position vor dem Ende — aber **nie ein Angebot** (`.offer` fällt auf den eigenen Stand zurück).
    public static func episodeResume(
        foreign: TitleEpisodeStand,
        sourceID: UUID,
        playingStreamID: String,
        own: WatchProgressSnapshot?,
        targetDuration: Double?
    ) -> Double? {
        let ownResume = own.flatMap(PlaybackStartDecision.resumePosition(for:))
        if let own, own.updatedAt >= foreign.updatedAt {
            return ownResume
        }
        if foreign.finished {
            return nil
        }
        let foreignSnapshot = WatchProgressSnapshot(
            streamID: foreign.streamID, sourceID: sourceID, kind: .series,
            positionSeconds: foreign.positionSeconds, durationSeconds: foreign.durationSeconds,
            updatedAt: foreign.updatedAt, finished: false,
            displayTitle: nil, episodeSeriesTitle: nil, containerExtension: nil
        )
        switch start(TitleStandReading(title: .foreign(foreignSnapshot), ownSnapshot: own), playingStreamID: playingStreamID, targetDuration: targetDuration) {
        case .jump(let seconds):
            return seconds
        case .noResume:
            return nil
        case .ownStand(let fallback), .offer(let fallback, _):
            return fallback.flatMap(PlaybackStartDecision.resumePosition(for:))
        case .baseRead:
            return ownResume
        }
    }

    /// Der Stand, den die Seite zeigt (Knopftext, Restzeit, Dialog, VoiceOver — alle aus diesem einen Wert).
    /// `own` ist der Stand der Basis (`resumeSnapshot`). Die Zieldauer kennt die Seite nur über eine eigene
    /// Zeile; ohne sie zeigt sie den fremden Stand (der Player fällt später gegebenenfalls zurück).
    public static func shown(_ reading: TitleStandReading, own: WatchProgressSnapshot?) -> WatchProgressSnapshot? {
        guard case .foreign(let foreign) = reading.title else { return reading.title == .seen ? nil : own }
        guard PlaybackStartDecision.resumePosition(for: foreign) != nil else { return nil }
        guard let own, own.durationSeconds.isFinite, own.durationSeconds > 0 else { return foreign }
        switch start(reading, playingStreamID: own.streamID, targetDuration: own.durationSeconds) {
        case .jump: return foreign
        case .ownStand, .offer: return own
        case .baseRead, .noResume: return nil
        }
    }
}

/// **Das Fach für den Titelstand einer Detailseite** (B-908 P4b, Plan §25.2, Schreibstelle S-D) — Geschwister von
/// `TitleDeckSlot`, derselbe Stempel (`TitleDeckStamp`), dieselben Regeln: `begin` zählt die Laufnummer hoch und
/// leert das Fach vor dem ersten `await`; `finish` schreibt nur für den jüngsten, nicht abgebrochenen Lauf unter
/// dem Stempel von jetzt. Dazu kommt „erledigt“: Ein Lauf, der ohne Wert endet (Lesefehler), ist erledigt — die
/// Seite zeigt dann ihren eigenen Stand, und der Knopf wird aktiv. Ein abgebrochener oder veralteter Lauf ist
/// nie erledigt.
public struct TitleStandSlot: Sendable, Equatable {
    public private(set) var run = 0
    private var stamp: TitleDeckStamp?
    private var held: TitleStandReading?
    private var settled = false

    public init() {}

    @discardableResult
    public mutating func begin(_ stamp: TitleDeckStamp) -> Int {
        run += 1
        self.stamp = stamp
        held = nil
        settled = false
        return run
    }

    /// Schließt einen Lauf ab. `result == nil` heißt Lesefehler: erledigt, ohne Wert.
    @discardableResult
    public mutating func finish(
        run: Int, now: TitleDeckStamp, result: TitleStandReading?, isCancelled: Bool
    ) -> Bool {
        guard !isCancelled, run == self.run, let stamp, stamp == now else { return false }
        held = result
        settled = true
        return true
    }

    /// Der gelesene Stand, nur unter einem Stempel, der dem des Laufs gleicht.
    public func reading(now: TitleDeckStamp) -> TitleStandReading? {
        guard let stamp, stamp == now else { return nil }
        return held
    }

    /// Ob der Lauf unter dem Stempel von jetzt erledigt ist (mit oder ohne Wert).
    public func isSettled(now: TitleDeckStamp) -> Bool {
        guard let stamp, stamp == now else { return false }
        return settled
    }
}
