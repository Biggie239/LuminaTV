import Foundation

/// **Die Bereitschaftsmeldung eines Quellenwechsels, wenn es keine Startseite gibt** (B-877, §3.3).
///
/// Die Bereitschaftsrunde des Quellenwechsels wartet ohne Frist darauf, dass jede beteiligte Szene
/// ihre Startseite meldet (`SourceSwitchCoordinator.homeDidPrepare`). Ist der Start ausgeblendet,
/// entsteht diese Startseite nie — das Vollbild stünde ohne Abbrechen-Knopf für immer. Diese Regel
/// sagt, **für welche Quelle** die Szene stattdessen meldet. Die Meldung trägt keine Bilder: Es gibt
/// nichts vorzuladen, die Bildstufe ist leer — wie bei einer Quelle ohne Plakate.
///
/// Reine Entscheidung, damit sie ohne SwiftUI prüfbar ist; die Szene ruft sie nur.
public enum HeadlessHomeReadiness {
    /// - Returns: die Quelle, für die jetzt gemeldet werden muss, oder `nil`, wenn nichts zu melden
    ///   ist — die Startseite ist sichtbar und meldet selbst, oder der Wechsel steht in einer Phase,
    ///   die keine Bereitschaft braucht.
    public static func sourceIDToReport(
        phase: SourceSwitchState.Phase,
        targetID: UUID?,
        previousID: UUID?,
        homeVisible: Bool
    ) -> UUID? {
        guard !homeVisible else { return nil }
        switch phase {
        case .preparing: return targetID
        case .restoringPrevious: return previousID
        case .idle, .ready, .failed: return nil
        }
    }
}
