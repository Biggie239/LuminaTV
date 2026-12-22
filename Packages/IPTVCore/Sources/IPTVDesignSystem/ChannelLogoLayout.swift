import CoreGraphics

/// Logofeld einer Fläche (B-900, ab B-898 R8a-1 frei stehend).
///
/// Das Feld hat **immer** diese Größe — vor dem Laden, beim Laden, nach einem Fehlschlag. Nur das
/// Bild darin bekommt einen berechneten Rahmen. Damit springt die Zeile beim Nachladen nicht (die
/// Textspalte und die eingerückte Trennlinie hängen an der Feldbreite). Gebaut wird der Wert nur
/// in `LogoFieldMetrics`.
public struct ChannelLogoSlot: Equatable, Sendable {
    public let width: CGFloat
    public let height: CGFloat
    /// Einrückung des Logos im Plättchen (nur dort, wo ein Plättchen steht).
    public let plateInset: CGFloat
    /// Eckenradius von Plättchen und Ersatzfläche (Radius mittel).
    public let plateRadius: CGFloat
    /// Beschnitt des Logobilds, damit deckende Logos leicht gerundet stehen (Radius klein).
    public let clipRadius: CGFloat
    public let alignment: ChannelLogoAlignment

    public init(
        width: CGFloat, height: CGFloat, plateInset: CGFloat, plateRadius: CGFloat,
        clipRadius: CGFloat, alignment: ChannelLogoAlignment = .center
    ) {
        self.width = width
        self.height = height
        self.plateInset = plateInset
        self.plateRadius = plateRadius
        self.clipRadius = clipRadius
        self.alignment = alignment
    }

    /// Das Feld selbst, ohne Innenrand (B-904: „deutlich zu klein“ liest diese Größe).
    public var contentSize: CGSize { CGSize(width: width, height: height) }

    /// Fläche, in die ein Logo auf dem Plättchen eingepasst wird: Feld minus Einrückung.
    public var plateContentSize: CGSize {
        CGSize(width: max(0, width - 2 * plateInset), height: max(0, height - 2 * plateInset))
    }
}

/// Wie groß ein Logo in der Kachel erscheint (B-900).
///
/// **Grenze nach oben: die gelieferten Pixel.** Testanbieter A liefert die meisten Logos mit nur 100 px
/// auf der langen Seite. Eingepasst in eine breite Kachel würde ein solches Bild auf einem
/// iPhone (3 Gerätepixel je Punkt) um mehr als das Doppelte hochgerechnet und matschig. Der
/// Deckel `maxUpscale` hält das Logo höchstens so groß, dass jeder gelieferte Pixel auf
/// höchstens `maxUpscale × maxUpscale` Gerätepixel kommt. Schärfer als die Quelle wird es so
/// nicht — aber auch nicht beliebig weicher.
public enum ChannelLogoLayout {
    /// Hochrechnungs-Deckel — Nutzerentscheid 2026-11-18 am Bildpaar (1,5 gegen 2,0) mit echten
    /// Logos von Testanbieter A: 2,0, weil die Logos die Kachel dann sichtbar füllen.
    public static let maxUpscale: CGFloat = 2.0 // raster-ausnahme: Hochrechnungsfaktor, kein Abstand (Nutzerentscheid 2026-11-18)

    /// Anzeigegröße in Punkten für ein Bild mit `pixelSize` Gerätepixeln. Seitenverhältnis bleibt
    /// erhalten; Ergebnis passt immer ins Feld, auf dem Plättchen in das Feld minus Einrückung.
    public static func displaySize(
        pixelSize: CGSize,
        slot: ChannelLogoSlot,
        onPlate: Bool = false,
        displayScale: CGFloat,
        maxUpscale: CGFloat = maxUpscale
    ) -> CGSize {
        let box = onPlate ? slot.plateContentSize : slot.contentSize
        guard pixelSize.width > 0, pixelSize.height > 0, box.width > 0, box.height > 0,
              displayScale > 0
        else { return .zero }
        let fitScale = min(box.width / pixelSize.width, box.height / pixelSize.height)
        // Größte erlaubte Darstellung in Punkten je Quellpixel.
        let capScale = maxUpscale / displayScale
        let scale = min(fitScale, capScale)
        return CGSize(width: pixelSize.width * scale, height: pixelSize.height * scale)
    }

    /// **Hochrechnungsfaktor ohne Deckel** (B-904, Nachtrag A4): wie viele Gerätepixel auf einen
    /// gelieferten Pixel kämen, wenn das Bild sein Feld ausfüllte. Grundlage der Auswahlregel
    /// (`ChannelLogoChoice`); `displaySize` deckelt dagegen bei `maxUpscale` und taugt dafür nicht.
    ///
    /// Gemessen am Feld **ohne Innenrand** (`contentSize`), nie am Plättchen: Sonst hinge das
    /// Urteil am Ton des Logos und am Hell-/Dunkelmodus. Entartete Eingaben ergeben `.infinity`
    /// („unbrauchbar klein“), nie eine Division durch null.
    public static func requiredUpscale(
        pixelSize: CGSize,
        slot: ChannelLogoSlot,
        displayScale: CGFloat
    ) -> CGFloat {
        let box = slot.contentSize
        guard pixelSize.width > 0, pixelSize.height > 0, box.width > 0, box.height > 0,
              displayScale > 0
        else { return .infinity }
        return min(box.width / pixelSize.width, box.height / pixelSize.height) * displayScale
    }
}
