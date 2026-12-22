import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Farbrollen der Leinwand-Sprache (B-898, Paket R1).
/// Die Namen der bestehenden CINÉ-Rollen bleiben, ihre Werte sind getauscht — so
/// wechselt die ganze App die Farbwelt, ohne dass Ansichten angefasst werden. Dunkel ist die
/// Vorgabe (`AppearanceMode.defaultMode`), Hell ist wählbar.
///
/// **Wärme-Regel für jeden Boden- und Flächenton:** Rot > Grün > Blau, Abstand von Rot zu Blau
/// zwischen 6 und 15 (in 0–255). Reines Weiß und reines Schwarz sind damit ausgeschlossen — die
/// helle Fläche ist deshalb `#FFFDF9`. Die Kontrastwerte in den Kommentaren sind gerundet; die Tests
/// rechnen mit dem ungerundeten Wert gegen die Mindestgrenze.
public enum DesignTokens {
    // MARK: - Böden und Flächen

    /// Boden: Dunkel `#15120F`, Hell `#F6F4F0` (neutrales Warmweiß, keine CINÉ-Creme mehr).
    public static func background(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0x15120F) : Color(designHex: 0xF6F4F0)
    }

    /// Fläche (Chips, Sekundärknöpfe, Blätter, Formulare, Karten-Fond): Dunkel `#2A2520`,
    /// Hell `#FFFDF9` (warmes Weiß, Rot-Blau-Abstand 6).
    public static func elevatedBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0x2A2520) : Color(designHex: 0xFFFDF9)
    }

    /// Fläche 2 (Platzhalter, Kreise, gedrückter Zustand): Dunkel `#3A332B`, Hell `#ECE8E2`.
    public static func surface2(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0x3A332B) : Color(designHex: 0xECE8E2)
    }

    /// Chip- und Sekundärknopf-Fläche — opak, dieselbe Rolle wie `elevatedBackground(for:)`.
    /// Abdunkeln läuft über Rollen, nie über Deckkraft.
    public static func chipFill(for scheme: ColorScheme) -> Color {
        elevatedBackground(for: scheme)
    }

    /// Trennlinie (Zierde, kein Träger von Information): Dunkel `#2A2520`, Hell `#DDD8D0`.
    public static func separator(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0x2A2520) : Color(designHex: 0xDDD8D0)
    }

    /// Funktionale Kontur eines Bedienelements oder einer Zellgrenze (Nicht-Text-Kontrast, WCAG 1.4.11):
    /// mindestens 3:1 gegen Boden UND Fläche in beiden Modi. Dunkel `#8A8175`, Hell `#7F776C`.
    /// Die `separator(for:)`-Trennlinie bleibt Zierde und dafür zu leise (dunkel gleich der Fläche).
    public static func controlOutline(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0x8A8175) : Color(designHex: 0x7F776C)
    }

    // MARK: - Text

    /// Text primär: Dunkel `#F5EFE6` (16,3:1 auf Boden), Hell `#1C1814` (16,1:1 auf Boden).
    public static func primaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0xF5EFE6) : Color(designHex: 0x1C1814)
    }

    /// Text sekundär: Dunkel `#CFC6BA` (11,1:1 auf Boden), Hell `#5C544B` (6,8:1 auf Boden).
    public static func secondaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0xCFC6BA) : Color(designHex: 0x5C544B)
    }

    /// Text tertiär (Vergangenes, Nebensächliches): Dunkel `#A89F94` (7,2:1 auf Boden),
    /// Hell `#6E665D` (5,1:1 auf Boden). Auf Fläche 2 bleibt er über 4,5:1.
    public static func tertiaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0xA89F94) : Color(designHex: 0x6E665D)
    }

    /// Scheme-abhängiger Akzent als Text oder Symbol: Dunkel `#FFB54D` (10,6:1 auf Boden), Hell
    /// kräftig-erdig `#A04E00` (5,3:1 auf Boden) — behält Farbton und Sättigung von Amber, nur dunkler.
    public static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0xFFB54D) : Color(designHex: 0xA04E00)
    }

    /// Akzent als **dynamische** Tint-Farbe (B-925). Anders als `accent(for:)` hängt sie nicht an einem
    /// gelesenen `ColorScheme`-Wert, sondern wird dort aufgelöst, wo sie gezeichnet wird: SwiftUI
    /// löst sie mit der Umgebung, UIKit-gestützte Bedienelemente (Menü-Picker-Werte, Menüs) mit der
    /// eigenen Trait-Collection. Ein fester Wert als `.tint` blieb dort nach einem Wechsel zur
    /// Laufzeit auf dem alten Schema stehen (Hell zeigte `#FFB54D` statt `#A04E00`). Die Werte sind
    /// dieselben wie in `accent(for:)`; ein Test hält beide gleich.
    public static var adaptiveAccent: Color {
        #if canImport(UIKit)
        Color(uiColor: UIColor { traits in
            UIColor(accent(for: traits.userInterfaceStyle == .dark ? .dark : .light))
        })
        #else
        accent(for: .dark)
        #endif
    }

    /// Statusrot je Modus: Dunkel `#FF453A` (5,5:1 auf Boden; auf Flächen nur Punkt oder Linie),
    /// Hell `#B81C17` (5,9:1 auf Boden, auch als Text). Zustand nie nur über Farbe: Live ist Punkt
    /// plus Wort.
    public static func statusRed(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(designHex: 0xFF453A) : Color(designHex: 0xB81C17)
    }

    /// Scheme-unabhängiges Statusrot (Dunkel-Wert `#ff453a`) für Aufrufer ohne `ColorScheme`-Zugriff.
    /// Neue Call-Sites nutzen `statusRed(for:)`.
    public static let liveRed = Color(designHex: 0xFF453A) // #ff453a

    // MARK: - Aktion

    /// Aktionsfüllung (Abspielen, Fortschritt): `#FFB54D`, flach, kein Verlauf, in beiden Modi.
    public static let actionFill = Color(designHex: 0xFFB54D)

    /// Beschriftung auf `actionFill`: `#1A140C` (10,4:1).
    public static let onAction = Color(designHex: 0x1A140C)

    /// Gegenkachel für Senderlogos, die auf der normalen Kachel verschwänden (B-900,
    /// Nutzerentscheid 2026-11-18). **Der Parameter ist das Farbschema der Umgebung**, nicht der
    /// Ton der Kachel:
    /// - Hellmodus → dunkle Gegenkachel (`primaryText` hell) hinter weißen Logos auf durchsichtigem Grund.
    /// - Dunkelmodus → die helle Fläche (`elevatedBackground` hell) hinter schwarzen Logos auf
    ///   durchsichtigem Grund.
    public static func channelLogoContrastGround(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? elevatedBackground(for: .light)
            : primaryText(for: .light)
    }

    /// Solide Fläche der Altersfreigabe-Marke (FSK) auf dem Boden (B-841). Weiße Schrift darauf
    /// erreicht rund 6,5:1; Statusrot dunkel (#ff453a) kam mit Weiß nur auf rund 3,4:1 und taugt
    /// deshalb nicht für kleine Schrift. Bewusst NICHT durchscheinend: Eine Alterskennzeichnung soll
    /// nie blass wirken. Scheme-unabhängig.
    public static let ageRatingFill = Color(designHex: 0xB81C17) // #b81c17

    /// Vordergrundfarbe für Text/Icon auf der DEAKTIVIERTEN Aktionsfläche (`ctaDisabledFill`):
    /// Tiefbraun `#3a2005` (6,25:1). Für die aktive Aktion gilt `onAction`; Aufrufer wechseln in R2.
    public static let ctaForeground = Color(designHex: 0x3A2005) // #3a2005

    /// Fläche des DEAKTIVIERTEN Primär-CTA (B-605, Gerätebefund Apple TV 2026-07-29): entsättigtes,
    /// gedecktes Amber — solide, scheme-unabhängig, **opak**.
    ///
    /// Ersetzt das frühere Muster `.opacity(bedingung ? 1 : 0.45)` auf dem GESAMTEN Button, bei dem
    /// dunkle Schrift und abgedunkeltes Amber gegen den Boden zusammenliefen (im Dunkeln eine leere
    /// Fläche ohne Text). `#d99a4d` erreicht gegen `ctaForeground` **6,25:1** in beiden Modi, weil
    /// die Fläche opak ist. „Aus" wird über Entsättigung und Helligkeit vermittelt, nie über
    /// Deckkraft; den Zustand selbst trägt `.disabled(true)` (VoiceOver meldet „deaktiviert", das
    /// tvOS-Fokus-System überspringt den Knopf).
    public static let ctaDisabledFill = Color(designHex: 0xD99A4D) // #d99a4d

    /// **Deckkraft einer deaktivierten KARTE** (B-620, Gerätebefund Apple TV 2026-08-17) — gilt für
    /// eine erhöhte Fläche samt ihrer Schrift, die als Ganzes abblendet, wenn ein übergeordneter
    /// Schalter sie wirkungslos macht. Einzige dokumentierte Ausnahme der Regel „Abdunkeln über
    /// Rollen, nie über Deckkraft".
    ///
    /// Bei `.opacity` auf dem GESAMTEN Baum compositieren Fläche UND Schrift gegen den Boden; der
    /// Wert 0.55 hält Schrift-zu-Fläche in beiden Modi über der 3:1-Schwelle für große Schrift
    /// (`DesignTokensTests`). Den Zustand selbst trägt weiter `.disabled(true)`; die Deckkraft ist
    /// nur die sichtbare Begleitung. Ein Wert für beide Karten (Nutzerentscheid 2026-08-17).
    public static let disabledCardOpacity: Double = 0.55

    /// Fläche des Primär-CTA je nach Zustand — flaches `actionFill` aktiv, `ctaDisabledFill`
    /// deaktiviert. Seit R1 kein Verlauf mehr.
    ///
    /// `AnyShapeStyle` bleibt, damit der Rückgabetyp für Aufrufer unverändert ist.
    ///
    /// **Wichtig für Aufrufer:** Es gehört die FACHLICHE Bedingung hinein (etwa `isValid`/`canSave`),
    /// nicht ein zusätzliches `!isSubmitting`. Während des Absendens bleibt der CTA fachlich gültig
    /// und behält seine volle Fläche.
    public static func ctaFill(isEnabled: Bool) -> AnyShapeStyle {
        isEnabled ? AnyShapeStyle(actionFill) : AnyShapeStyle(ctaDisabledFill)
    }

    // MARK: - Platzhalter-Verläufe

    /// Feste Verlaufs-Palette für Karten ohne Bild (Mock-Ästhetik aus `CatalogData`), je Paar oben und unten.
    /// Die Auswahl je Titel trifft `CatalogItemMapping` (deterministisch per Seed). Die Werte stehen hier als
    /// Dezimalwerte, damit sie 1:1 den bisherigen Farben entsprechen.
    public static let placeholderGradients: [(top: Color, bottom: Color)] = [
        (Color(red: 0.76, green: 0.45, blue: 0.04), Color(red: 0.36, green: 0.17, blue: 0.04)),
        (Color(red: 0.60, green: 0.21, blue: 0.07), Color(red: 0.11, green: 0.10, blue: 0.09)),
        (Color(red: 0.62, green: 0.09, blue: 0.31), Color(red: 0.29, green: 0.05, blue: 0.16)),
        (Color(red: 0.35, green: 0.34, blue: 0.31), Color(red: 0.11, green: 0.10, blue: 0.09)),
        (Color(red: 0.75, green: 0.09, blue: 0.36), Color(red: 0.42, green: 0.06, blue: 0.20)),
        (Color(red: 0.79, green: 0.54, blue: 0.02), Color(red: 0.37, green: 0.25, blue: 0.01)),
    ]
}

