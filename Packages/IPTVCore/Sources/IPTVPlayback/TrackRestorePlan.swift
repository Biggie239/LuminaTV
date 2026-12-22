import Foundation

/// **Stellt eine gewünschte Spurwahl wieder her, sobald ihre Kennung erscheint** (B-930 D2-3,
/// Plan Abschnitt 1 „Spurwahl bei neuem Medium", Async-Tabelle Zeile „Spuren").
///
/// **Der Fehler, den das verhindert:** Unter 4.x geht die Spurwahl bei einem neuen Medium verloren
/// (D0b Punkt 11), und TS liefert die zweite Tonspur erst **nach** dem ersten `Playing`. Ein
/// einmaliges Setzen beim ersten `Playing` trifft sie dann nicht. Der Plan wartet deshalb, bis die
/// gesuchte Kennung in der Spurliste steht, und setzt sie genau dann.
///
/// **Wann er endet** (je Spurart getrennt — Ton und Untertitel sind zwei Wünsche):
/// - **Erfolg:** Die Wahl ist gesetzt oder steht bereits so.
/// - **Nutzerwahl:** Eine bewusste Wahl der Nutzerin oder des Nutzers hebt den Wunsch auf. Der Plan
///   stellt nie etwas gegen eine spätere Entscheidung wieder her.
/// - **Neues Medium oder anderer Lauf:** Der Wunsch gehört der Epoche, für die er aufgestellt wurde.
///   Ein Aufruf mit anderer Epoche setzt nichts und beendet den Plan (Schreibstelle der Schutz-
///   bedingung „Antwort gehört zum aktuellen Auftrag").
///
/// **Was ihn nicht auslöst:** Bei `Stopping` meldet VLC `trackSelected` (leer) und `trackRemoved` des
/// alten Mediums. Solche Ereignisse lösen in der Engine nur ein Neulesen der Liste aus (`step`) —
/// nie eine gemerkte Wahl. Der Plan kennt keine Ereignisse, nur Wünsche und die aktuelle Liste;
/// damit kann ein Abbau-Ereignis nie als „Nutzer hat abgewählt" gedeutet werden.
///
/// Reiner Wert ohne Player und ohne Zeit.
public struct TrackRestorePlan: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case audio
        case subtitle
    }

    /// Was die Engine jetzt am Player setzen soll.
    public enum Action: Sendable, Equatable {
        case selectAudio(String)
        case selectSubtitle(String)
        case deselectSubtitles
    }

    private var audioWish: TrackSelection?
    private var subtitleWish: TrackSelection?
    private var epoch: Int?

    public init() {}

    /// Es gibt noch etwas wiederherzustellen.
    public var isArmed: Bool { audioWish != nil || subtitleWish != nil }

    /// Stellt einen Wunsch für den Lauf `epoch` auf. `.unknown` ist kein Wunsch („keine Spur bekannt",
    /// A5): Dann bleibt, was VLC wählt. Ersetzt einen früheren Wunsch ganz.
    public mutating func arm(audio: TrackSelection, subtitle: TrackSelection, epoch: Int) {
        audioWish = audio == .unknown ? nil : audio
        subtitleWish = subtitle == .unknown ? nil : subtitle
        self.epoch = isArmed ? epoch : nil
    }

    /// Eine bewusste Wahl der Nutzerin oder des Nutzers beendet den Wunsch dieser Spurart.
    public mutating func userChose(_ kind: Kind) {
        switch kind {
        case .audio: audioWish = nil
        case .subtitle: subtitleWish = nil
        }
        if !isArmed { epoch = nil }
    }

    /// Neues Medium: alles vergessen.
    public mutating func disarm() {
        self = TrackRestorePlan()
    }

    /// Ein Schritt mit der aktuellen Spurliste des Players.
    /// - Parameters:
    ///   - epoch: die aktuelle Lauf-Epoche. Weicht sie vom Wunsch ab, ist der Plan veraltet und endet.
    ///   - availableAudio / availableSubtitles: die Kennungen der Liste, **jetzt** gelesen.
    ///   - selectedAudio: was der Player gerade gewählt hat (`.unknown`: nichts bekannt).
    ///   - selectedSubtitle: dasselbe für Untertitel (`.off`: ausdrücklich keine).
    /// - Returns: die Aktionen, die die Engine ausführen soll. Erfolg gilt mit der Ausgabe als
    ///   verbucht; was noch nicht in der Liste steht, bleibt aufgestellt.
    public mutating func step(
        epoch: Int, availableAudio: [String], availableSubtitles: [String],
        selectedAudio: TrackSelection, selectedSubtitle: TrackSelection
    ) -> [Action] {
        guard self.epoch == epoch else {
            disarm()
            return []
        }
        var actions: [Action] = []
        if let wish = audioWish, let id = wish.trackID, availableAudio.contains(id) {
            if selectedAudio != wish { actions.append(.selectAudio(id)) }
            audioWish = nil
        }
        if let wish = subtitleWish {
            switch wish {
            case .off:
                if selectedSubtitle != .off { actions.append(.deselectSubtitles) }
                subtitleWish = nil
            case .track(let id) where availableSubtitles.contains(id):
                if selectedSubtitle != wish { actions.append(.selectSubtitle(id)) }
                subtitleWish = nil
            case .track, .unknown:
                break
            }
        }
        if !isArmed { self.epoch = nil }
        return actions
    }
}
