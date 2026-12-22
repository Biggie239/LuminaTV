import SwiftUI

// B-998: Text auf einem Szenenbild trägt einen Lichthof statt eines Schleiers über dem Bild. Die Werte stehen in
// `TextHalo` (`ImageFade.swift`), hier nur die Anbindung an die Ansichten.

extension EnvironmentValues {
    /// **Steht der Text auf einem gezeichneten Szenenbild?** Die Bühnen setzen es nur, wenn das Bild tatsächlich füllt;
    /// Plakat, Rückfall und „ohne Bild“ behalten den Auslauf und die gewohnten Textfarben.
    @Entry public var textOnImage = false
}

extension DesignTokens {
    /// Sekundärtext, auf einem Szenenbild aber in Text primär: Der Lichthof allein trägt Grau nicht sicher (B-998).
    public static func stageSecondaryText(for scheme: ColorScheme, onImage: Bool) -> Color {
        onImage ? primaryText(for: scheme) : secondaryText(for: scheme)
    }
}

/// Der Lichthof um eine Zeile, nur wenn `textOnImage` gilt. Je `Text` anwenden, nicht am Container: Abzeichen, Kapseln
/// und Knöpfe tragen eigene Flächen und bekommen keinen.
struct StageTextHaloModifier: ViewModifier {
    /// Unabhängig vom Bild immer zeichnen (Bedienelemente im Fußband: Seitenpunkte, Scroll-Pfeil).
    let always: Bool

    @Environment(\.textOnImage) private var textOnImage
    @Environment(\.colorScheme) private var colorScheme
    // Der Lichthof wächst mit der Schrift (Dynamic Type).
    // raster-ausnahme: Faktor der Schriftgröße (1 = Standard), keine Maßzahl
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    func body(content: Content) -> some View {
        if always || textOnImage {
            let color = DesignTokens.background(for: colorScheme)
            let layers = TextHalo.current
            content
                .shadow(color: color.opacity(layers[0].opacity), radius: layers[0].radius * scale)
                .shadow(color: color.opacity(layers[1].opacity), radius: layers[1].radius * scale)
                .shadow(color: color.opacity(layers[2].opacity), radius: layers[2].radius * scale)
        } else {
            content
        }
    }
}

extension View {
    /// Lichthof um diese Zeile, wenn sie auf einem Szenenbild steht (B-998).
    public func stageHalo() -> some View { modifier(StageTextHaloModifier(always: false)) }

    /// Lichthof unabhängig vom Bild, für Bedienelemente im Fußband der Bühne (B-998).
    public func stageHaloAlways() -> some View { modifier(StageTextHaloModifier(always: true)) }
}

/// **Das Szenenbild, das gerade wirklich zu sehen ist** (B-998): Adresse plus die Bildinstanz, die es
/// gemeldet hat. Die Bühnen schalten Lichthof und Fußband nur ein, wenn die Meldung zum aktuellen Bildauftrag gehört;
/// Platzhalter, Fehler, unlesbare Adressen und späte Rückläufe einer vorigen Instanz behalten den bisherigen Auslauf.
public struct ShownScene: Equatable, Sendable {
    public let url: URL
    public let instance: UUID

    public init(url: URL, instance: UUID) {
        self.url = url
        self.instance = instance
    }

    /// Gehört die Meldung zum Auftrag mit dieser Adresse? Eine unlesbare Adresse zeigt nie ein Szenenbild.
    public static func isShowing(_ shown: ShownScene?, requested urlString: String) -> Bool {
        guard let shown, let requested = URL(string: urlString) else { return false }
        return shown.url == requested
    }

    /// Stand nach dem Verschwinden einer Instanz: nur die eigene Meldung wird gelöscht, nie die einer neueren
    /// Instanz (auch nicht bei gleicher Adresse nach A → B → A).
    public static func afterDisappear(of instance: UUID, current: ShownScene?) -> ShownScene? {
        current?.instance == instance ? nil : current
    }
}

struct ShownSceneReporter: ViewModifier {
    let url: URL
    @Binding var shown: ShownScene?
    @State private var instance = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { shown = ShownScene(url: url, instance: instance) }
            .onDisappear { shown = ShownScene.afterDisappear(of: instance, current: shown) }
    }
}

extension View {
    /// Meldet, dass dieses Szenenbild jetzt zu sehen ist (siehe `ShownScene`).
    public func reportsShownScene(_ url: URL, in shown: Binding<ShownScene?>) -> some View {
        modifier(ShownSceneReporter(url: url, shown: shown))
    }
}
