import CoreGraphics

/// **Restmaße der Detailbühnen auf dem Apple TV.** Die Kopfrechnung (Bild oben, Beschriftung darunter, Textbudgets,
/// Haarlinie; B-841) ist mit B-898 R6a und R6b entfallen: Film und Serie stehen auf `TVDetailStageMetrics` (die
/// Bühne füllt den Bildschirm, der Auslauf rechnet mit dem größten Block). iPhone und iPad rechnen mit
/// `DetailStageMetrics` (B-898 R5a).
///
/// Ein Maß bleibt, weil andere Bausteine es lesen: der Fußabstand des Scroll-Pfeils (`TVStageScrollArrow`, auch die
/// Start-Bühne). Die Höhe der Chip-Zeile von `TVFactChipRow` ist mit dem Info-Blatt (B-898 R6c) entfallen.
public enum DetailHeaderLayout {
    /// Luft zwischen Knopfreihe und Bühnenfuß — derselbe Wert wie auf der Startseiten-Bühne
    /// (`captionBottomInset`, B-839). Der Scroll-Pfeil sitzt mittig darin.
    public static let tvCaptionBottomInset: CGFloat = TVDetailStageMetrics.scrollArrowBottomInset
}