extension Color {
    /// sRGB-Farbe aus einem `0xRRGGBB`-Wert — die Quelle aller Token-Farben, damit die Hex-Werte
    /// aus dem Plan 1:1 im Code stehen.
    init(designHex hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// Geräte-lokale Erscheinungsbild-Wahl (CINÉ-Redesign, B-460 Phase 7 / Mockup 3h; Vorgabe seit
/// B-898 „Dunkel“) — System folgt dem Geräte-Setting (`colorScheme == nil`), Hell/Dunkel erzwingen eine feste Vorgabe. Wird über
/// `@AppStorage` gehalten (Aufrufer: `AppEntryView` wendet `.preferredColorScheme` an, `SettingsView`
/// zeigt den Picker) — bewusst nicht über CloudKit synchronisiert (jedes Gerät hat sein eigenes
/// Display, eine geteilte Wahl ergäbe kein sinnvolles Verhalten).
public enum AppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    /// Schlüssel der `@AppStorage`-Wahl — an allen Stellen derselbe, nie ein eigenes Literal.
    public static let storageKey = "appearanceMode"

    /// Zentrale Vorgabe (B-898, Entscheid E10): Wer nie gewählt hat, startet **dunkel** — auch
    /// Bestandsnutzer nach dem Update, die bisher auf „System“ standen, ohne es je gewählt zu
    /// haben. Eine gespeicherte Wahl (auch „System“) bleibt unberührt: `@AppStorage` nutzt diese
    /// Vorgabe nur, solange kein Wert unter `storageKey` liegt.
    public static let defaultMode: AppearanceMode = .dark

    /// Liest den gespeicherten Rohwert; unbekannte Werte fallen auf die Vorgabe zurück.
    public static func resolved(fromRawValue rawValue: String) -> AppearanceMode {
        AppearanceMode(rawValue: rawValue) ?? defaultMode
    }

    public var label: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Hell"
        case .dark: "Dunkel"
        }
    }

    /// `nil` lässt `.preferredColorScheme` unverändert (folgt dem Geräte-/System-Setting).
    public var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

