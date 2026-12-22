import SwiftUI

/// Messmarke für die Messtests am gerenderten Screen (B-898, Plan 4.9 Netz 3).
///
/// Ein markiertes Element meldet seinen Rahmen im benannten Koordinatenraum `DesignMeasure.space`.
/// Die Marke existiert **nur in Debug-Builds**: In Release ist `designMeasured(_:)` ein leerer
/// Durchreicher ohne eigene Ansicht, die Zellen tragen dort weder `GeometryReader` noch
/// Preference (Plan 9: keine Messung je Zelle im Auslieferungsstand).
public enum DesignMeasure {
    /// Name des Koordinatenraums, in dem die Rahmen gemeldet werden. Der Test legt ihn um die
    /// gemessene Ansicht (`coordinateSpace(.named(DesignMeasure.space))`).
    public static let space = "design-measure"
}

#if DEBUG
/// Gesammelte Rahmen aller markierten Elemente, nach Kennung.
public struct DesignMeasureKey: PreferenceKey {
    public static let defaultValue: [String: CGRect] = [:]

    public static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Gesammelte Texte, die markierte Elemente zeichnen, nach Kennung: Für Prüfungen, **welcher
/// Text** ein Baustein bekommen hat — der Bedienungshilfen-Baum ist im Test-Host ohne VoiceOver leer, und ein
/// gerendertes `Text` lässt sich nicht auslesen.
public struct DesignTextKey: PreferenceKey {
    public static let defaultValue: [String: String] = [:]

    public static func reduce(value: inout [String: String], nextValue: () -> [String: String]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Meldet den Text, den dieser Baustein zeichnet, unter `id` (nur Debug); `nil` meldet nichts.
    public func designReportedText(_ id: String, _ text: String?) -> some View {
        preference(key: DesignTextKey.self, value: text.map { [id: $0] } ?? [:])
    }

    /// Meldet den Rahmen dieser Ansicht unter `id` (nur Debug).
    public func designMeasured(_ id: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: DesignMeasureKey.self,
                    value: [id: proxy.frame(in: .named(DesignMeasure.space))]
                )
            }
        }
    }
}
#else
extension View {
    /// In Release ohne Wirkung.
    @inline(__always)
    public func designMeasured(_ id: String) -> some View { self }

    /// In Release ohne Wirkung.
    @inline(__always)
    public func designReportedText(_ id: String, _ text: String?) -> some View { self }
}
#endif
