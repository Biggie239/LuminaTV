import SwiftUI

/// Reine Regeln der Besetzungsreihe der Detailseiten (B-898 R5b, Plan R5 3.1 und 5) — die Reihe selbst
/// (`DetailCastRail`) steht in der App.
public enum DetailCastRailLayout {
    /// Stabile Kennungen für die Karten: Name plus Vorkommen dieses Namens („Alex Kim#1" für den zweiten).
    /// Zwei gleiche Namen kollidieren so nie; die Kennung hängt nicht an der Stelle, sodass eine
    /// Einfügung davor die übrigen Karten nicht neu aufbaut.
    public static func ids(forNames names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return names.map { name in
            let occurrence = seen[name, default: 0]
            seen[name] = occurrence + 1
            return "\(name)#\(occurrence)"
        }
    }

    /// Ab den Bedienungshilfe-Größen wird die Reihe eine senkrechte Liste: Ein Name unter einem
    /// 56-pt-Kreis wäre dort unlesbar.
    public static func usesVerticalList(dynamicTypeSize: DynamicTypeSize) -> Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    /// Durchmesser der Besetzungskreise nach Breitenklasse des Fensters: 56 in Klasse S, sonst 64
    /// (`ControlMetrics.castCircle`).
    public static func circleDiameter(widthClass: GridMetrics.WidthClass) -> CGFloat {
        (widthClass == .s ? ControlMetrics.phone : ControlMetrics.pad).castCircle
    }

    /// Ansage der Karte für VoiceOver: Name, bei vorhandener Rolle mit ihr.
    public static func accessibilityLabel(name: String, role: String?) -> String {
        guard let role, !role.isEmpty else { return name }
        return "\(name), \(role)"
    }
}
