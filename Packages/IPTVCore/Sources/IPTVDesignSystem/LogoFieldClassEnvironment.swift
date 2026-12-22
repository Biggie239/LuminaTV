import SwiftUI

/// Maßklasse des Logofelds einer Senderzeile (B-898 R8a-1): S unter 520 pt, sonst M —
/// **nach der gemessenen Breite** des Bildschirms, nie nach `horizontalSizeClass`. Der Bildschirm löst
/// die Klasse einmal auf und stellt sie allen Zeilen darunter bereit (`ChannelRow`, `SearchLiveRow` in der App);
/// die Zeile wählt daraus die Rolle (inklusive der Ausnahme 48 × 48 bei Bedienungshilfe-Schrift) und
/// nutzt denselben Slot für Logo, Textspalte und Trennlinie. Das Raster behält seine eigene Eingabe
/// (Rasterbreite mit Schwelle 700).
///
/// **Apple TV:** Dort gilt immer die TV-Klasse (144 × 96), unabhängig von jeder Breite — für den
/// Standardwert, `logoFieldClass(windowWidth:)` und `measuredLogoFieldClass()` an dieser einen Stelle
/// (`LogoFieldClass.forPlatform`). Damit erhalten auch die gemeinsamen `ChannelRow`-Wege auf dem
/// Apple TV (Favoriten-Live, Favoriten-Sektion der Quellenliste, generische Gruppenliste) ihr Feld.
///
/// **Vorgabe bis zur ersten Messung:** `.small` (Breite 0), auf dem Apple TV `.tv`. Die Klasse
/// wird erst über die Geometrieaktion gesetzt; ob zwischen erstem Layout und Messung ein kleineres Feld
/// sichtbar wird, ist nicht belegt.
private struct LogoFieldClassKey: EnvironmentKey {
    static let defaultValue: LogoFieldClass = .forPlatform(windowWidth: 0)
}

public extension EnvironmentValues {
    var logoFieldClass: LogoFieldClass {
        get { self[LogoFieldClassKey.self] }
        set { self[LogoFieldClassKey.self] = newValue }
    }
}

public extension View {
    /// Löst die Klasse aus einer **schon vorhandenen** Breitenmessung des Bildschirms auf.
    func logoFieldClass(windowWidth: CGFloat) -> some View {
        environment(\.logoFieldClass, .forPlatform(windowWidth: windowWidth))
    }

    /// Misst die Breite dieser Fläche einmal (`onGeometryChange`, kein `GeometryReader` je Zeile) und
    /// stellt die Klasse bereit.
    func measuredLogoFieldClass() -> some View {
        modifier(MeasuredLogoFieldClass())
    }
}

private struct MeasuredLogoFieldClass: ViewModifier {
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .logoFieldClass(windowWidth: width)
    }
}
