/// **Ob die Coverflow-Bühne sichtbar ist und ob der Rückweg-Anker Fokus nehmen darf.**
///
/// Zwei Fragen, absichtlich getrennt. Ein gemeinsames Flag hat den unsichtbaren Anker genau
/// dann abgeschaltet, wenn die Bühne wieder aufklappt — in dem Moment braucht tvOS ihn noch,
/// sonst weicht der Fokus in die Kopfleiste aus.
public enum CoverflowStagePresentation: Equatable, Sendable {
    /// Bühne offen, Raster darunter. Der Anker gehört nicht in den Fokusweg.
    case expanded
    /// Runter wurde erkannt, die erste Karte hat den Fokus aber noch nicht.
    case collapsing
    /// Bühne weggeklappt. Nur der Anker bringt den Fokus zurück.
    case collapsed
    /// Der Anker hat den Fokus; die Bühne klappt auf und darf ihn erst übernehmen, wenn sie
    /// wirklich fokussiert ist.
    case expanding

    /// Die Bühne nimmt Höhe und darf getroffen werden — in jedem Zustand außer vollständig
    /// weggeklappt.
    public var isStageVisible: Bool {
        self != .collapsed
    }

    /// Der Rückweg-Anker bleibt montiert, solange die Bühne weg ist **oder** gerade wieder
    /// aufklappt. Erst wenn die Bühne den Fokus hat, darf er verschwinden.
    public var isReturnGuideFocusable: Bool {
        self == .collapsed || self == .expanding
    }

    /// Runter von der offenen Bühne: warte auf den Fokus im Raster, bevor die Bühne wegklappt.
    public mutating func moveToContent() {
        guard self == .expanded else { return }
        self = .collapsing
    }

    /// Irgendeine Kategorienkarte hat den Fokus — nicht nur die linke der ersten Zeile.
    ///
    /// Auch aus `.expanded`: Kommt der Fokus von außen (obere Leiste, Sprachfilter) direkt auf
    /// eine Karte, wählt tvOS die geometrisch nächste Karte statt der Bühne, und der Weg über
    /// `moveToContent` findet nie statt. Regel: Hat eine Karte den Fokus, ist die Bühne zu.
    ///
    /// Und aus `.expanding`: Übernimmt die Bühne den Fokus nach dem Anker nicht, bleibt die Phase
    /// dort stehen; runter springt dann vom Anker auf eine Karte (belegt im tvOS-Simulator).
    public mutating func contentBecameFocused() {
        guard self != .collapsed else { return }
        self = .collapsed
    }

    /// Der Anker hat den Fokus. Die Bühne darf aufklappen, der Anker bleibt bis zur Übernahme.
    public mutating func requestStage() {
        guard self == .collapsed else { return }
        self = .expanding
    }

    /// Die Bühne hat den Fokus wirklich. Jetzt darf der Anker aus dem Weg.
    public mutating func stageBecameFocused() {
        guard self == .expanding else { return }
        self = .expanded
    }

    /// Wer im Inhaltsbereich gerade den Fokus hat. Karte, Anker und Bühne kommen als **ein**
    /// Wert an, weil SwiftUI sie in einem Zug meldet: Der Weg „Karte → Anker" ist so nie von
    /// „Karte → obere Leiste" zu unterscheiden, wenn man die Felder einzeln beobachtet.
    public struct FocusOwner: Equatable, Sendable {
        public var cardID: String?
        public var isReturnGuideFocused: Bool
        public var isStageFocused: Bool

        public init(cardID: String?, isReturnGuideFocused: Bool, isStageFocused: Bool) {
            self.cardID = cardID
            self.isReturnGuideFocused = isReturnGuideFocused
            self.isStageFocused = isStageFocused
        }

        /// Irgendein Ziel im Inhaltsbereich hat den Fokus.
        public var isInsideContent: Bool {
            cardID != nil || isReturnGuideFocused || isStageFocused
        }
    }

    /// Der Fokus hat sich im Inhaltsbereich bewegt. Geht er von einer Karte **nach außen** (obere
    /// Leiste, anderer Tab), während die Bühne weggeklappt ist, klappt sie auf — solange noch
    /// kein neuer Eintritt läuft. Der Weg zurück nach unten landet dann auf der Bühne: tvOS wählt
    /// beim Eintritt von außen die geometrisch nächste Karte, der 2 pt hohe Anker verliert, und
    /// ein späteres Umlenken per `FocusState` scheitert nach einem Besuch der Leiste.
    ///
    /// Eine Detailseite (`isPresentingTarget`) ist kein Weg nach außen. Alle anderen Wechsel
    /// bleiben unberührt, insbesondere `.expanding`, das einen laufenden Rückweg über den Anker
    /// beschreibt. Liefert `true`, wenn die Bühne aufgeklappt wurde.
    @discardableResult
    public mutating func focusMoved(
        from old: FocusOwner,
        to new: FocusOwner,
        isPresentingTarget: Bool
    ) -> Bool {
        guard self == .collapsed, old.cardID != nil, !new.isInsideContent, !isPresentingTarget else {
            return false
        }
        self = .expanded
        return true
    }
}
