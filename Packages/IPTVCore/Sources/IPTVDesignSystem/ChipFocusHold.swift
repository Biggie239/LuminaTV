/// **Hält den Fokus auf einem gerade gewählten Chip, wenn der Inhalt darunter wechselt** (B-898 R8a-3, nur Apple TV).
///
/// **Der Fehler, den es behebt:** Wählt man „HD“ oder „★“ und die Gruppe hat keine Treffer, tauscht der Bildschirm die Liste gegen
/// den Leerzustand. Das System vergibt den Fokus dabei neu — gemessen: Der Fokus des Chips fällt binnen rund 20 ms auf `nil` und
/// landet wenige Millisekunden später auf der ersten Pille („Alle“), obwohl der Klick von „HD“ kam. Kein App-Code setzt „Alle“.
///
/// **Die Regel (reine Rechnung, ohne Oberfläche):** Ein Klick auf einen **anderen** Chip bei **nicht leerem** Inhalt schaltet die
/// Haltung scharf (`arm`). Kommt der Fokus danach **innerhalb der Frist** auf einem anderen Chip an, **während der Inhalt leer
/// ist**, ist das der Sprung — das Ziel ist der geklickte Chip (`target`). In allen anderen Fällen passiert nichts: kein Klick auf
/// denselben Chip, kein Klick bei schon leerem Inhalt (dort bleibt der Fokus nachweislich stehen), kein Fokus nach der Frist (der
/// Nutzer bewegt sich selbst), kein nicht leerer Inhalt (keine Neuvergabe, die Liste trägt den Fokus selbst).
public struct ChipFocusHold: Equatable, Sendable {
    /// Frist, in der ein Fokuswechsel nach dem Klick als Sprung gilt. Gemessen: Sprung 8 bis 22 ms nach dem Klick; Faktor 5 auf den
    /// größten Wert ergibt 110 ms, Untergrenze 150 ms (Spielraum für den langsamen Simulator), Obergrenze 500 ms (darunter bleibt
    /// eine echte Nutzerbewegung nach dem Klick sicher außerhalb: Ein Druck der Fernbedienung braucht länger).
    public static let window: Duration = .milliseconds(150)

    /// Der geklickte Chip, auf dem der Fokus bleiben soll.
    public let chip: String
    /// Zeitpunkt des Klicks auf der **monotonen** Uhr: Eine Änderung der Systemzeit verlängert oder verkürzt die Frist nicht.
    public let armedAt: ContinuousClock.Instant

    /// Schaltet die Haltung scharf — oder gibt `nil`, wenn kein Sprung zu erwarten ist.
    /// - Parameters:
    ///   - clicked: der geklickte Chip.
    ///   - selection: die Auswahl **vor** dem Klick.
    ///   - contentIsEmpty: Ist der Inhalt **vor** dem Klick schon leer?
    public static func arm(clicked: String, selection: String, contentIsEmpty: Bool, now: ContinuousClock.Instant) -> ChipFocusHold? {
        guard clicked != selection, !contentIsEmpty else { return nil }
        return ChipFocusHold(chip: clicked, armedAt: now)
    }

    /// Der Chip, auf den der Fokus zurückgesetzt werden soll — oder `nil`.
    /// - Parameters:
    ///   - arrivedAt: der Chip, auf dem der Fokus gerade angekommen ist (`nil` = kein Chip fokussiert).
    ///   - contentIsEmpty: Ist der Inhalt **jetzt** leer?
    public func target(arrivedAt: String?, contentIsEmpty: Bool, now: ContinuousClock.Instant) -> String? {
        guard let arrivedAt, arrivedAt != chip, contentIsEmpty, !isExpired(now: now) else { return nil }
        return chip
    }

    /// Nach der Frist gilt die Haltung nicht mehr.
    public func isExpired(now: ContinuousClock.Instant) -> Bool {
        armedAt.duration(to: now) > Self.window
    }
}
