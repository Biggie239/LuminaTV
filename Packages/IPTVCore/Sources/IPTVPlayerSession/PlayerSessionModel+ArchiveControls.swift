import Foundation
import IPTVPlayback

/// **Was die Bedienung über „von vorn" wissen muss** (B-891 PR 4, iPhone/iPad; PR 5 liest dasselbe
/// auf dem Apple TV). Ein reiner Wert ohne Uhr: „jetzt" kommt vom Aufrufer, jede Klemmung ist im
/// Test nachvollziehbar (Muster `ArchiveTimeline`).
///
/// `nil` in `PlayerSessionModel.archiveControlsState` heißt: weder Angebot noch Archiv — die
/// Bedienung sieht dann exakt aus wie vor B-891.
public struct ArchiveControlsState: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        /// Live mit Angebot: Pille „Von vorn".
        case offered
        /// Zeitversetzt: Pille „Zeitversetzt", Scrubber, Sprungknöpfe, Pille „Zurück zu Live".
        case timeShifted
    }

    public let mode: Mode
    public let programmeTitle: String
    public let programmeStart: Date
    public let programmeEnd: Date

    public init(mode: Mode, programmeTitle: String, programmeStart: Date, programmeEnd: Date) {
        self.mode = mode
        self.programmeTitle = programmeTitle
        self.programmeStart = programmeStart
        self.programmeEnd = programmeEnd
    }

    public var programmeDuration: TimeInterval {
        max(0, programmeEnd.timeIntervalSince(programmeStart))
    }

    /// Höchste erreichbare Stelle in Sekunden ab Sendungsbeginn: bis zur Live-Kante (R2/R4), nie
    /// über das Sendungsende. Rechts davon wird geklemmt (F1) — ein Zug an das rechte Ende der
    /// Zeitleiste landet so nie versehentlich in Live; dafür gibt es „Zurück zu Live".
    public func reachableOffset(now: Date) -> TimeInterval {
        let edge = now.addingTimeInterval(-ArchiveTimeline.liveEdge).timeIntervalSince(programmeStart)
        return min(max(edge, 0), programmeDuration)
    }

    /// Sprungziel geklemmt auf `0…reachableOffset`. Ungültige Werte landen am Anfang.
    public func clampedOffset(_ offset: TimeInterval, now: Date) -> TimeInterval {
        guard offset.isFinite else { return 0 }
        return min(max(offset, 0), reachableOffset(now: now))
    }

    /// Das Angebot gilt nur, solange die Sendung läuft. Zwischen Sendungsende und dem nächsten
    /// `refreshArchiveOffer()` blendet die Bedienung die Pille deshalb selbst aus.
    public func showsOffer(now: Date) -> Bool {
        mode == .offered && now < programmeEnd
    }
}

/// **Ein bestätigter Wechsel zwischen Live und zeitversetzt** — für die VoiceOver-Ansage.
///
/// Entsteht erst mit dem ersten Bild des angeforderten Versuchs, nie beim bloßen Ende des
/// Archivzustands: Fehler, Sperre, Verdrängung, Zap und Schließen beenden ihn ebenfalls, und das
/// ist keine Rückkehr zu Live. `serial` zählt jede Ansage, damit zwei gleiche
/// Ansagen nacheinander zwei Ereignisse bleiben.
public struct ArchiveAnnouncement: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case timeShifted
        case live
    }

    public let kind: Kind
    public let serial: Int
}

/// Angeforderte Ansage; `resolveAttempt` bindet „Live" an genau den Rückkehr-Versuch.
struct PendingArchiveAnnouncement {
    let kind: ArchiveAnnouncement.Kind
    let resolveAttempt: Int
}

