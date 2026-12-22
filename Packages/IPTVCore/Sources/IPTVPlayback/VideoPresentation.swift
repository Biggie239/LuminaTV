import CoreGraphics
import Foundation

/// Bildformat-Modus — engine-übergreifend am `PlaybackEngine`-Protokoll (B-461 / B-470).
///
/// Bedienung (Geräteabnahme 2026-07-15):
/// - Doppeltipp: nur Einpassen ↔ Füllen (`fitFillToggled`) — verlässt feste Ratios/Strecken.
/// - Resize-Button: Zyklus der Modi (`nextButtonMode`) — VLC voll, AVKit ohne feste Ratios.
///
/// VLC: Crop (`VideoCropGeometry`) für Füllen, `videoAspectRatio` für feste Ratios/Strecken.
/// AVKit: `AVLayerVideoGravity` — nur fit / fill / stretch (keine ehrlichen Crop-Ratios).
public enum VideoGravity: Sendable, Equatable {
    /// Ganzes Bild sichtbar, ggf. Balken (Default).
    case fit
    /// Bildschirm gefüllt, seitenverhältnis-erhaltend beschnitten.
    case fill
    /// Anzeige erzwungen als 16:9.
    case ratio16to9
    /// Anzeige erzwungen als 4:3.
    case ratio4to3
    /// Anzeige erzwungen als 21:9 (Kino).
    case ratio21to9
    /// Bildschirm gefüllt, darf verzerren (Produktfreigabe 2026-07-15).
    case stretch
}

public extension VideoGravity {
    /// Doppeltipp: aus jedem Nicht-Füllen-Modus nach Füllen, aus Füllen nach Einpassen.
    var fitFillToggled: VideoGravity { self == .fill ? .fit : .fill }

    /// VLC-Button-Zyklus: nur Modi mit klar sichtbarem Unterschied.
    /// Strecken entfällt vorerst — `videoAspectRatio` auf die Zeichenfläche wirkte am Gerät
    /// wie ein No-Op (Abnahme: 4. Klick nach 21:9, dann 3. Klick nach 4:3).
    static let fullButtonCycle: [VideoGravity] = [
        .fit, .ratio4to3, .ratio16to9, .ratio21to9, .fill
    ]

    /// AVKit: nur noch Fit/Fill (kein Format-Button auf AVKit; Doppeltipp).
    static let simpleButtonCycle: [VideoGravity] = [
        .fit, .fill
    ]

    /// Nächster Modus für den Resize-Button.
    func nextButtonMode(supportsFixedRatios: Bool) -> VideoGravity {
        let cycle = supportsFixedRatios ? Self.fullButtonCycle : Self.simpleButtonCycle
        guard let index = cycle.firstIndex(of: self) else {
            return cycle[0]
        }
        return cycle[(index + 1) % cycle.count]
    }

    /// Fester Aspect-String für VLC `videoAspectRatio` — `nil` bei Fit/Fill (kein Aspect-Zwang).
    var fixedAspectRatioString: String? {
        switch self {
        case .fit, .fill: nil
        case .ratio16to9: "16:9"
        case .ratio4to3: "4:3"
        case .ratio21to9: "21:9"
        case .stretch: nil // Drawable-AR wird zur Laufzeit gesetzt
        }
    }
}

/// Crop-Verhältnis als Zahlenpaar für VLCKit 4 (`setCropRatioWithNumerator:denominator:`), das den
/// Text „B:H" der 3.x-API ablöst (B-930 D2-2).
public struct CropRatio: Sendable, Equatable {
    public let numerator: UInt32
    public let denominator: UInt32

    public init(numerator: UInt32, denominator: UInt32) {
        self.numerator = numerator
        self.denominator = denominator
    }
}

/// Crop-String für VLCs `videoCropGeometry` (Füllen) und als Aspect-Quelle für Strecken.
/// VLC beschneidet die Quelle auf dieses Seitenverhältnis und füllt die Zeichenfläche danach
/// ohne Verzerrung — der stabile Aspect-Fill-Weg (B-422/B-461; `scaleFactor` verworfen nach
/// Gerätebefund Mini-Bild in PR #99).
public enum VideoCropGeometry {
    /// Crop-String „B:H" (gekürzt). `nil` bei unbrauchbaren Bounds.
    public static func cropString(for size: CGSize) -> String? {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1 else { return nil }
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        let divisor = gcd(width, height)
        return "\(width / divisor):\(height / divisor)"
    }

    /// Dasselbe Verhältnis wie `cropString(for:)` als Zahlenpaar. `nil` bei unbrauchbaren Bounds.
    public static func cropRatio(for size: CGSize) -> CropRatio? {
        guard size.width.isFinite, size.height.isFinite,
              size.width >= 1, size.height >= 1,
              size.width < Double(UInt32.max), size.height < Double(UInt32.max) else { return nil }
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        let divisor = gcd(width, height)
        return CropRatio(numerator: UInt32(width / divisor), denominator: UInt32(height / divisor))
    }

    private static func gcd(_ first: Int, _ second: Int) -> Int {
        var (remainderBase, remainder) = (first, second)
        while remainder != 0 { (remainderBase, remainder) = (remainder, remainderBase % remainder) }
        return remainderBase == 0 ? 1 : remainderBase
    }
}

/// Eine wählbare Spur (Ton oder Untertitel) fürs Controls-Menü — dünner Wert über
/// VLCs parallelen Index-/Namens-Arrays, damit die UI ohne VLC-Import auskommt.
///
/// **Die Kennung ist Text** (B-930 D1): Spätere Player nennen Spuren mit Zeichenketten,
/// nicht mit Zahlen. Unter VLCKit 3 ist es der Index als Text; die Umwandlung geschieht allein
/// an der VLC-Grenze (`TrackSelection.init(playerIndex:noneMeans:)`). Eine Kennung wie `"0"` ist
/// eine echte Spur — „keine Spur" ist nie ein Sonderwert der Kennung, sondern `TrackSelection`.
public struct MediaTrackChoice: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}
