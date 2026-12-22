import SwiftUI

/// Bewegung der Leinwand-Sprache (B-898, Plan 5.4). Es gibt kein Parallax, keine Trailer und keine
/// Dauerbewegung außer der Fortschrittsanzeige laufender Arbeit (Import, Quellenwechsel). Haptik gibt
/// es nur beim Zappen und beim Erscheinen von „Nächste Folge“ (iPhone).
public enum Motion {
    /// Fokus, Druck: 0,15 s; bei „Bewegung reduzieren“ ohne Animation.
    public static let focusPress: TimeInterval = 0.15
    /// Ein- und Ausblenden: 0,25 s; die Überblendung bleibt auch bei „Bewegung reduzieren“.
    public static let fade: TimeInterval = 0.25
    /// Bühnenwechsel: 0,4 s Überblendung.
    public static let stageCrossfade: TimeInterval = 0.4
    /// Bühnenwechsel alle 7 s (unverändert).
    public static let stageRotationInterval: TimeInterval = 7
    /// Katalog-Bühne: 4 s Standzeit (unverändert).
    public static let catalogStageInterval: TimeInterval = 4
    /// Katalog-Bühne: 0,8 s Überblendung (unverändert).
    public static let catalogStageCrossfade: TimeInterval = 0.8

    /// Fortschrittsring (B-970): eine Umdrehung des Bogens, linear.
    public static let ringRotation: TimeInterval = 2.8
    /// Fortschrittsring: Längenwechsel des Bogens im eigenen Takt, damit er sich nie an derselben
    /// Stelle dehnt.
    public static let ringBreath: TimeInterval = 2.1
    /// Fortschrittsring: Schließen zum vollen Kreis nach Erfolg (Import).
    public static let ringClose: TimeInterval = 0.4
    /// Fortschrittsring: Schließen im Quellenwechsel, kürzer, weil „bereit“ nur rund 0,6 s steht.
    public static let ringCloseShort: TimeInterval = 0.3
    /// Austritt des Import- und Quellenwechsel-Vollbilds: Ausblenden (B-970).
    public static let overlayExit: TimeInterval = 0.4
    /// Gestaffelter Eintritt der Inhalte im Quellenwechsel: Abstand der drei Gruppen.
    public static let staggerStep: TimeInterval = 0.04

    /// Filmstreifen im Import- und Quellenwechsel-Vollbild (B-970): ein Durchlauf des oberen und des
    /// unteren Streifens. Verschieden, damit die Streifen nie im Gleichschritt ziehen.
    public static let filmStripLoopA: TimeInterval = 40
    public static let filmStripLoopB: TimeInterval = 55
    /// Neigung der Streifen in Grad.
    public static let filmStripTilt: Double = -9
    /// Höchstens 30 Bilder pro Sekunde für die Streifen; mehr bringt bei dieser Geschwindigkeit nichts.
    public static let filmStripFrameInterval: TimeInterval = 1.0 / 30
    /// Puls des laufenden Stufenpunkts.
    public static let stagePulse: TimeInterval = 1.6

    /// Fokus und Druck; `nil` (keine Animation) bei „Bewegung reduzieren“.
    public static func focusPressAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: focusPress)
    }

    /// Ein- und Ausblenden — bleibt auch bei „Bewegung reduzieren“ erhalten.
    public static var fadeAnimation: Animation {
        .easeInOut(duration: fade)
    }

    /// Überblendung beim Bühnenwechsel.
    public static var stageCrossfadeAnimation: Animation {
        .easeInOut(duration: stageCrossfade)
    }
}
