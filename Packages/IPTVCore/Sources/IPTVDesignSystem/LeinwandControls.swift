import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Hilfsrechnung für Bedienelemente: Maße nach Plattform und Breite (B-898 R2, Plan 4.5).
/// Die Breitenklasse genügt (iPad im schmalen Fenster nimmt die iPhone-Maße, wie beim Raster);
/// im `ButtonStyle` steht nur die Größenklasse der Umgebung zur Verfügung.
private struct ControlSizing {
    let horizontalSizeClass: UserInterfaceSizeClass?

    var metrics: ControlMetrics {
        CardMetrics.controls(isRegularWidth: horizontalSizeClass == .regular)
    }
}

// MARK: - Primärknopf

/// Primärknopf („Abspielen“): flaches Amber ohne Verlauf, Beschriftung `onAction` (10,4:1), Kapsel,
/// Höhe aus `ControlMetrics` (48 · 56 · 64). Deaktiviert: gedecktes Amber mit `ctaForeground` (nie
/// über Deckkraft). Apple TV: Fokusring **außerhalb** mit Spalt in Bodenfarbe
/// (`iptvTvOuterFocusRing` — innen stünde Amber gegen Amber), kein Skalieren, kein
/// Schatten (Nutzerentscheid E8). `dimsFill` dimmt nur Füllung und Beschriftung, nie den Ring.
public struct PrimaryActionButtonStyle: ButtonStyle {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme
    /// Ausdrücklich gesetzte Maße (Start-Bühne: aus der Rasterklasse, `HomeStageMetrics.controls`).
    /// Ohne sie gilt die Größenklasse der Umgebung. Mit ihnen steht die Höhe **fest**, wie die
    /// Bühne sie reserviert hat.
    private let controls: ControlMetrics?
    /// Gedimmte Füllung und Beschriftung (etwa solange ein Wert noch nicht aufgelöst ist); der
    /// Fokusring bleibt voll sichtbar.
    private let dimsFill: Bool

    public init(controls: ControlMetrics? = nil, dimsFill: Bool = false) {
        self.controls = controls
        self.dimsFill = dimsFill
    }

    /// Deckkraft der gedimmten Füllung.
    public static let dimmedOpacity: Double = 0.55

    public func makeBody(configuration: Configuration) -> some View {
        let metrics = controls ?? ControlSizing(horizontalSizeClass: horizontalSizeClass).metrics
        configuration.label
            .font(TextRole.lineTitle.font)
            .foregroundStyle(isEnabled ? DesignTokens.onAction : DesignTokens.ctaForeground)
            .lineLimit(controls == nil ? nil : 1)
            .minimumScaleFactor(controls == nil ? 1 : TextRole.displayMinimumScaleFactor)
            .padding(.horizontal, CardMetrics.isTV ? Spacing.s32 : Spacing.s20)
            .modifier(ButtonHeight(height: metrics.buttonHeight, isFixed: controls != nil))
            .background(DesignTokens.ctaFill(isEnabled: isEnabled), in: Capsule())
            .opacity((configuration.isPressed ? 0.85 : 1) * (dimsFill ? Self.dimmedOpacity : 1))
            .iptvTvOuterFocusRing(Capsule(), isFocused: isFocused, scheme: colorScheme)
            .contentShape(Capsule())
    }
}

// MARK: - Sekundärknopf

/// Sekundärknopf („Details“): Fläche (`chipFill`) mit Text primär, Kapsel, gleiche Höhe wie der
/// Primärknopf. Im hellen Modus hebt sich die Fläche kaum vom Boden ab (Plan 5.1): Die Beschriftung
/// (≥ 14,5:1) trägt die Erkennbarkeit. Apple TV: Fokusring.
///
/// **Gesperrt** (`.disabled`): die Beschriftung wechselt auf Text tertiär (Rolle, keine Deckkraft), die Fläche
/// bleibt. Wie beim Primärknopf liest der Stil `isEnabled` aus der Umgebung.
///
/// **Nachbau:** `TVDialogButtonStyle` (Apple/tvOS/Settings/TVDialogButtonRow.swift) baut das Aussehen dieses Stils auf
/// dem Apple TV nach (Fläche, Kapsel, Beschriftungsfarbe, Fokusring) und ergänzt den Rand `controlOutline`. Änderungen
/// an Fläche, Farben, Maßen oder Fokusring hier müssen dort mitgezogen werden.
public struct SecondaryActionButtonStyle: ButtonStyle {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme
    /// Siehe `PrimaryActionButtonStyle.controls`.
    private let controls: ControlMetrics?

    public init(controls: ControlMetrics? = nil) {
        self.controls = controls
    }

    /// Farbe der Beschriftung: Text primär, gesperrt Text tertiär.
    public nonisolated static func labelColor(isEnabled: Bool, scheme: ColorScheme) -> Color {
        isEnabled ? DesignTokens.primaryText(for: scheme) : DesignTokens.tertiaryText(for: scheme)
    }

