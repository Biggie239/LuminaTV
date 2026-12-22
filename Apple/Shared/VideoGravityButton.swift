import IPTVDesignSystem
import IPTVPlayback
import SwiftUI

/// Geteilte Label-/Icon-Logik für Bildformate (B-461/B-470) — aktuelle Modus-Anzeige
/// (nicht „Ziel des nächsten Taps"), weil der Button bis zu sechs Stufen durchläuft.
enum VideoGravityLabel {
    static func text(for gravity: VideoGravity) -> LocalizedStringKey {
        switch gravity {
        case .fit: "Einpassen"
        case .fill: "Füllen"
        case .ratio16to9: "16:9"
        case .ratio4to3: "4:3"
        case .ratio21to9: "21:9"
        case .stretch: "Strecken"
        }
    }

    /// Dieselbe Formulierung als aufgelöster `String` für `UIAction.title` (tvOS).
    static func string(for gravity: VideoGravity) -> String {
        switch gravity {
        case .fit: String(localized: "Einpassen")
        case .fill: String(localized: "Füllen")
        case .ratio16to9: String(localized: "16:9")
        case .ratio4to3: String(localized: "4:3")
        case .ratio21to9: String(localized: "21:9")
        case .stretch: String(localized: "Strecken")
        }
    }

    static func symbolName(for gravity: VideoGravity) -> String {
        switch gravity {
        case .fit: "arrow.down.right.and.arrow.up.left"
        case .fill: "arrow.up.left.and.arrow.down.right"
        case .ratio16to9: "rectangle.ratio.16.to.9"
        case .ratio4to3: "rectangle.ratio.4.to.3"
        case .ratio21to9: "rectangle.landscape"
        case .stretch: "arrow.left.and.right"
        }
    }
}

/// Resize-Button für VLC- und AVKit-Pfad — tippt den Button-Zyklus weiter
/// (`nextButtonMode`), nicht den Doppeltipp-Fit/Fill-Toggle.
///
/// B-533⑤ Task 1: Icon-Frame auf 44 pt angehoben (vorher 34 pt; R9-2: Maß kommt von `PlayerChromeMetrics`) — der Button sitzt seit dieser
/// Task oben rechts im `PhonePlayerOverlay`-11a-Layout (Handoff-Vorgabe „44 pt Glass-Kreis") statt
/// unten in der alten Glass-Karten-Leiste; einziger Aufrufer (grep-bestätigt), daher gefahrlos
/// direkt hier skaliert statt eine zweite Größenvariante zu pflegen.
struct VideoGravityButton: View {
    let gravity: VideoGravity
    /// Durchmesser des Glas-Kreises (`PlayerChromeMetrics.headerButtonDiameter`).
    let diameter: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: VideoGravityLabel.symbolName(for: gravity))
                .font(.system(.body, weight: .semibold))
                .dynamicTypeSize(.large)
                .frame(width: diameter, height: diameter)
        }
        .buttonStyle(.iptvGlass)
        .foregroundStyle(PlayerChromePalette.glyph)
        .iptvGlassCircle(interactive: true)
        .accessibilityLabel(Text(VideoGravityLabel.text(for: gravity)))
        .accessibilityHint(Text("Tippen wechselt das Bildformat"))
    }
}
