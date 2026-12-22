import SwiftUI

/// Glas-Flächen der Leinwand-Sprache (B-898, A7): reines System-Glas ohne Amber-Tönung. Die frühere
/// warme Tönung (B-460, 8 %) entfällt — Farbe gehört Aktion und Akzent, nicht dem Material.
public enum LiquidGlass {
    /// Standard glass surface — maps to design `glass()` helper.
    public static func regular(
        in shape: some InsettableShape = .capsule,
        interactive: Bool = false
    ) -> some ViewModifier {
        GlassSurfaceModifier(variant: .regular, shape: shape, interactive: interactive)
    }

    /// High-transparency glass over imagery — maps to design `glassOn()`.
    public static func clear(
        in shape: some InsettableShape = .capsule,
        interactive: Bool = false
    ) -> some ViewModifier {
        GlassSurfaceModifier(variant: .clear, shape: shape, interactive: interactive)
    }
}

private struct GlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let variant: Glass
    let shape: S
    let interactive: Bool

    func body(content: Content) -> some View {
        let glass = interactive ? variant.interactive() : variant
        content.glassEffect(glass, in: shape)
    }
}

extension View {
    public func iptvGlass(
        _ variant: Glass = .regular,
        in shape: some InsettableShape = .capsule,
        interactive: Bool = false
    ) -> some View {
        modifier(GlassSurfaceModifier(variant: variant, shape: shape, interactive: interactive))
    }

    public func iptvGlassCircle(interactive: Bool = true) -> some View {
        iptvGlass(.clear, in: .circle, interactive: interactive)
    }
}