    public func makeBody(configuration: Configuration) -> some View {
        let metrics = controls ?? ControlSizing(horizontalSizeClass: horizontalSizeClass).metrics
        configuration.label
            .font(TextRole.lineTitle.font)
            .foregroundStyle(Self.labelColor(isEnabled: isEnabled, scheme: colorScheme))
            .lineLimit(controls == nil ? nil : 1)
            .minimumScaleFactor(controls == nil ? 1 : TextRole.displayMinimumScaleFactor)
            .padding(.horizontal, CardMetrics.isTV ? Spacing.s32 : Spacing.s20)
            .modifier(ButtonHeight(height: metrics.buttonHeight, isFixed: controls != nil))
            .background(
                configuration.isPressed
                    ? DesignTokens.surface2(for: colorScheme)
                    : DesignTokens.chipFill(for: colorScheme),
                in: Capsule()
            )
            .iptvTvFocusRing(Capsule(), isFocused: isFocused, scheme: colorScheme)
            .contentShape(Capsule())
    }
}

// MARK: - Runder Glasknopf

/// Runder Glasknopf (Zurück, Favorit, Download im Kopf): Glas gehört dem System (Plan 3, Punkt 4).
/// Durchmesser aus `ControlMetrics` (44; Apple TV 64), die Trefferfläche ist mindestens 44 × 44.
/// Apple TV: Fokusring statt Skalieren.
public struct GlassCircleButtonStyle: ButtonStyle {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let metrics = ControlSizing(horizontalSizeClass: horizontalSizeClass).metrics
        configuration.label
            .font(TextRole.lineTitle.font)
            .frame(width: metrics.glassCircle, height: metrics.glassCircle)
            .iptvGlass(.regular, in: .circle, interactive: true)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .iptvTvFocusRing(Circle(), isFocused: isFocused, scheme: colorScheme)
            .frame(minWidth: metrics.minTarget.width, minHeight: metrics.minTarget.height)
            .contentShape(Circle())
    }
}

/// Höhe eines Knopfes: Mindesthöhe (Größenklasse der Umgebung) oder, mit ausdrücklichen Maßen, eine
/// feste Höhe — die Start-Bühne hat sie für Knopfreihe, Auslauf und Seitenpunkte reserviert.
private struct ButtonHeight: ViewModifier {
    let height: CGFloat
    let isFixed: Bool

    func body(content: Content) -> some View {
        if isFixed {
            content.frame(height: height)
        } else {
            content.frame(minHeight: height)
        }
    }
}

public extension ButtonStyle where Self == PrimaryActionButtonStyle {
    static var leinwandPrimary: PrimaryActionButtonStyle { PrimaryActionButtonStyle() }

    /// Mit ausdrücklichen Maßen, unabhängig von der Systemgrößenklasse.
    static func leinwandPrimary(controls: ControlMetrics, dimsFill: Bool = false) -> PrimaryActionButtonStyle {
        PrimaryActionButtonStyle(controls: controls, dimsFill: dimsFill)
    }
}

public extension ButtonStyle where Self == SecondaryActionButtonStyle {
    static var leinwandSecondary: SecondaryActionButtonStyle { SecondaryActionButtonStyle() }

    /// Mit ausdrücklichen Maßen, unabhängig von der Systemgrößenklasse.
    static func leinwandSecondary(controls: ControlMetrics) -> SecondaryActionButtonStyle {
        SecondaryActionButtonStyle(controls: controls)
    }
}

public extension ButtonStyle where Self == GlassCircleButtonStyle {
    static var leinwandGlassCircle: GlassCircleButtonStyle { GlassCircleButtonStyle() }
}

// MARK: - Chips

/// Chip (Filter, Genre, Staffel): Kapsel, Höhe 32 (Apple TV 56) und Innenabstand 12 (Apple TV 24)
/// aus `GridMetrics.chip`. Gewählt: Text primär als Fläche, Boden als Schrift (16:1) — Auswahl ist
/// Füllung plus Ansage, nie nur Farbe (`accessibilityAddTraits(.isSelected)` setzt der Aufrufer
/// am Knopf). Kein Amber (Plan 3), kein Glas.
public struct ChipButtonStyle: ButtonStyle {
    public let isSelected: Bool

    /// Mindesthöhe der Trefferfläche auf iPhone und iPad (B-898 R5c): Der Chip ist 32 hoch, der
    /// Finger trifft auf 44 (die Kapsel liegt mittig, der Rand ist unsichtbar, aber tippbar).
    public static let hitHeight: CGFloat = Spacing.s48 - Spacing.s4