public enum ScreenState<Data>: Equatable where Data: Equatable {
    case loading
    case empty
    case success(Data)
    case error(String)
}

public enum AppTab: String, CaseIterable, Identifiable, Sendable {
    case home
    case films
    case series
    case liveTV
    case search
    case more
    /// Auf allen Plattformen ein eigener Tab (B-500). Vorher tvOS-only — iOS erreichte den Hub
    /// über ein Zahnrad in der Hero-Bühne, das auf dem iPad nicht reagierte.
    case settings

    public var id: String { rawValue }

    /// Einstieg für programmatische Navigation zu den Einstellungen. iOS/iPadOS führen seit
    /// B-507 über den eigenen Mehr-Hub, tvOS behält den direkten Einstellungen-Tab.
    public static func settingsEntryTab(usesMoreHub: Bool) -> AppTab {
        usesMoreHub ? .more : .settings
    }

    public var title: LocalizedStringKey {
        switch self {
        case .home: "Start"
        case .films: "Filme"
        case .series: "Serien"
        case .liveTV: "Live-TV"
        case .search: "Suchen"
        case .more: "Mehr"
        case .settings: "Einstellungen"
        }
    }

    public var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .films: "film"
        case .series: "play.tv"
        case .liveTV: "dot.radiowaves.left.and.right"
        case .search: "magnifyingglass"
        case .more: "ellipsis"
        case .settings: "gearshape"
        }
    }
}