/// Die Nähte von der Bedienung zur Sitzung. Alle Sprünge laufen hierüber, nie direkt an die
/// Engine (Plan 2.6): Nur die Sitzung weiß, ob ein Ziel in der geladenen Datei liegt.
public struct ArchiveControlActions {
    /// Stelle in der Sendung — im Takt der Bedienung gelesen (die Sitzung liest die Engine frisch).
    public let position: @MainActor () -> PlayerSessionModel.ArchivePosition?
    public let startFromBeginning: @MainActor () -> Void
    /// Absoluter Sprung (Scrubber losgelassen), Sekunden ab Sendungsbeginn.
    public let seek: @MainActor (TimeInterval) -> Void
    /// Relativer Sprung (±10, Stufen 10/30/60, VoiceOver-Regler) — baut in der Sitzung auf dem
    /// noch ausstehenden Ziel auf und klemmt dort.
    public let seekBy: @MainActor (TimeInterval) -> Void
    public let returnToLive: @MainActor () -> Void
    public let refreshOffer: @MainActor () async -> Void

    public init(
        position: @escaping @MainActor () -> PlayerSessionModel.ArchivePosition?,
        startFromBeginning: @escaping @MainActor () -> Void,
        seek: @escaping @MainActor (TimeInterval) -> Void,
        seekBy: @escaping @MainActor (TimeInterval) -> Void,
        returnToLive: @escaping @MainActor () -> Void,
        refreshOffer: @escaping @MainActor () async -> Void
    ) {
        self.position = position
        self.startFromBeginning = startFromBeginning
        self.seek = seek
        self.seekBy = seekBy
        self.returnToLive = returnToLive
        self.refreshOffer = refreshOffer
    }
}

extension PlayerSessionModel {
    /// Stelle in der Sendung. Liest die Engine bei jedem Zugriff (die Bedienung fragt im Takt).
    /// Während ein Sprung außerhalb der Datei gesammelt wird (700 ms), ist das sein Ziel — sonst
    /// sprängen Scrubber und Zeitzeile kurz auf die alte Stelle zurück.
    public var archivePosition: ArchivePosition? {
        guard let archive = archivePlayback else { return nil }
        if let target = archiveRuntime.collectedTarget {
            let duration = archive.programme.end.timeIntervalSince(archive.programme.start)
            let offset = target.timeIntervalSince(archive.programme.start)
            return ArchivePosition(offset: min(max(offset, 0), duration), programmeDuration: duration)
        }
        let inFile = archive.clock.offset(
            fraction: engine?.mediaPositionFraction, segmentDuration: archive.segment.duration,
            now: archiveNow(), isAdvancing: archive.didShowFirstImage && engine?.state == .playing
        )
        let duration = archive.programme.end.timeIntervalSince(archive.programme.start)
        let offset = archive.segment.start.addingTimeInterval(inFile).timeIntervalSince(archive.programme.start)
        return ArchivePosition(offset: min(max(offset, 0), duration), programmeDuration: duration)
    }

    /// Ob dieser Build und diese Sitzung „von vorn" überhaupt kennen (Gate, `ArchiveAccess`).
    /// `false` → die Oberfläche bekommt keine Nähte und ruft nichts.
    public var offersArchivePlayback: Bool {
        dependencies?.archive.isOffered == true
    }

    /// Anzeige-Zustand für die Bedienung: zeitversetzt vor Angebot. Ein Angebot zählt nur für den
    /// gerade laufenden Sender.
    public var archiveControlsState: ArchiveControlsState? {
        if let archive = archivePlayback {
            return ArchiveControlsState(
                mode: .timeShifted, programmeTitle: archive.programmeTitle,
                programmeStart: archive.programme.start, programmeEnd: archive.programme.end
            )
        }
        guard let offer = archiveOffer, offer.streamID == currentItem.streamID else { return nil }
        return ArchiveControlsState(
            mode: .offered, programmeTitle: offer.programmeTitle,
            programmeStart: offer.programme.start, programmeEnd: offer.programme.end
        )
    }

