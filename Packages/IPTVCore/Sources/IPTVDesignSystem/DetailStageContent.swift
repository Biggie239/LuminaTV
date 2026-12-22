import Foundation

/// Reine Entscheidungen der Detailseiten, die auf iPhone, iPad und Apple TV dasselbe meinen
/// müssen (B-839, vorher doppelt in `CrewLine`, `TVDetailInfoSection` und den Serien-Layouts):
/// Gibt es Regie/Drehbuch, gibt es unter der Bühne etwas Erreichbares?
///
/// Als reine Funktionen hier, damit die Regeln ohne Oberfläche prüfbar sind
/// (`DetailStageContentTests`).
public enum DetailStageContent {
    /// Gibt es eine Regie- oder Drehbuchangabe? Leere Strings zählen nicht.
    public static func hasCrew(director: String?, writers: [String]) -> Bool {
        (director?.isEmpty == false) || writers.contains { !$0.isEmpty }
    }

    /// Folgt unterhalb der Bühne ein Abschnitt aus Besetzung oder Regie/Drehbuch? Einen Quellenhinweis gibt
    /// es dort nicht (B-902 PR 7: Die TMDB-Pflicht tragen „Rechtliches“ und die Einstellungen), er reserviert
    /// deshalb auch keinen Platz.
    public static func hasInfoSection(
        castCount: Int, director: String?, writers: [String]
    ) -> Bool {
        castCount > 0 || hasCrew(director: director, writers: writers)
    }

    /// Steht unter der Serien-Bühne etwas, das die Fernbedienung erreicht? Nur dann verspricht der
    /// Pfeil „darunter geht es weiter" etwas Wahres: Besetzung/Crew, die Staffel-Chips (nur bei
    /// mehr als einer Staffel sichtbar) oder mindestens eine Folge. Der Leerzustand der Liste
    /// trägt nur bei mehreren Staffeln einen Knopf — und dann zeigt die Chip-Reihe darüber schon an.
    public static func seriesHasContentBelow(
        hasInfoSection: Bool, seasonCount: Int, visibleEpisodeCount: Int
    ) -> Bool {
        hasInfoSection || seasonCount > 1 || visibleEpisodeCount > 0
    }
}
