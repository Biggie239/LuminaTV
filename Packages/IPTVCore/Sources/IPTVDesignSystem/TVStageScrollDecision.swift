import CoreGraphics

/// **Entscheidungen des tvOS-Scroll-Ankers** (B-862) — rein und ohne SwiftUI, damit sie testbar
/// sind. `TVStageScrollAnchor` (App-Target) ruft sie auf; die Detailbühnen (B-841) und die
/// Startseiten-Bühne (B-839) teilen sich dieselbe Logik.
public enum TVStageScrollDecision {
    /// Toleranz (pt), innerhalb derer die Bühne als „oben" gilt.
    public static let topTolerance: CGFloat = 1 // raster-ausnahme: Toleranz in pt, kein Abstand

    /// Darf die Bühne zurückgeholt werden? Nicht, solange die Seite absichtlich unter der Bühne
    /// startet (Weiterschauen, B-495) und der Fokus die Bühne noch nie verlassen hat.
    public static func keepsStageAtTop(startsBelowStage: Bool, hasLeftStage: Bool) -> Bool {
        !startsBelowStage || hasLeftStage
    }

    /// Ist die Seite wieder oben angekommen? Dann endet eine laufende animierte Rückkehr.
    public static func isBackAtTop(minY: CGFloat) -> Bool {
        minY >= -topTolerance
    }

    /// Soll die Bühne sofort (ohne Animation) an den Anfang springen? Ja, wenn der Fokus in der
    /// Bühne liegt, die Seite hochgerückt wurde (`minY` negativ), keine animierte Rückkehr läuft
    /// und die Rückholung erlaubt ist. Der Fokus meldet sich vor der Bewegung, deshalb trifft das
    /// den Schritt nach unten nicht.
    public static func shouldSnapInstantly(
        minY: CGFloat, hasFocus: Bool, isReturningToTop: Bool, keepsStageAtTop: Bool
    ) -> Bool {
        !isBackAtTop(minY: minY) && hasFocus && !isReturningToTop && keepsStageAtTop
    }

    /// Soll beim Fokuseintritt animiert zurückgescrollt werden? Ja, wenn die Seite nicht oben
    /// steht und die Rückholung erlaubt ist.
    public static func shouldScrollBackAnimated(isAtTop: Bool, keepsStageAtTop: Bool) -> Bool {
        !isAtTop && keepsStageAtTop
    }
}