    /// Unsichtbarer Trefferrand oben und unten zu einem Chip dieser Höhe (Apple TV: keiner).
    public static func verticalHitPadding(chipHeight: CGFloat) -> CGFloat {
        max((hitHeight - chipHeight) / 2, 0)
    }

    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    public init(isSelected: Bool = false) {
        self.isSelected = isSelected
    }

    public func makeBody(configuration: Configuration) -> some View {
        let chip = GridMetrics(windowWidth: 0, isTV: CardMetrics.isTV).chip
        configuration.label
            .font(TextRole.meta.font)
            .foregroundStyle(
                isSelected
                    ? DesignTokens.background(for: colorScheme)
                    : DesignTokens.primaryText(for: colorScheme)
            )
            .padding(.horizontal, chip.inset)
            .frame(minHeight: chip.height)
            .background(
                isSelected
                    ? DesignTokens.primaryText(for: colorScheme)
                    : DesignTokens.chipFill(for: colorScheme),
                in: Capsule()
            )
            .opacity(configuration.isPressed ? 0.85 : 1)
            .iptvTvFocusRing(Capsule(), isFocused: isFocused, scheme: colorScheme)
            .padding(.vertical, Self.verticalHitPadding(chipHeight: chip.height))
            .contentShape(Rectangle())
    }
}

public extension ButtonStyle where Self == ChipButtonStyle {
    static func leinwandChip(isSelected: Bool) -> ChipButtonStyle {
        ChipButtonStyle(isSelected: isSelected)
    }
}

// MARK: - Wertungskapsel

/// Wertungskapsel (Detailkopf, Wertungsreihe): Stern, Wert und optional die Quelle in einer
/// Kapsel auf der Fläche. Der Stern ist **nicht** Amber (Plan 3: Amber nie auf Wertungssternen),
/// sondern Text sekundär. Rein darstellend; die Wertungsreihe fasst die VoiceOver-Ansage zusammen.
///
/// **Mit `logo`** (B-909 PR 3, Plan 7.2) steht das Bild des Dienstes an der Stelle des Sterns und das
/// Quellenwort entfällt; das Bild ist für VoiceOver stumm, seine Höhe wächst mit der Schriftgröße
/// (Muster `TMDBLogoView`). **Fehlt das Asset im Bundle**, zeichnet die Kapsel stattdessen den Namen des
/// Dienstes (`source`) als Wort — nachweisbar aufgelöst (`RatingLogo.isAvailable`), nicht nur „Name vorhanden“.
/// So lässt sich ein Logo durch Entfernen des Assets zurücknehmen.
public struct RatingCapsule: View {
    public let value: String
    public let source: String?
    public let logo: String?

    @Environment(\.colorScheme) private var colorScheme
    // raster-ausnahme: Logohöhe, folgt der Schrift, kein Layoutmaß. Apple TV: 28 zu 25 pt Schrift (iPhone 14 zu 13 pt).
    @ScaledMetric(relativeTo: .footnote) private var logoHeight: CGFloat = CardMetrics.isTV ? 28 : 14

    public init(value: String, source: String? = nil, logo: String? = nil) {
        self.value = value
        self.source = source
        self.logo = logo
    }

    /// Was die Kapsel an der Stelle des Sterns zeigt: das nachweislich aufgelöste Logo oder — ohne Logo oder
    /// bei fehlendem Asset — den Stern samt Quellenwort.
    enum Presentation: Equatable {
        case logo(String)
        case starAndWord(String?)
    }

    static func presentation(
        logo: String?, source: String?, isAvailable: (String) -> Bool = RatingLogo.isAvailable
    ) -> Presentation {
        if let logo, isAvailable(logo) { return .logo(logo) }
        return .starAndWord(source)
    }

    public var body: some View {
        let chip = GridMetrics(windowWidth: 0, isTV: CardMetrics.isTV).chip
        let presentation = Self.presentation(logo: logo, source: source)
        HStack(spacing: Spacing.s4) {
            if case .logo(let logoName) = presentation {
                Image(logoName, bundle: .main)
                    .resizable()
                    .scaledToFit()
                    .frame(height: logoHeight)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "star.fill")
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Text(verbatim: value)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            if case .starAndWord(let word?) = presentation {
                Text(verbatim: word)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .font(TextRole.meta.font.weight(.semibold).monospacedDigit())
        .padding(.horizontal, chip.inset)
        .frame(minHeight: chip.height)
        .background(DesignTokens.chipFill(for: colorScheme), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Löst ein Logo-Asset im App-Katalog nachweisbar auf. SwiftUI kennt keine Abfrage „gibt es dieses Bild?“;
/// die Ausnahme von der Regel „kein UIKit“ ist hier technisch notwendig und auf diese eine Abfrage begrenzt.
enum RatingLogo {
    static func isAvailable(_ name: String) -> Bool {
        #if canImport(UIKit)
        UIImage(named: name, in: .main, compatibleWith: nil) != nil
        #else
        false
        #endif
    }
}
