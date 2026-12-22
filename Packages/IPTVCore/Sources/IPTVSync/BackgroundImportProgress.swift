import Foundation
import IPTVModels

/// **Ob dieser Build den Hintergrund-Import (B-894) anbietet**.
///
/// `true`: Auf iPhone und iPad meldet ein vom Nutzer gestarteter Import einen
/// `BGContinuedProcessingTask` an und läuft nach dem Verlassen der App weiter; das System zeigt
/// den Fortschritt selbst an. Rückweg bei einem Gerätebefund: Konstante in einem Ein-Zeilen-PR auf
/// `false` — dann verhält sich der Import exakt wie vor B-894.
public enum BackgroundImportReleaseGate {
    public static let isOfferedInThisBuild = true
}

/// Ob ein Import als Ersteinrichtung oder als Aktualisierung angezeigt wird (B-894, Entscheid E7).
///
/// Abgeleitet aus dem gerätelokalen Frische-Stempel (`ChannelCacheRepository.lastRefreshed`):
/// Hat dieses Gerät die Quelle schon einmal fertig importiert, ist es eine Aktualisierung. So
/// braucht keiner der Aufrufer von `ImportFlowController.start` eine eigene Kennzeichnung.
public enum BackgroundImportStartKind: Sendable, Equatable {
    case firstImport
    case refresh

    public init(lastRefreshed: Date?) {
        self = lastRefreshed == nil ? .firstImport : .refresh
    }
}

/// Fortschritt eines Import-Laufs für Apples Hintergrund-Anzeige (B-894, Weg B).
///
/// Reine Rechnung ohne Zeitbezug: Wie viele Schritte hat die laufende Quelle, welcher läuft gerade,
/// und wie viele Fortschrittseinheiten sind über die ganze Warteschlange erreicht. Die Anzeige
/// darf nie rückwärts laufen (Apple bricht Aufträge mit stehendem Fortschritt bevorzugt ab, und ein
/// fallender Ring wäre unehrlich) — deshalb rechnet sie je Quelle in festen 100 Einheiten.
public struct BackgroundImportProgress: Sendable, Equatable {
    /// Einheiten je Quelle. Fest, damit eine M3U- und eine Xtream-Quelle in derselben
    /// Warteschlange gleich viel zählen, ohne dass die Gesamtzahl vorab alle Arten kennen muss.
    public static let unitsPerSource: Int64 = 100

    /// Position der laufenden Quelle, 1-basiert.
    public private(set) var sourceIndex: Int
    /// Quellen der Warteschlange; 1 bei einem Einzelimport.
    public private(set) var sourceCount: Int
    /// Schritte der laufenden Quelle: Xtream kennt Kanäle, Filme, Serien, Programm; M3U nur
    /// Kanäle und Programm (Abschnitt 2 Punkt 3 des Plans).
    public private(set) var totalSteps: Int
    /// Abgeschlossene oder übersprungene Schritte der laufenden Quelle.
    public private(set) var completedSteps: Int
    /// Zuletzt gestartete Stufe; `nil` vor dem ersten Ereignis.
    public private(set) var currentStage: ImportStage?
    /// Bereits gemeldeter Stand beim Wechsel zur nächsten Quelle. Schrumpft die Warteschlange,
    /// weil eine Quelle gelöscht wurde, fiele die Rechnung sonst unter den gezeigten Wert.
    private var floorUnits: Int64 = 0

    public init(sourceKind: SourceKind, sourceIndex: Int = 1, sourceCount: Int = 1) {
        self.sourceCount = max(sourceCount, 1)
        self.sourceIndex = min(max(sourceIndex, 1), self.sourceCount)
        self.totalSteps = Self.steps(for: sourceKind)
        self.completedSteps = 0
        self.currentStage = nil
    }

    /// Schritte je Quellart.
    public static func steps(for kind: SourceKind) -> Int {
        switch kind {
        case .xtream: 4
        case .m3uURL, .stalker: 2
        }
    }

    /// „Schritt x von y" — der laufende Schritt, nie über die Gesamtzahl hinaus.
    public var stepNumber: Int { min(completedSteps + 1, totalSteps) }

    /// Ob die Kopfzeile „Quelle x von y" gebraucht wird.
    public var isQueue: Bool { sourceCount > 1 }

    /// Erreichte Einheiten über die ganze Warteschlange.
    public var completedUnits: Int64 {
        let fertigeQuellen = Int64(sourceIndex - 1) * Self.unitsPerSource
        let anteil = Self.unitsPerSource * Int64(completedSteps) / Int64(max(totalSteps, 1))
        return min(max(fertigeQuellen + anteil, floorUnits), totalUnits)
    }

    public var totalUnits: Int64 { Int64(sourceCount) * Self.unitsPerSource }

    /// Wendet ein Import-Ereignis an. Zwischenstände (`stageProgress`) ändern die Anzeige nicht.
    /// Doppelte Abschlussmeldungen zählen nicht doppelt über die Gesamtzahl hinaus.
    public mutating func apply(_ event: ImportProgressEvent) {
        switch event {
        case .stageStarted(let stage):
            currentStage = stage
        case .stageCompleted, .stageSkipped:
            completedSteps = min(completedSteps + 1, totalSteps)
        case .stageProgress:
            break
        }
    }

    /// Nächste Quelle der Warteschlange. `sourceCount` kann kleiner geworden sein, weil eine
    /// Quelle während des Laufs gelöscht wurde (B-616) — die Position bleibt dann innerhalb der
    /// neuen Gesamtzahl, und der Fortschritt fällt nicht.
    public mutating func advance(to sourceKind: SourceKind, sourceIndex: Int, sourceCount: Int) {
        floorUnits = completedUnits
        self.sourceCount = max(sourceCount, 1)
        self.sourceIndex = min(max(sourceIndex, 1), self.sourceCount)
        totalSteps = Self.steps(for: sourceKind)
        completedSteps = 0
        currentStage = nil
    }
}

/// Die Vordergrund-Schranke des Playlist-Imports (B-744), seit B-894 mit einer Ausnahme.
///
/// Eine im Hintergrund fertig geladene M3U-Datei wird erst verarbeitet, wenn der Nutzer die App
/// öffnet (B-744-Invariante 4) — **außer** ein vom Nutzer gestarteter Import hält gerade einen
/// `BGContinuedProcessingTask` (ADR 0011). Die Schranke sitzt nur an diesem einen Punkt; ob ein
/// laufender Import im Hintergrund weiterarbeitet, entscheidet ansonsten das System.
public enum StagedPlaylistGate {
    public static func mayProcess(inForeground: Bool, carrierActive: Bool) -> Bool {
        inForeground || carrierActive
    }
}
