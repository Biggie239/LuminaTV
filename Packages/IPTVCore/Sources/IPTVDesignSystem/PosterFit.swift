import SwiftUI

/// **Randlos oder ganz zu sehen?** (B-1011, Nutzerentscheid 2026-12-22) Weicht das Format eines Plakats nur leicht von seiner
/// Fläche ab, füllt es sie und verliert dabei einen schmalen Rand; sonst steht es unbeschnitten auf seiner weichen
/// Fassung. Eine Regel für Zeichnung und Schattenmessung (`StageSceneScrim`).
enum PosterFit {
    /// Höchstens dieser Anteil der Breite oder Höhe darf wegfallen, mittig, also die Hälfte je Seite. 3:4 in 2:3 (11 %)
    /// bleibt ganz zu sehen. Maßgeblich ist die Fläche, nicht das Gerät: Auf dem zugeklappten iPhone Duo bleibt 2:3
    /// eingepasst, ein fast passendes 4:5 füllt.
    static let maximumCrop = 0.1

    static func fills(imageSize: CGSize, area: CGSize) -> Bool {
        guard imageSize.width > 0, imageSize.height > 0, area.width > 0, area.height > 0 else { return false }
        let widthScale = area.width / imageSize.width, heightScale = area.height / imageSize.height
        // Kleine Zugabe, damit genau ein Zehntel nicht an der Rundung scheitert.
        return min(widthScale, heightScale) / max(widthScale, heightScale) >= 1 - maximumCrop - 1e-9
    }
}

/// Das scharfe Plakat in seiner Fläche: füllend und mittig beschnitten oder eingepasst.
struct PosterInArea: View {
    let image: Image
    let fills: Bool

    var body: some View {
        if fills {
            // `Color.clear` gibt die Größe vor: Der Überstand des Füllens ändert sie nicht.
            Color.clear.overlay { image.resizable().scaledToFill() }.clipped()
        } else {
            image.resizable().scaledToFit()
        }
    }
}
