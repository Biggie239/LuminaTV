import Foundation
import SwiftData

/// Eine weiterhin adressierbare Versuchskennung, die von einem automatischen Ersatz überholt
/// wurde (B-641).
///
/// Eigene Zeilen statt eines einzelnen Vorgängerfelds sind notwendig, weil mehrere Kaltstarts
/// nacheinander mehrere noch offene Abschlussmeldungen hinterlassen können. Die Verknüpfung ist
/// absichtlich skalar und rein lokal: Download und Filmdatei existieren nur auf diesem Gerät,
/// eine SwiftData-Beziehung oder CloudKit-Synchronisierung würde hier keine zusätzliche Wahrheit
/// schaffen.
///
/// **Wachstum:** Ein Alias entsteht nur, wenn ein automatischer Ersatz eine noch nicht terminal
/// gemeldete Kennung überholt, und verschwindet mit deren Meldung oder spätestens, wenn die Zeile
/// einen auflösenden Ausgang nimmt. Im Normalbetrieb räumt das terminale Ereignis die Kennung ab,
/// bevor überhaupt ein Alias nötig wird; es sind also die Kaltstarts im Startfenster, die zählen.
/// Deshalb gibt es hier bewusst keinen Deckel: Eine Obergrenze müsste im Zweifel den ältesten
/// Beweis verwerfen — und das ist genau der Datenverlust, gegen den diese Tabelle antritt.
@Model
public final class DownloadAttemptAlias {
    #Index<DownloadAttemptAlias>([\.downloadID], [\.attemptID])

    public var id: UUID = UUID()
    public var downloadID: UUID = UUID()
    public var attemptID: UUID = UUID()
    /// Zustand dieses Versuchs, bevor eine Altdatei zur Prüfung übernommen wurde. `nil` bezeichnet
    /// einen gewöhnlichen Alias oder — zusammen mit `awaitsTerminalEvent` — eine Abbruchbarriere;
    /// ein Wert macht ihn zum atomar wiederherstellbaren Ersatz.
    public var resumeStatusRawValue: String?
    /// Ob die Kennung beim Wiederherstellen wieder aktuell wird. Ein bereits eingetroffenes
    /// Terminalereignis kann den Schattenzustand behalten, obwohl seine Kennung verbraucht ist.
    public var resumeKeepsAttempt: Bool = false
    /// Versuchsgebundene Netzmetadaten des fortsetzbaren Ersatzes (ADR 0004).
    public var cellularSynthesized: Bool = false
    /// Die WLAN-Wartemarke gehört ebenso zum verdrängten Zustand wie seine Kennung.
    public var cellularStalled: Bool = false
    /// Ein im Schatten eingetroffener Fehler muss nach einem Kandidatenfehler denselben sichtbaren
    /// Grund ergeben wie ohne die zwischenzeitliche Dateiprüfung.
    public var failureReasonRawValue: String?
    /// Der Download ist schon entschieden, aber der verdrängte Systemauftrag noch nicht terminal.
    /// Bis zu dessen Meldung bleibt der eine Transfer-Slot dauerhaft gesperrt.
    public var awaitsTerminalEvent: Bool = false
    /// Die terminale Dateimeldung des Ersatzes ist bereits verbraucht; seine Datei wartet nur noch
    /// auf das Ergebnis des zuvor gewählten Kandidaten.
    public var stagedFileArrived: Bool = false

    public var resumeStatus: DownloadStatus? {
        get { resumeStatusRawValue.flatMap(DownloadStatus.init(rawValue:)) }
        set { resumeStatusRawValue = newValue?.rawValue }
    }

    public var failureReason: DownloadFailureReason? {
        get { failureReasonRawValue.flatMap(DownloadFailureReason.init(rawValue:)) }
        set { failureReasonRawValue = newValue?.rawValue }
    }

    public init(
        downloadID: UUID,
        attemptID: UUID,
        resumeStatus: DownloadStatus? = nil,
        resumeKeepsAttempt: Bool? = nil,
        cellularSynthesized: Bool = false,
        cellularStalled: Bool = false,
        failureReason: DownloadFailureReason? = nil,
        awaitsTerminalEvent: Bool = false,
        stagedFileArrived: Bool = false
    ) {
        self.downloadID = downloadID
        self.attemptID = attemptID
        resumeStatusRawValue = resumeStatus?.rawValue
        self.resumeKeepsAttempt = resumeKeepsAttempt ?? (resumeStatus != nil)
        self.cellularSynthesized = cellularSynthesized
        self.cellularStalled = cellularStalled
        failureReasonRawValue = failureReason?.rawValue
        self.awaitsTerminalEvent = awaitsTerminalEvent
        self.stagedFileArrived = stagedFileArrived
    }
}
