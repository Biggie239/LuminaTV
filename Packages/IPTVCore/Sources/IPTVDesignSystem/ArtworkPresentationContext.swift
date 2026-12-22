import SwiftUI

/// **Wahl und Auflösung der Titelbild-Darstellung** (B-898 R3b).
///
/// Zwei Typen statt eines erweiterten: `ArtworkPresentationChoice` ist die gespeicherte Wahl
/// (mit „Automatisch“), `ArtworkPresentationStyle` das aufgelöste Ergebnis, das jede Maßrechnung
/// bekommt. So kann keine Maßrechnung eine unaufgelöste Wahl erhalten, und ein Vergleich
/// `style == .poster` fällt nie still auf „Szenenbild“.
public enum ArtworkPresentationChoice: String, CaseIterable, Sendable {
    /// Nach Fensterform: breiter als hoch → Szenenbild, sonst Plakat.
    case automatic
    case poster
    case backdrop
}

extension ArtworkPresentation {
    /// **Was am Ort der Auswertung bekannt sein muss** (B-898 R3b): ob „Automatisch“ hier angeboten wird,
    /// ob es hier die Vorgabe ist, und welche Form das Fenster hat. Eine Messung je Fenster
    /// (`AppRootView`), über die Umgebung an Startseite, Detailseiten und Einstellungen gereicht —
    /// so können sich Start und Detail nie widersprechen.
    public struct Context: Equatable, Sendable {
        /// Wird „Automatisch“ hier gewählt werden können? iPad und iPhone Duo: ja.
        public var offersAutomatic: Bool
        /// Gilt ohne eigene Wahl „Automatisch“? Nur auf dem iPad.
        public var defaultsToAutomatic: Bool
        public var windowShape: WindowShape
        /// Ein **normales iPhone** (kein iPad, kein Duo)? Es bleibt außerhalb des Players im Hochformat
        /// gesperrt; wo es doch breit layoutet (hinter einem quer laufenden Player, Max quer), behält die
        /// Startseite ihr früheres Ergebnis (`HomeStageMetrics.arrangement`).
        public var isPlainPhone: Bool

        public init(
            offersAutomatic: Bool, defaultsToAutomatic: Bool, windowShape: WindowShape, isPlainPhone: Bool = false
        ) {
            self.offersAutomatic = offersAutomatic
            self.defaultsToAutomatic = defaultsToAutomatic
            self.windowShape = windowShape
            self.isPlainPhone = isPlainPhone
        }

        /// **Der Kontext eines Fensters aus der Geräteklasse** (Nutzerentscheid 2026-11-24): „Automatisch“ wird auf
        /// dem iPad und dem iPhone Duo angeboten, nicht auf einem normalen iPhone und nicht auf dem Apple TV.
        /// Vorgabe ist es nur auf dem iPad; auf dem Duo bleibt die Vorgabe „Plakat“.
        public static func forDevice(isPad: Bool, isDuo: Bool, windowShape: WindowShape) -> Context {
            Context(
                offersAutomatic: isPad || isDuo,
                defaultsToAutomatic: isPad && ArtworkPresentation.automaticIsDefaultOnPad,
                windowShape: windowShape,
                isPlainPhone: !isPad && !isDuo
            )
        }

        /// Kein „Automatisch“, Fenster hoch: das Verhalten vor R3b. Gilt ohne Einspeisung (Vorschauen, Tests)
        /// und auf dem Apple TV (Nutzerentscheid 2026-11-24: dort wird es nicht angeboten).
        public static let fixed = Context(offersAutomatic: false, defaultsToAutomatic: false, windowShape: .tall)
    }

    /// Ist „Automatisch“ auf dem iPad die Vorgabe? Ja (B-898 R3b, Nutzerentscheid 2026-11-24): Wer nichts gewählt
    /// hat, bekommt dort die Fensterform; eine gespeicherte Wahl bleibt unangetastet.
    public static let automaticIsDefaultOnPad = true

    /// Die Wahl hinter dem Rohwert. Ist der Freigabeschalter aus, gilt immer „Szenenbild“; ein
    /// gespeichertes „automatic“ ohne Angebot zählt wie „nie gewählt“ (Backup, Startargument). Schreibt nichts.
    public static func choice(raw: String?, context: Context) -> ArtworkPresentationChoice {
        choice(raw: raw, context: context, offered: isOffered)
    }

    /// Die Matrix hinter `choice(raw:context:)`; `offered` ist injizierbar wie bei `resolve`.
    static func choice(raw: String?, context: Context, offered: Bool) -> ArtworkPresentationChoice {
        guard offered else { return .backdrop }
        if let raw, let stored = ArtworkPresentationChoice(rawValue: raw),
           stored != .automatic || context.offersAutomatic {
            return stored
        }
        // Unbelegt, ungültig oder „automatic“ ohne Angebot: die Vorgabe des Ortes.
        return context.offersAutomatic && context.defaultsToAutomatic ? .automatic : .poster
    }

    /// **Der aufgelöste Stil — die eine Auswertung für Start und Detail.** Das Startargument
    /// `-ArtworkPresentationPreview poster|backdrop` (nur DEBUG) überstimmt die Wahl für die Sitzung.
    public static func style(raw: String?, context: Context) -> ArtworkPresentationStyle {
        if let forced = ArtworkPresentationPreview.sessionRequest?.style { return forced }
        return style(raw: raw, context: context, offered: isOffered)
    }

    static func style(raw: String?, context: Context, offered: Bool) -> ArtworkPresentationStyle {
        switch choice(raw: raw, context: context, offered: offered) {
        case .poster: .poster
        case .backdrop: .backdrop
        case .automatic: context.windowShape == .wide ? .backdrop : .poster
        }
    }
}

extension EnvironmentValues {
    /// Der Kontext des Fensters, gesetzt in `AppRootView`. Ohne Einspeisung: `ArtworkPresentation.Context.fixed`.
    @Entry public var artworkContext: ArtworkPresentation.Context = .fixed
}
