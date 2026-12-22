import SwiftUI

/// Fokus-bewusster Stil für runde Glas-Controls (Player: Play/Pause, Schließen) — B-208.
///
/// Dieser Stil macht Fokus in der Liquid-Glass-Optik sichtbar (leicht skaliert + aufgehellt)
/// statt einen System-Rahmen zu erzwingen. Auf iOS ist `isFocused` immer false — dort bleibt
/// nur das Druck-Feedback, das Verhalten entspricht dem bisherigen `.plain`.
///
/// **B-754 (tvOS 27, Simulatorbefund 2026-08-31):** Die urspruengliche Begruendung von B-208
/// lautete, `.plain` unterdruecke den tvOS-Fokuseffekt komplett. Das gilt auf tvOS 27 nicht
/// mehr — dort legt `.plain` umgekehrt eine kuehl-weisse Platte samt Schatten hinter den
/// fokussierten Knopf. An der Existenzberechtigung dieses Stils aendert das nichts: Er zeichnet
/// den Fokus bewusst selbst, statt sich auf System-Chrome zu verlassen, dessen Aussehen sich
/// von Version zu Version aendert. Genau diese Unabhaengigkeit ist der Grund, ihn zu behalten.
public struct IPTVGlassButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // B-423/B-419: Liquid-Glass-Buttons verlieren ohne explizite contentShape ihre
            // tippbare Fläche fast vollständig (iOS 26, dokumentierte glassEffect-Falle) —
            // Symbol-only-Labels waren am Gerät praktisch nicht treffbar. Die Trefferfläche
            // hier im Stil deckt ALLE Glas-Buttons der App ab, nicht nur einzelne Instanzen.
            .contentShape(.rect)
            .scaleEffect(isFocused ? 1.12 : 1.0)
            .brightness(isFocused ? 0.15 : 0)
            .opacity(configuration.isPressed ? 0.75 : 1.0)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

extension ButtonStyle where Self == IPTVGlassButtonStyle {
    /// Zugriff im gewohnten `.buttonStyle(.iptvGlass)`-Stil.
    public static var iptvGlass: IPTVGlassButtonStyle { IPTVGlassButtonStyle() }
}

/// Einheitlicher tvOS-Fokus für ganze Karten, Zeilen und Kapseln.
///
/// Der Standardstil kann auf tvOS bei stark gestalteten Labels nur ein inneres Symbol sichtbar
/// hervorheben. Dieser Stil arbeitet stattdessen auf dem vollständigen Button-Label: Um die
/// gesamte Trefferfläche liegt bei Fokus ein Ring. Auf iOS/iPadOS bleibt `isFocused`
/// immer `false`, der Stil verhält sich dort deshalb wie ein zurückhaltender Plain-Button mit
/// Druckfeedback.
///
/// **B-754 (Nutzerentscheid 2026-08-31):** Der Ring ist das EINZIGE Fokus-Signal. Fläche,
/// Schatten, Aufhellen und Skalieren sind entfallen — zusammen ergaben sie auf dem hellen
/// CINÉ-Boden eine weisse Platte, die über die Karte hinausragte. Wer hier wieder etwas
/// hinzufügt, baut sie Schicht für Schicht zurück.
///
/// **Warum der Ring zweifarbig ist — und warum das keine Verzierung ist.** Nacheinander sind im
/// Simulator beide Einfarb-Varianten durchgefallen, jeweils in Hell UND Dunkel geprüft: Ein rein
/// weisser Ring verschwindet im Hellmodus auf der cremefarbenen Karte (bisher verdeckte das die
/// Platte), ein reiner Akzentring verschwindet auf den amberfarbenen CTAs — dieselbe Physik, die
/// B-575 schon für die Filter-Chips entschieden hatte. Es gibt hier also keine einzelne Farbe,
/// die auf allen vier Untergründen der App steht. Der Akzentrand trägt deshalb eine schmale
/// weisse Haarlinie an seiner Innenkante: Auf Creme und Dunkel trägt der Akzentrand, auf Amber
/// die Haarlinie. Belegt an allen vier Kombinationen (Karte hell/dunkel, Amber-CTA hell/dunkel).
/// Wer eine der beiden Lagen entfernt, macht den Fokus auf einem Teil der App unsichtbar.
/// B-575 (Gerätetest tvOS): Der Fokus-Umriss ist über `Shape` parametrisiert. Vorher zeichnete der
/// Stil IMMER ein `RoundedRectangle` — um einen Kapsel-Knopf lag dadurch ein eckiger Rahmen. Der
/// Standardwert bleibt das bisherige Rechteck, damit alle bestehenden Aufrufstellen unverändert
/// aussehen; Kapsel-Knöpfe wählen über `.iptvTvFocusCapsule` den passenden Umriss.
/// Maße des tvOS-Fokusrands — öffentlich, weil Karten mit randnahen Elementen sie kennen müssen.
public enum TVFocusMetrics {
    /// Breite des weißen Fokusrands (B-575). Der Rand liegt AUF dem Kartenrand und deckt die
    /// äußersten Bildpunkte ab; wer dort etwas Sichtbares platziert (B-576: der Fortschrittsbalken
    /// der Weiterschauen-Karte), rückt um diesen Betrag ein, statt teilweise verdeckt zu werden.
    public static let borderWidth: CGFloat = Spacing.focusRing

