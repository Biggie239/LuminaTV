import Foundation

/// **Wie die Serien-Detailseite auf dem Apple TV betreten wird** (B-898 R6b, Plan R6 5.2, Nutzerentscheid F3 = a).
/// Eine reine Entscheidung des Detail-Aufrufers; sie ändert weder `TVStageScrollAnchor` noch dessen booleschen
/// Eingang (`startsBelowStage` bleibt unberührt auf seinem Vorgabewert `false`).
///
/// - `top`: normaler Einstieg. Die Seite steht oben, der Fokus beginnt auf dem Hauptknopf der Bühne.
/// - `focusOnEpisode`: **Weiterschauen** (B-495). Die Seite scrollt zur bevorzugten Folge, und der **Fokus beginnt auf
///   dieser Folge** — sichtbar, in der richtigen Staffel. Die Rückholung der Bühne ist von Anfang an erlaubt: Der
///   Anker verlangt für seinen Sofort-Sprung ohnehin Fokus in der Bühne, und die animierte Rückkehr gilt schon bei
///   der **ersten** Rückkehr in die Bühne. (Der frühere Sonderfall „unter die Bühne scrollen, Fokus beginnt oben“
///   mit seiner anfänglichen Rückholsperre entfällt damit: Das Ist-Protokoll zeigte, dass die Seite dabei gar nicht
///   unter der Bühne stand — der Fokus lag auf „Weiter“, die Seite oben.)
///
/// Eine Serie aus Top Shelf öffnet ohne bevorzugte Folge — erwartet ist der normale Einstieg (`top`).
public enum TVSeriesEntry: Equatable, Sendable {
    case top
    case focusOnEpisode(id: String)

    /// Der Einstieg aus der bevorzugten Folge und den Folgen, die die Liste jetzt zeigt. Ohne bevorzugte Folge oder
    /// wenn sie nicht in der gezeigten Staffel steht (veralteter Weiterschauen-Eintrag), gilt `top`: Ein Fokusziel,
    /// das es nicht gibt, ließe den Fokus im Leeren.
    public static func resolve(preferredEpisodeID: String?, visibleEpisodeIDs: some Sequence<String>) -> TVSeriesEntry {
        guard let preferredEpisodeID, visibleEpisodeIDs.contains(preferredEpisodeID) else { return .top }
        return .focusOnEpisode(id: preferredEpisodeID)
    }

    /// Die Folge, auf der der Fokus beginnt, sonst `nil`.
    public var focusedEpisodeID: String? {
        if case .focusOnEpisode(let id) = self { id } else { nil }
    }
}
