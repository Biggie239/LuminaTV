import Foundation

/// **Wer gerade sichtbar ist — und wie oft** (B-707).
///
/// **Warum eine eigene Buchführung und kein Zähler nebenbei:** Eine Senderzeile meldet sich an,
/// wenn sie erscheint, und ab, wenn sie verschwindet. Solange dazwischen nichts passiert, ist das
/// trivial. Zwischendurch kann sich aber der Schlüssel der Zeile ÄNDERN — ein Anbieter benennt
/// einen Sender um, die Zeile bleibt dieselbe (ihre Identität ist der Stream, nicht der Name), und
/// SwiftUI baut sie deshalb nicht neu auf. Wer dann beim Verschwinden den AKTUELLEN Schlüssel
/// abmeldet, meldet einen ab, der nie angemeldet wurde — und der ursprüngliche bleibt für immer
/// als sichtbar verbucht.
///
/// **Die Zusage lautet deshalb: abgemeldet wird genau der Schlüssel, der angemeldet wurde.** Diese
/// Buchführung erzwingt sie nicht allein — sie macht sie aber prüfbar, und `rebook` ist die eine
/// Stelle, an der ein Wechsel überhaupt stattfinden darf.
///
/// **Ein Zähler, kein Set:** Mehrere Zeilen können sich denselben Schlüssel teilen (Duplikat-Sender
/// in einer Playlist). Das Verschwinden EINER Zeile darf die Sichtbarkeit der anderen nicht
/// löschen.
public struct ChannelVisibilityLedger: Sendable, Equatable {
    private var counts: [LiveProgrammeLayout.ChannelLookup: Int] = [:]

    public init() {}

    /// Die aktuell sichtbaren Schlüssel — für das Nachladen beim Wiederaufwachen.
    public var visible: [LiveProgrammeLayout.ChannelLookup] { Array(counts.keys) }

    public func isVisible(_ lookup: LiveProgrammeLayout.ChannelLookup) -> Bool {
        (counts[lookup] ?? 0) > 0
    }

    public mutating func register(_ lookup: LiveProgrammeLayout.ChannelLookup) {
        counts[lookup, default: 0] += 1
    }

    /// Meldet einen Schlüssel ab. **Gibt zurück, ob er dadurch vollständig unsichtbar wurde** —
    /// nur dann darf der Aufrufer die daran hängenden Zwischenspeicher räumen.
    ///
    /// Ein unbekannter Schlüssel ist ausdrücklich kein Fehler, sondern folgenlos: Ein Abmelden ohne
    /// vorheriges Anmelden kann durch einen abgebrochenen Erscheinungs-Task entstehen, und ein
    /// Absturz wäre dafür die falsche Antwort.
    @discardableResult
    public mutating func unregister(_ lookup: LiveProgrammeLayout.ChannelLookup) -> Bool {
        guard let count = counts[lookup] else { return false }
        guard count > 1 else {
            counts[lookup] = nil
            return true
        }
        counts[lookup] = count - 1
        return false
    }

    /// **Der Schlüsselwechsel einer Zeile als EINE Handlung.** Erst den alten abmelden, dann den
    /// neuen anmelden — getrennt aufgerufen wäre genau die Lücke offen, aus der der Fund entstand.
    ///
    /// Gibt zurück, ob der alte Schlüssel dadurch vollständig unsichtbar wurde.
    @discardableResult
    public mutating func rebook(
        from alt: LiveProgrammeLayout.ChannelLookup?,
        to neu: LiveProgrammeLayout.ChannelLookup
    ) -> Bool {
        guard let alt, alt != neu else {
            if alt == nil { register(neu) }
            return false
        }
        let wurdeUnsichtbar = unregister(alt)
        register(neu)
        return wurdeUnsichtbar
    }
}
