import SwiftUI

/// Schriftrollen der Leinwand-Sprache (B-898, Plan 5.3). SF Pro; Werk-Titel im Inhalt stehen in
/// SF Pro Expanded, sehr fett. Titel in Systemleisten bleiben Systemschrift.
///
/// Auf iPhone und iPad gibt es keine festen Schriftgrößen in Ansichten: Jede Rolle hängt an einem
/// Textstil und wächst mit Dynamic Type. Auf dem Apple TV sind die Größen fest und nichts steht
/// unter 25 pt. Zeiten nutzen Tabellenziffern (`.monospacedDigit()` an der Zeit-Ansicht).
public enum TextRole: CaseIterable, Sendable {
    /// Titel auf Bühne und Detailkopf: höchstens 2 Zeilen, schrumpft bis 80 %.
    case display
    /// Tab-Seiten.
    case pageTitle
    /// „Weiterschauen“, Abschnitte.
    case rowTitle
    /// Laufende Sendung, Folgentitel, Knopftext.
    case lineTitle
    /// Formulare, Listen.
    case body
    /// Werkbeschreibung, Kartentitel (dort halbfett).
    case description
    /// Jahr, Laufzeit, Chips.
    case meta
    /// Überzeile „FILM“, „Danach …“ — halbfett, Versalien, gesperrt.
    case small
    /// Namen unter Besetzungskreisen.
    case mini

    /// Sollwerte einer Rolle — reine Daten, damit Tests die Tabelle aus 5.3 festnageln.
    public struct Spec: Equatable, Sendable {
        /// Nennwert auf iPhone und iPad in pt (Standard-Dynamic-Type); die Ansicht skaliert über den Textstil.
        public let touchPoints: CGFloat
        /// Fester Wert auf dem Apple TV in pt.
        public let tvPoints: CGFloat
        public let weight: Font.Weight
        public let isExpanded: Bool
        public let isUppercased: Bool
    }

    public var spec: Spec {
        switch self {
        case .display: Spec(touchPoints: 34, tvPoints: 76, weight: .heavy, isExpanded: true, isUppercased: false)
        case .pageTitle: Spec(touchPoints: 34, tvPoints: 57, weight: .bold, isExpanded: false, isUppercased: false)
        case .rowTitle: Spec(touchPoints: 20, tvPoints: 38, weight: .bold, isExpanded: false, isUppercased: false)
        case .lineTitle: Spec(touchPoints: 17, tvPoints: 29, weight: .semibold, isExpanded: false, isUppercased: false)
        case .body: Spec(touchPoints: 17, tvPoints: 29, weight: .regular, isExpanded: false, isUppercased: false)
        case .description: Spec(touchPoints: 15, tvPoints: 29, weight: .regular, isExpanded: false, isUppercased: false)
        case .meta: Spec(touchPoints: 13, tvPoints: 25, weight: .regular, isExpanded: false, isUppercased: false)
        case .small: Spec(touchPoints: 12, tvPoints: 25, weight: .semibold, isExpanded: false, isUppercased: true)
        case .mini: Spec(touchPoints: 11, tvPoints: 25, weight: .regular, isExpanded: false, isUppercased: false)
        }
    }

    /// Textstil, an dem die Rolle auf iPhone und iPad hängt (Dynamic Type).
    public var textStyle: Font.TextStyle {
        switch self {
        case .display, .pageTitle: .largeTitle
        case .rowTitle: .title3
        case .lineTitle: .headline
        case .body: .body
        case .description: .subheadline
        case .meta: .footnote
        case .small: .caption
        case .mini: .caption2
        }
    }

    /// Schrift der Rolle: auf iPhone und iPad skalierend über den Textstil, auf dem Apple TV fest.
    public func font(isTV: Bool) -> Font {
        let spec = spec
        let base: Font = isTV
            ? .system(size: spec.tvPoints, weight: spec.weight)
            : .system(textStyle, weight: spec.weight)
        return spec.isExpanded ? base.width(.expanded) : base
    }

    /// Schrift für die Plattform, für die gebaut wird.
    public var font: Font {
        #if os(tvOS)
        font(isTV: true)
        #else
        font(isTV: false)
        #endif
    }

    /// Zeilengrenze des Display-Titels.
    public static let displayLineLimit = 2
    /// Der Display-Titel schrumpft bis auf diesen Anteil seiner Größe.
    public static let displayMinimumScaleFactor: CGFloat = 0.8
    /// Laufweite der gesperrten Überzeile (`.small`), in pt.
    public static let smallTracking: CGFloat = 0.8
}
