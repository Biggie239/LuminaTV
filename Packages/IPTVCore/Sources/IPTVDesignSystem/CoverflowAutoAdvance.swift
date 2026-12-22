/// **Wann die Coverflow-Bühne von selbst weiterschaltet** (B-800, Plan Abschnitt 3 und 6).
///
/// Der Vorgänger `HomeHeroSlideshow` entscheidet das mitten in seiner Timer-Schleife über mehrere
/// `#if os(...)`-Zweige. Für die Bühne kommen zwei Gründe dazu (Bewegung reduzieren, VoiceOver),
/// und jeder ist eine Zusage, die belegt sein muss. Als reine Funktion ist die Entscheidung
/// vollständig prüfbar, ohne auf eine Zeit zu warten.
public enum CoverflowAutoAdvance {
    /// Standzeit je Karte. Der Prototyp nennt 4 s; die Startseiten-Bühne bleibt bei ihren 7 s.
    public static let dwell: Duration = .seconds(4)

    /// Dauer des Übergangs in Sekunden. Der Prototyp nennt 0,8 s mit
    /// `cubic-bezier(0.22, 1, 0.36, 1)` — diese Kurve gibt es in SwiftUI exakt als
    /// `.timingCurve(0.22, 1, 0.36, 1, duration:)`, eine Spring-Näherung ist nicht nötig.
    public static let transitionDuration: Double = 0.8

    /// Alles, was gegen ein Weiterschalten sprechen kann. Bewusst eine Negativliste: Jedes Feld
    /// kann nur ablehnen, nie erlauben. Ein neuer Grund kommt als Feld dazu und kann die bestehende
    /// Zusage nicht versehentlich aufweichen.
    public struct Conditions: Sendable, Equatable {
        /// Anzahl der aktuell anzeigbaren Slides.
        public var slideCount: Int
        /// Systemeinstellung „Bewegung reduzieren". Schaltet die Automatik ab — von Hand blättern
        /// bleibt möglich (Nutzerentscheid 2026-09-06).
        public var reduceMotion: Bool
        /// VoiceOver läuft. Eine Bühne, die sich unter dem Cursor weiterdreht, sagt einen anderen
        /// Titel an, als ein Doppeltipp dann öffnet — deshalb ruht sie (Nutzerentscheid 2026-09-06).
        public var voiceOverRunning: Bool
        /// tvOS: Der Fokus liegt in der Bühne. Nicht unter der Nutzerin wegrotieren.
        public var focusInsideStage: Bool
        /// tvOS: Ein Dialog aus dem Teilbaum der Bühne ist offen. Der Fokus liegt dann beim Dialog,
        /// `focusInsideStage` fällt auf `false` — ohne diese zweite Bedingung liefe der Timer weiter
        /// und wechselte den Titel unter dem offenen Dialog weg.
        public var dialogPaused: Bool
        /// iOS: Ein horizontaler Wisch läuft gerade. Er darf nicht vom Timer überholt werden.
        public var horizontalDragActive: Bool
        /// tvOS-Katalog: Die Bühne ist eingeklappt und nicht zu sehen. Sie bleibt dabei montiert —
        /// ohne diesen Grund drehte sie unsichtbar weiter und animierte alle Karten samt Schatten,
        /// während darunter durch die Kategorien navigiert wird.
        public var stageHidden: Bool

        public init(
            slideCount: Int,
            reduceMotion: Bool = false,
            voiceOverRunning: Bool = false,
            focusInsideStage: Bool = false,
            dialogPaused: Bool = false,
            horizontalDragActive: Bool = false,
            stageHidden: Bool = false
        ) {
            self.slideCount = slideCount
            self.reduceMotion = reduceMotion
            self.voiceOverRunning = voiceOverRunning
            self.focusInsideStage = focusInsideStage
            self.dialogPaused = dialogPaused
            self.horizontalDragActive = horizontalDragActive
            self.stageHidden = stageHidden
        }
    }

    /// `true`, wenn die Bühne jetzt einen Platz weiterdrehen darf.
    ///
    /// Nachbedingung: Bei jedem gesetzten Ablehnungsgrund ist das Ergebnis `false`, unabhängig von
    /// allen anderen Feldern. Mit weniger als zwei Slides gibt es nichts zu drehen.
    public static func shouldAdvance(_ conditions: Conditions) -> Bool {
        guard conditions.slideCount > 1 else { return false }
        return !conditions.reduceMotion
            && !conditions.voiceOverRunning
            && !conditions.focusInsideStage
            && !conditions.dialogPaused
            && !conditions.horizontalDragActive
            && !conditions.stageHidden
    }
}
