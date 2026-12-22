import Foundation

/// **Rückweg für den Systemauftrag „Jetzt synchronisieren“** (B-905 PR 9, Plan §26, Nutzerentscheid N9-5).
///
/// `true`: Auf iPhone und iPad trägt ein `BGContinuedProcessingTask` einen per Knopf gestarteten EPG-Abruf in den
/// Hintergrund. Rückweg bei einem Gerätebefund: Konstante in einem Ein-Zeilen-PR auf `false` — dann verhält sich alles
/// exakt wie vor diesem PR (E-3: der Hintergrund beendet jeden Abruf). Gilt zusätzlich zu `EPGSourcesReleaseGate`.
public enum EPGSyncBackgroundReleaseGate {
    public static let isOfferedInThisBuild = true
}

/// **Wie weit ein Hintergrundwechsel Läufe beendet**: Der Träger entscheidet, die Koordinatoren führen aus.
/// Gemeint ist nie „ist ein Lauf getragen“, sondern **was endet**.
public enum EPGBackgroundEnd: Sendable, Equatable {
    /// Ein Träger trägt: nur nicht getragene Läufe enden; getragene bleiben.
    case uncarriedRuns
    /// Kein Träger: alle Läufe enden (der heutige Weg, E-3).
    case allRuns
}

/// **Die Zustandsmaschine des Trägers** (Plan §26.4, §26.14): reiner Wert ohne Systemzugriff. Sie kennt die Phase der App,
/// die Kennung des angemeldeten Auftrags (`registeredID`) und die des Auftrags, der den Abruf gerade trägt (`carrier`).
/// Jedes Ereignis liefert, was mit den Läufen geschehen soll.
public struct EPGBackgroundCarriage: Sendable, Equatable {
    /// Was ein Ereignis mit den Läufen macht.
    public enum Effect: Sendable, Equatable {
        /// Nichts: Die Läufe gehen weiter.
        case none
        /// Nicht getragene Läufe enden (Automatik, ungetragene Handstarts, Folgeabrufe); getragene bleiben.
        case endUncarried
        /// Alles endet — der heutige Abbruchweg (E-3).
        case endAll
    }

    public private(set) var isBackground = false
    /// Die Kennung des zuletzt angemeldeten Auftrags; gesetzt ab der Anmeldung bis zum Ende des Laufs oder Ablauf.
    public private(set) var registeredID: String?
    /// Der Auftrag, der gerade trägt (angehängt, vom System gestartet).
    public private(set) var carrier: String?

    public init() {}

    /// Die App ging in den Hintergrund: mit Träger enden nur die nicht getragenen Läufe, ohne ihn alle.
    public mutating func enterBackground() -> Effect {
        isBackground = true
        return carrier == nil ? .endAll : .endUncarried
    }

    public mutating func enterForeground() { isBackground = false }

    /// Eine Anmeldung ist hinausgegangen; ab jetzt kennt das System diese Kennung.
    public mutating func registered(_ id: String) { registeredID = id }

    /// Die Anmeldung scheiterte, oder der Auftrag wurde nie gestartet: Die Kennung gilt nicht mehr.
    public mutating func registrationFailed(_ id: String) {
        guard registeredID == id, carrier == nil else { return }
        registeredID = nil
    }

    /// Das System startete den Auftrag `id`. Angenommen wird er nur im Vordergrund, bei aktueller Kennung und solange
    /// mindestens ein Trageschein offen ist; sonst schließt der Adapter ihn sofort ab.
    public mutating func carrierAttached(_ id: String, hasLeases: Bool) -> Bool {
        guard !isBackground, registeredID == id, hasLeases else { return false }
        carrier = id
        return true
    }

    /// Der Auftrag `id` ist abgelaufen (oder der Nutzer brach in Apples Anzeige ab). Nur der Träger zählt; im Hintergrund
    /// enden dann alle Läufe, im Vordergrund geht der Lauf ungetragen weiter. Danach gilt keine Kennung mehr.
    public mutating func carrierEnded(_ id: String) -> Effect {
        guard carrier == id else {
            // Ein fremder oder veralteter Auftrag: wirkungslos. Nur eine noch nicht angehängte Kennung entfällt.
            registrationFailed(id)
            return .none
        }
        carrier = nil
        registeredID = nil
        return isBackground ? .endAll : .none
    }

    /// Der letzte Trageschein endete (AO9-3): Der Auftrag wird abgeschlossen, die Kennung gelöscht. Im Hintergrund enden
    /// danach alle Läufe — sonst startete etwa ein Abgleich im Hintergrund und fröre mit dem Abschluss ein (N9-1).
    public mutating func leasesExhausted() -> Effect {
        let hadCarrier = carrier != nil
        carrier = nil
        registeredID = nil
        return hadCarrier && isBackground ? .endAll : .none
    }
}
