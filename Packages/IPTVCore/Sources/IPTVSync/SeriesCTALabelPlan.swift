import Foundation

/// B-586: Welche Bausteine die Beschriftung des primären Abspiel-Knopfes auf der Serien-Detailseite
/// trägt — als reine, textfreie Entscheidung. Die Übersetzung selbst bleibt in der App (dort leben
/// die `.strings`-Tabellen); hier liegt nur die Logik, und die ist damit testbar.
///
/// **Warum es diese Entscheidung überhaupt gibt (Gerätetest 2026-07-27):** Die Beschriftung
/// „S01 E08 fortsetzen · noch 50 Min" sprengte die Kapsel, brach um und ließ in der zweiten Zeile
/// nur „Min" stehen. Produktentscheid des Users: Der Knopf nennt nur noch Aktion und Restzeit —
/// welche Folge gemeint ist, steht direkt darunter in der Episodenliste ohnehin hervorgehoben.
/// Bei den größten Schriftgrößen entfällt zusätzlich die Restzeit, weil dort auch die kurze Form
/// nicht mehr in eine Zeile passt.
///
/// VoiceOver bekommt davon nichts ab: Der gesprochene Text wird über `verbose` gebildet und trägt
/// Folge und Restzeit IMMER.
public enum SeriesCTALabelPlan {
    /// Die sichtbare Form der Beschriftung.
    public enum Form: Sendable, Equatable {
        /// „Fortsetzen" bzw. „Fortsetzen · noch <n> Min".
        case resume(remainingMinutes: Int?)
        /// „Abspielen" — mit Folgenangabe nur im ausführlichen (VoiceOver-)Text.
        case play
        /// „Von vorn beginnen".
        case restart
    }

    /// Restminuten aus Restsekunden — immer aufgerundet und mindestens 1, damit aus „noch 20
    /// Sekunden" nicht „noch 0 Min" wird. Bewegt sich unverändert aus den beiden Bildschirmen
    /// hierher (dort zweimal identisch als `minutes(_:)` vorhanden gewesen).
    public static func remainingMinutes(fromSeconds seconds: Double?) -> Int? {
        guard let seconds, seconds > 0 else { return nil }
        return max(Int(ceil(seconds / 60)), 1)
    }

    /// Sichtbare Form. `isAccessibilitySize` lässt die Restzeit weg — bei den
    /// Barrierefreiheits-Schriftgrößen passt sonst auch die kurze Form nicht mehr in eine Zeile.
    public static func visible(
        action: SeriesEpisodeProgressResolver.Action,
        remainingSeconds: Double?,
        isAccessibilitySize: Bool
    ) -> Form {
        switch action {
        case .resume:
            let minutes = isAccessibilitySize ? nil : remainingMinutes(fromSeconds: remainingSeconds)
            return .resume(remainingMinutes: minutes)
        case .play:
            return .play
        case .restart:
            return .restart
        }
    }

    /// Ausführliche Form für VoiceOver: trägt die Restzeit IMMER, unabhängig von der Schriftgröße.
    /// Die Folgenangabe hängt die App davor — sie kennt deren Formatierung (Xtream und M3U
    /// unterscheiden sich in den Rückfallwerten).
    public static func verbose(
        action: SeriesEpisodeProgressResolver.Action,
        remainingSeconds: Double?
    ) -> Form {
        visible(action: action, remainingSeconds: remainingSeconds, isAccessibilitySize: false)
    }
}