    /// Die Nähte zur Sitzung. Schwach gebunden: Die Bedienung kann die Sitzung nicht festhalten.
    public var archiveControlActions: ArchiveControlActions {
        ArchiveControlActions(
            position: { [weak self] in self?.archivePosition },
            startFromBeginning: { [weak self] in self?.startCurrentProgrammeFromBeginning() },
            seek: { [weak self] offset in self?.seekArchive(toOffset: offset) },
            seekBy: { [weak self] delta in self?.seekArchive(by: delta) },
            returnToLive: { [weak self] in self?.returnToLive() },
            refreshOffer: { [weak self] in await self?.refreshArchiveOffer() }
        )
    }
}

extension PlayerSessionModel.ArchivePosition {
    /// Öffentlich für den DEBUG-Prüfstand des Apple-TV-Players (B-891 PR 5), der die Bedienung ohne
    /// Sitzung mit erfundenen Werten zeigt. Liegt hier wegen des Datei-Längen-Gates von `+Archive.swift`.
    /// Eine Fabrik statt eines öffentlichen `init`: Der gleichnamige Init kollidierte mit dem
    /// modulinternen Mitgliedsinit.
    public static func fixed(offset: TimeInterval, programmeDuration: TimeInterval) -> Self {
        Self(offset: offset, programmeDuration: programmeDuration)
    }
}

// MARK: - Relativer Sprung

extension PlayerSessionModel {
    /// Relativer Sprung um `delta` Sekunden. Grundlage ist die angezeigte Stelle — und die ist
    /// während des Sammelns das ausstehende Ziel (`archivePosition`). So addieren sich schnelle
    /// Schritte auch über eine Dateigrenze (+10, +30 → +40) und ein Richtungswechsel fällt nicht
    /// hinter die Ausgangsstelle. Geklemmt an Anfang und Live-Kante wie in der Bedienung; ein
    /// Zug an die Kante bleibt damit zeitversetzt (dafür gibt es „Zurück zu Live“).
    ///
    /// Die Grundlage verfällt von selbst: Rückkehr zu Live, Fehler, Sperre, Zap und jeder neue
    /// Versuch räumen das gesammelte Ziel (`cancelArchiveWork`), ein Sprung in der Datei ebenso.
    public func seekArchive(by delta: TimeInterval) {
        guard delta.isFinite, let controls = archiveControlsState, controls.mode == .timeShifted,
              let base = archivePosition?.offset else { return }
        seekArchive(toOffset: controls.clampedOffset(base + delta, now: archiveNow()))
    }
}

// MARK: - Ansage

extension PlayerSessionModel {
    /// Die Fehleransicht „lässt sich nicht von vorn abspielen" steht (F3). Liegt hier wegen des
    /// Datei-Längen-Gates von `+Archive.swift`.
    var isArchiveFailure: Bool {
        if case .failed(.archiveUnavailable) = phase { return true }
        return false
    }

    /// Nach „Von vorn" bzw. „Zurück zu Live" (auch Sendungsende F2 und Sprung an die Live-Kante):
    /// Die Ansage wartet auf das erste Bild. `endArchivePlayback` verwirft sie.
    func armArchiveAnnouncement(_ kind: ArchiveAnnouncement.Kind) {
        archiveRuntime.pendingAnnouncement = PendingArchiveAnnouncement(kind: kind, resolveAttempt: resolveAttempt)
    }

    /// Erstes Bild eines Versuchs: Zeitversetzt zählt jedes erste Archiv-Bild, solange die Anforderung
    /// steht (ein Neuabruf vor dem ersten Bild ändert daran nichts); Live nur der Rückkehr-Versuch
    /// selbst — ein späteres „Erneut versuchen" ist keine Rückkehr mehr.
    func deliverArchiveAnnouncementIfConfirmed() {
        guard let pending = archiveRuntime.pendingAnnouncement else { return }
        switch pending.kind {
        case .timeShifted:
            guard archivePlayback != nil else { return }
        case .live:
            guard archivePlayback == nil, resolveAttempt == pending.resolveAttempt else {
                archiveRuntime.pendingAnnouncement = nil
                return
            }
        }
        archiveRuntime.pendingAnnouncement = nil
        archiveAnnouncement = ArchiveAnnouncement(kind: pending.kind, serial: (archiveAnnouncement?.serial ?? 0) + 1)
    }
}
