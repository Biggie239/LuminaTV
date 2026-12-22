import Foundation

/// **Die Staffelwahl einer Serienseite als Wert mit Herkunft** (B-908 P5d, Plan §29.29.2 A, Nutzerentscheid E14).
///
/// Die Seite hält bisher nur ein Etikett. Mit dem Titelstand kommt eine zweite Quelle hinzu: Eine **automatisch aus
/// einem Fremdstand** gewählte Startstaffel (`.titleStand`) soll auf die eigene Startstaffel zurückspringen, sobald der
/// Fremdstand nicht mehr gilt (Sperre, Ausblendung, neuer Lauf). Eine vom Nutzer **selbst angetippte** Staffel
/// (`.user`) bleibt. Dazu muss die Seite die Herkunft unterscheiden — dieser Typ tut es, ohne Oberfläche.
///
/// - `label`: die gewählte Staffel; bei `.titleStand` die Staffel des Titelstands.
/// - `ownLabel`: die eigene Wahl der Seite; bei `.titleStand` der festgehaltene Rückfall, sonst `label`. Der
///   `SeasonSelectionResolver` der Seite löst immer auf `ownLabel` auf, nie auf der Titel-Staffel (SG7).
/// - `shown(titleStandValid:)`: was die Seite beim Zeichnen zeigt; bei `.titleStand` und ungültigem Stand der Rückfall.
public struct SeriesSeasonSelection: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// Die eigene Auflösung der Seite (Startstaffel, Wechsel der Liste) — nichts festgehalten.
        case automatic
        /// Weiterschauen-Vorauswahl (B-495).
        case preferred
        /// Übernahme einer Fassungswahl.
        case carried
        /// Vom Nutzer angetippt.
        case user
        /// Automatisch aus einem Fremdstand gewählt; `ownFallback` ist die eigene Staffel der Seite (kann `nil` sein).
        case titleStand(ownFallback: String?)
    }

    public private(set) var label: String?
    public private(set) var origin: Origin

    public init() {
        label = nil
        origin = .automatic
    }

    /// Die eigene Wahl: bei `.titleStand` der Rückfall, sonst `label`.
    public var ownLabel: String? {
        if case .titleStand(let fallback) = origin { return fallback }
        return label
    }

    /// Neuer Ladelauf: nichts gewählt, nichts festgehalten.
    public mutating func reset() {
        label = nil
        origin = .automatic
    }

    public mutating func setPreferred(_ label: String?) {
        self.label = label
        origin = .preferred
    }

    public mutating func setCarried(_ label: String?) {
        self.label = label
        origin = .carried
    }

    public mutating func setUser(_ label: String?) {
        self.label = label
        origin = .user
    }

    /// Übernimmt die **eigene** Auflösung (Ergebnis des `SeasonSelectionResolver` auf `ownLabel`). Ändert sie die eigene
    /// Wahl, gilt sie als automatisch gewählt (`.automatic`); bleibt sie gleich, bleibt auch die Herkunft. Bei
    /// `.titleStand` ändert sich nur der Rückfall — die Titel-Staffel bleibt, bis `adoptTitleStand` oder `dropTitleStand`
    /// über sie entscheidet.
    public mutating func settleOwn(_ resolved: String?) {
        guard resolved != ownLabel else { return }
        if case .titleStand = origin {
            origin = .titleStand(ownFallback: resolved)
        } else {
            label = resolved
            origin = .automatic
        }
    }

    /// Wählt die Staffel des Titelstands — **nur aus `.automatic` oder `.titleStand`**; eine Vorauswahl, eine Übernahme
    /// und ein Tipp des Nutzers bleiben unberührt. Ohne Staffel oder mit der eigenen Staffel gibt es nichts Fremdes:
    /// dann gilt die eigene Wahl (wie `dropTitleStand`).
    public mutating func adoptTitleStand(_ label: String?) {
        switch origin {
        case .preferred, .carried, .user:
            return
        case .automatic, .titleStand:
            let fallback = ownLabel
            guard let label, label != fallback else {
                dropTitleStand()
                return
            }
            self.label = label
            origin = .titleStand(ownFallback: fallback)
        }
    }

    /// Der Titelstand gilt nicht mehr: Der Rückfall wird die Wahl, die Herkunft ist wieder `.automatic`.
    public mutating func dropTitleStand() {
        guard case .titleStand(let fallback) = origin else { return }
        label = fallback
        origin = .automatic
    }

    /// Was die Seite zeigt: bei `.titleStand` und ungültigem Stand der eigene Rückfall (im selben Zeichnen), sonst `label`.
    public func shown(titleStandValid: Bool) -> String? {
        guard case .titleStand(let fallback) = origin else { return label }
        return titleStandValid ? label : fallback
    }
}
