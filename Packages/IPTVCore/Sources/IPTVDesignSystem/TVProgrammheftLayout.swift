import Foundation

/// **Anfangsbuchstabe für den Platzhalter ohne Plakat.** Die zweigeteilte Apple-TV-Darstellung „Plakat“ (B-882 PR 5)
/// mit ihren Maßen und Textbudgets ist mit B-898 R6a/R6b entfallen (Plakat-Aufbau nach R4-Entwurf B,
/// `TVDetailStageMetrics`); die Regel des Platzhalters bleibt, weil `DetailStageView` (iPhone und iPad) sie nutzt.
public enum TVProgrammheftLayout {
    /// Anfangsbuchstabe für den Platzhalter ohne Plakat; `"·"`, wenn der Titel keinen enthält. Kam
    /// aus `ProgrammheftLayout` (B-898 R5a); iPhone und iPad zeichnen ihren Platzhalter nach derselben
    /// Regel im Detailkopf (`DetailStageView`).
    public static func initial(of title: String) -> String {
        title.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "·"
    }
}