    /// Breite der weissen Haarlinie INNERHALB des Akzentrands (B-754). Sie ist der Grund, warum
    /// der Fokus auch auf einer amberfarbenen Fläche steht, auf der der Akzentrand allein
    /// unterginge. Bewusst schmal: Sie soll den Rand trennen, nicht ihn verdoppeln.
    public static let innerHairlineWidth: CGFloat = Spacing.focusRingInnerLine

    /// Spalt in Bodenfarbe zwischen einem Amber-Knopf und seinem äußeren Fokusring. Der
    /// Ring steht so gegen den Boden statt gegen das Amber der Füllung (1:1 im Dunkelmodus).
    public static let outerRingGap: CGFloat = Spacing.s8
}

public struct IPTVTvFocusButtonStyle<Outline: InsettableShape>: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private let outline: Outline

    public init(outline: Outline) {
        self.outline = outline
    }

    public func makeBody(configuration: Configuration) -> some View {
#if os(tvOS)
        configuration.label
            .contentShape(.rect)
            // B-754 (Nutzerentscheid 2026-08-31): der Ring ist das EINZIGE Fokus-Signal.
            // Entfallen sind die weisse Flaeche (16 %), der Schlagschatten, das Aufhellen und
            // das Skalieren — zusammen lasen sie sich auf dem cremefarbenen CINÉ-Boden als
            // kuehl-weisse Platte, die deutlich ueber die Karte hinausragte.
            //
            // Zwei Lagen, weil keine einzelne Farbe auf allen Untergründen der App steht:
            // der Akzentrand für Creme und Dunkel, die weisse Haarlinie an seiner Innenkante
            // für die amberfarbenen CTAs. Begründung und Belege im Doc-Kommentar oben.
            .iptvTvFocusRing(outline, isFocused: isFocused, scheme: colorScheme)
            // B-605: Der Stil verantwortet NUR Fokus- und Druck-Chrome. Das frühere
            // `: 0.45` für `!isEnabled` blendete Fläche UND Beschriftung gemeinsam ab und
            // machte deaktivierte Amber-CTAs unlesbar (im Dunkelmodus vollständig). Wie ein
            // deaktivierter Knopf aussieht, kann nur die Aufrufstelle entscheiden — nur sie
            // kennt Schrift- und Flächenfarbe. Bewusst ersatzlos entfernt statt hinter einem
            // Standard-Flag versteckt: ein Default hätte die Fehlerklasse für jeden künftigen
            // CTA am Leben gelassen. Die eine Stelle, die das Abblenden wirklich will, setzt
            // es jetzt selbst (`TVSourceDetailScreen+Startseite`).
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
#else
        // Auf iPhone und iPad entspricht der Stil bewusst dem bisherigen neutralen Button-Verhalten.
        configuration.label
#endif
    }
}

