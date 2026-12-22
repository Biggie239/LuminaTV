import IPTVModels

/// Entscheidet, ob ein Live-Stream nach einem erfolglosen Start als nicht erreichbar gilt.
/// Manche Provider-Verbindungen liefern weder ein Bild noch einen technischen Fehler und bleiben
/// dadurch dauerhaft in `.loading` oder `.buffering`. Der Player verwendet diese kleine, reine
/// Policy für einen begrenzten Start-Watchdog; eine erfolgreiche Wiedergabe beendet ihn sofort.
public enum LiveStreamStartupFailurePolicy {
    /// Nach diesem Zeitraum erhält der Nutzer einen sichtbaren Fehlerzustand mit Wiederholen.
    ///
    /// **7 s (Produktentscheid des Users, 2026-07-29, zuvor 15 s), am Gerät bestätigt.** 15 s
    /// fühlten sich wie ein Einfrieren an. Der Wert steht bewusst in DIESEM Änderungssatz und
    /// nicht im Diagnose-PR: Vertretbar ist die kürzere Frist nur zusammen mit dem Ladezustand
    /// aus B-603 — ohne ihn wäre sie für langsame Verbindungen eine Verschlechterung. Die
    /// Zielbänder aus B-580 stufen Live-Starts bis 6 s noch als akzeptabel ein, ein legitim
    /// langsamer Start im Mobilfunk kann hier also abgeschnitten werden. **Nach der
    /// B-580-Messreihe erneut bewerten** — dann liegen echte Startzeiten vor, statt geschätzter.
    public static let timeout: Duration = .seconds(7)

    /// Nur Zustände ohne gestartete Wiedergabe sind nach Ablauf des Start-Watchdogs ein Fehler.
    /// `.paused` bleibt bewusst ausgenommen: das kann eine explizite Nutzeraktion sein.
    /// `.ended` zählt als Fehler (B-604): Ein Live-Stream, der beim Start sofort „zu Ende" ist,
    /// ist nicht erreichbar — vor der Einführung des expliziten Ende-Zustands lief dieser Fall als
    /// `.idle` und wurde genauso bewertet; die Semantik bleibt damit unverändert.
    public static func shouldShowUnreachableStreamError(for state: PlaybackState) -> Bool {
        switch state {
        case .idle, .loading, .buffering, .ended:
            true
        case .playing, .paused, .failed:
            false
        }
    }
}
