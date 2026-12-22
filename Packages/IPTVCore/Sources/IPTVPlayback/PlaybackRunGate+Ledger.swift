import Foundation

/// **Befehlsbuch Pause/Play** (B-930 D2-3b, Neuentwurf N4 nach K2). Ein Pegel, keine Warteschlange, weil
/// `pause()` idempotent ist: Es kennt höchstens **einen** offenen Pausenbefehl.
///
/// - `sendPause` öffnet den Eintrag (ein neuer Pausenwunsch übernimmt einen vorhandenen).
/// - `sendPlay` überholt ihn: `overtaken` wird beim ersten Play gesetzt, ein weiteres Play ändert nichts.
/// - Das nächste Roh-`Paused` schließt den Eintrag in jedem Fall (eine Einordnungsstelle, `answerRawPaused`).
/// - Ein Neuansatz, ein Start und das Laufende leeren das Buch (`reset`).
///
/// Es gibt keine Marke und keinen Verfall: Das Restrisiko (ein echtes Selbstanhalten wird höchstens einmal
/// überspielt, auch wenn VLC die Pause nie bestätigt hat) ist Nutzerentscheid 4 (2026-11-30).
struct CommandLedger: Sendable, Equatable {
    struct OpenPause: Sendable, Equatable {
        var overtaken = false
    }

    /// Wie ein Roh-`Paused` einzuordnen ist.
    enum Answer: Sendable, Equatable {
        /// Der Pausenwunsch gilt: gewöhnliche Antwort, `.paused` wird veröffentlicht.
        case requested
        /// Die späte Antwort auf eine überholte Pause: nichts veröffentlichen, genau einmal `sendPlay`.
        case late
        /// VLC hat von selbst angehalten: `.paused` wird veröffentlicht, die Uhr bleibt bis `play()` stehen.
        case selfHalt
    }

    private(set) var openPause: OpenPause?

    mutating func sendPause() {
        openPause = OpenPause()
    }

    mutating func sendPlay() {
        openPause?.overtaken = true
    }

    /// Die eine Einordnungsstelle für ein Roh-`Paused`. Danach ist kein Eintrag mehr offen.
    mutating func answerRawPaused(wished: Bool) -> Answer {
        let entry = openPause
        openPause = nil
        if wished { return .requested }
        if let entry, entry.overtaken { return .late }
        return .selfHalt
    }

    mutating func reset() {
        openPause = nil
    }
}