extension ButtonStyle where Self == IPTVTvFocusButtonStyle<RoundedRectangle> {
    /// Fokus-Stil für vollflächige tvOS-Aktionen (Karten, Zeilen). Keine zusätzliche iOS-Optik.
    ///
    /// Radius 18 passt zu Kategorie-Karten, Live- und Episodenzeilen — alle sind selbst so gerundet.
    /// Karten mit ABWEICHENDER Rundung nehmen `iptvTvFocus(cornerRadius:)`.
    ///
    /// **Über Poster-Artwork ist der Ring noch nicht beurteilt (B-754).** Karten und Zeilen in
    /// den Einstellungen sind im Simulator belegt, hell wie dunkel. Die Poster-Karten der
    /// Startseite und der Kataloge liessen sich hier nicht prüfen, weil ohne eingerichtete
    /// Quelle keine Bilder da sind — das gehört in die tvOS-Geräteabnahme.
    public static var iptvTvFocus: Self {
        iptvTvFocus(cornerRadius: 18) // raster-ausnahme: Fokusring folgt dem Kartenradius der Aufrufer, kein eigener Abstand
    }

    /// B-576 (Gerätetest tvOS, 2026-07-27): Der Umriss folgt der Rundung der Karte, statt sie zu
    /// erfinden. Vorher zeichnete dieser Stil IMMER Radius 18 — auf dem Start-Bildschirm lag damit
    /// um das Poster (Radius 12) und die Weiterschauen-Karte (Radius 16) ein RUNDERER Rahmen als
    /// die Karte selbst, der ihre Ecken sichtbar anschnitt. Elemente, die ohnehin 18 sind, sahen
    /// deshalb korrekt aus — genau daran ließ sich die Ursache festmachen.
    public static func iptvTvFocus(cornerRadius: CGFloat) -> Self {
        IPTVTvFocusButtonStyle(outline: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension ButtonStyle where Self == IPTVTvFocusButtonStyle<Capsule> {
    /// Fokus-Stil für Kapsel-Knöpfe — der Umriss folgt der Pillenform statt eines Rechtecks (B-575).
    ///
    /// **Diese Form ist der Grund für die weisse Haarlinie im Ring (B-754).** Die Kapsel ist in
    /// dieser App so gut wie immer ein Amber-CTA — der Abspielen-Knopf der Detailseiten, die
    /// Startknöpfe der Einrichtung, die Pillen der Bühne. Auf deren eigener Farbe trägt allein
    /// die Haarlinie; im Simulator in Hell UND Dunkel gegengeprüft.
    public static var iptvTvFocusCapsule: Self {
        IPTVTvFocusButtonStyle(outline: Capsule())
    }
}

/// Deutlich abgegrenzter tvOS-Fokus für kompakte Filter-Pillen.
///
/// Im Unterschied zu Karten braucht eine bereits gefüllte Kapsel einen klaren Außenrand: Nur
/// Helligkeit und Skalierung gehen auf Abstand schnell unter, besonders auf dem Amber-Chip der
/// aktiven Auswahl.
///
/// B-575 (Gerätetest 2026-07-26, Produktentscheid des Users „nur den weißen Ring"): Skalierung und
/// Schlagschatten sind entfallen. Auf der hellen CINÉ-Fläche legte der Schatten (schwarz, 42 %,
/// Radius 16) einen grauen Schleier um die Pille, und das Vergrößern auf 108 % ließ die fokussierte
/// Pille an ihre Nachbarn stoßen. Der weiße Kapselring allein trägt den Fokus sichtbar genug —
/// gerade auf dem Amber-Chip, für den dieser Stil ursprünglich gebaut wurde.
///
/// **B-754 (2026-08-31):** Dieser Stil bleibt unverändert. Der Hausstil für Karten und Zeilen
/// hat bei derselben Gelegenheit Platte, Schatten, Aufhellen und Skalieren verloren und trägt
/// den Fokus nun ebenfalls allein über einen Ring. Dass hier der weisse Ring genügt, ist
/// derselbe Befund: Der Chip ist gefüllt, ein Ring in seiner eigenen Farbe ginge unter.
public struct IPTVTvChipFocusButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
#if os(tvOS)
        configuration.label
            .contentShape(.capsule)
            .overlay {
                Capsule()
                    .strokeBorder(.white.opacity(isFocused ? 0.96 : 0), lineWidth: 4)
            }
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
#else
        configuration.label
#endif
    }
}

/// Fokus-Stil für die Zeitleiste im tvOS-Player (B-575, Gerätetest 2026-07-26).
///
/// Die Leiste ist über ihre volle Breite EIN Button. Ein Umriss darum zog deshalb einen weißen
/// Rahmen quer über den ganzen Bildschirm — Produktentscheid des Users: „Fokus nur auf der
/// Scrubber-Pille, nicht auf der kompletten Leiste". Dieser Stil zeichnet daher bewusst KEIN
/// eigenes Chrome; den Fokus trägt allein der Knopf, der `\.isFocused` aus der Umgebung liest
/// (`isFocused` gilt im gesamten Teilbaum des fokussierten Buttons, also auch im Label).
public struct IPTVTvScrubberFocusButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

extension ButtonStyle where Self == IPTVTvScrubberFocusButtonStyle {
    /// Ringloser Fokus-Stil für die Player-Zeitleiste — das Signal trägt der Knopf selbst.
    public static var iptvTvScrubberFocus: IPTVTvScrubberFocusButtonStyle {
        IPTVTvScrubberFocusButtonStyle()
    }
}

extension ButtonStyle where Self == IPTVTvChipFocusButtonStyle {
    /// Fokus-Stil für tvOS-Filter-Pillen. Keine zusätzliche iOS-Optik.
    public static var iptvTvChipFocus: IPTVTvChipFocusButtonStyle { IPTVTvChipFocusButtonStyle() }
}

extension View {
    /// Der bestehende tvOS-Fokusring (B-754): Akzentrand plus weiße Haarlinie an seiner Innenkante,
    /// um die übergebene Form. **Eine Quelle** für `IPTVTvFocusButtonStyle` und die Bausteine der
    /// Leinwand-Sprache (B-898 R2) — der Ring ist das einzige Fokuszeichen (E8), nichts skaliert,
    /// kein Schatten. Auf iPhone und iPad ohne Wirkung.
    @ViewBuilder
    public func iptvTvFocusRing(
        _ outline: some InsettableShape,
        isFocused: Bool,
        scheme: ColorScheme
    ) -> some View {
        #if os(tvOS)
        overlay {
            outline
                .strokeBorder(
                    DesignTokens.accent(for: scheme).opacity(isFocused ? 1 : 0),
                    lineWidth: TVFocusMetrics.borderWidth
                )
                .overlay {
                    outline
                        .inset(by: TVFocusMetrics.borderWidth)
                        .strokeBorder(
                            .white.opacity(isFocused ? 0.95 : 0),
                            lineWidth: TVFocusMetrics.innerHairlineWidth
                        )
                }
        }
        #else
        self
        #endif
    }
}

extension View {
    /// Fokusring **außerhalb** der Form für Knöpfe mit Amber-Füllung (B-898 R4): ein Spalt
    /// in Bodenfarbe (`TVFocusMetrics.outerRingGap`), darum der Akzentring (`borderWidth`). Der Ring
    /// grenzt nie an die Amber-Füllung und hält so gegen den Boden mindestens 3:1. Nichts skaliert
    /// (E8); das Layout bleibt unverändert, weil der Ring als Überlagerung nach außen ragt. Auf
    /// iPhone und iPad ohne Wirkung.
    @ViewBuilder
    public func iptvTvOuterFocusRing(
        _ outline: some InsettableShape,
        isFocused: Bool,
        scheme: ColorScheme
    ) -> some View {
        #if os(tvOS)
        let reach = TVFocusMetrics.outerRingGap + TVFocusMetrics.borderWidth
        overlay {
            ZStack {
                outline
                    .strokeBorder(DesignTokens.accent(for: scheme), lineWidth: TVFocusMetrics.borderWidth)
                outline
                    .inset(by: TVFocusMetrics.borderWidth)
                    .strokeBorder(DesignTokens.background(for: scheme), lineWidth: TVFocusMetrics.outerRingGap)
            }
            .padding(-reach)
            .opacity(isFocused ? 1 : 0)
        }
        #else
        self
        #endif
    }
}
