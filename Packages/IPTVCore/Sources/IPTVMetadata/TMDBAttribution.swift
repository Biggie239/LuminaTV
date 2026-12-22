import CoreGraphics
import CoreImage
import Foundation

/// Der Quellenhinweis auf TMDB (B-902 PR 7, F9 „wie 1.1“): Ziel des Links „TMDB im Web“ und — auf
/// der Apple TV, die keinen Browser hat — Adresszeile und QR-Code neben dem Hinweis.
///
/// **Die Adresse ist eine feste Konstante** — nirgends zusammengesetzt, nirgends aus Daten gelesen.
/// Es ist die Adresse, die auch 1.1 für die Attribution nutzte (`https://www.themoviedb.org`).
public enum TMDBAttribution {
    /// Genau diese Adresse, ohne Pfad, Query oder Fragment.
    public static let urlString = "https://www.themoviedb.org"

    /// Die Adresse als Text für die Apple TV („themoviedb.org“, ohne Schema und ohne „www.“).
    public static let displayAddress = "themoviedb.org"

    /// `urlString` als `URL`. Ein Parse-Fehler wäre ein Tippfehler an der Konstante oben und kein
    /// Laufzeitfall.
    public static var url: URL {
        guard let url = URL(string: urlString) else {
            preconditionFailure("TMDBAttribution.urlString ist keine gültige URL.")
        }
        return url
    }

    /// Der QR-Code der Adresse — **einmal erzeugt** (`static let` ist träge und läuft genau einmal).
    /// `nil` nur, wenn Core Image keinen Code liefert.
    public static let qrCode: CGImage? = makeQRCode(for: urlString)

    /// Kantenlänge eines Moduls in Pixeln; ganzzahlig und ohne Glättung vergrößert, damit der Code
    /// scharf bleibt.
    // raster-ausnahme: Modulgröße des QR-Codes in Pixeln, kein Layoutmaß
    static let modulePixels: CGFloat = 8

    /// Erzeugt den QR-Code mit Core Image (`CIQRCodeGenerator`, Fehlerkorrektur „M“) — keine
    /// Abhängigkeit. Intern sichtbar, damit der Test die Nutzlast gegen die Adresse prüfen kann.
    static func makeQRCode(for message: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(message.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: modulePixels, y: modulePixels))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}
