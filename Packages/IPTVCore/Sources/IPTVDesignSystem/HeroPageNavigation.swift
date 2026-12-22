import CoreGraphics

/// Reine Auswertung horizontaler Hero-Gesten und zyklischer Seitenwechsel.
public enum HeroPageNavigation {
    public enum Direction: Sendable {
        case previous
        case next
    }

    private static let minimumHorizontalDistance: CGFloat = 44 // raster-ausnahme: Gestenschwelle in pt, kein Abstand
    private static let directionalDominance: CGFloat = 1.2 // raster-ausnahme: Gestenschwelle (Verhältnis), kein Abstand

    public static func direction(
        translation: CGSize,
        predictedEndTranslation: CGSize
    ) -> Direction? {
        let horizontal = abs(predictedEndTranslation.width) > abs(translation.width)
            ? predictedEndTranslation.width
            : translation.width
        let vertical = max(abs(translation.height), abs(predictedEndTranslation.height))

        guard abs(horizontal) >= minimumHorizontalDistance,
              abs(horizontal) > vertical * directionalDominance else {
            return nil
        }
        return horizontal < 0 ? .next : .previous
    }

    /// Wie weit eine Wischbewegung über ihr Ende hinaus fortgeschrieben wird (B-915). UIKit
    /// liefert anders als SwiftUIs `DragGesture` keine vorhergesagte Endposition; diese Spanne
    /// nähert sie aus der Geschwindigkeit am Ende an.
    static let predictionInterval: CGFloat = 0.25 // raster-ausnahme: Zeitspanne in Sekunden, kein Abstand

    /// **Darf eine Bühnen-Wischgeste überhaupt beginnen?** (B-915) Nur bei überwiegend
    /// waagerechter Bewegung. Jede andere Bewegung gehört der Seite: Eine Geste, die hier gar
    /// nicht erst beginnt, kann das senkrechte Scrollen nicht blockieren. Keine Bewegung heißt
    /// nicht beginnen — die Richtung ist dann unbekannt.
    public static func beginsHorizontalDrag(velocity: CGSize) -> Bool {
        abs(velocity.width) > abs(velocity.height)
    }

    /// Vorhergesagte Endposition aus Weg und Geschwindigkeit am Ende (B-915), als Eingang für
    /// `direction(translation:predictedEndTranslation:)`.
    public static func predictedEndTranslation(translation: CGSize, velocity: CGSize) -> CGSize {
        CGSize(
            width: translation.width + velocity.width * predictionInterval,
            height: translation.height + velocity.height * predictionInterval
        )
    }

    public static func destinationIndex(
        currentIndex: Int,
        itemCount: Int,
        direction: Direction
    ) -> Int? {
        guard itemCount > 1, (0..<itemCount).contains(currentIndex) else { return nil }
        switch direction {
        case .previous:
            return (currentIndex - 1 + itemCount) % itemCount
        case .next:
            return (currentIndex + 1) % itemCount
        }
    }
}
