/// **Vertikale Fokus-Bänder der Startseite** (B-804, B-965).
///
/// tvOS sucht das nächste Ziel geometrisch. In einer horizontalen Poster-Rail liegt das nächste
/// Band oft weit links — unter einem Poster rechts daneben ist dann nichts, und der Wechsel
/// gelingt oder scheitert je nach horizontaler Position. Die Startseite schneidet deshalb in
/// Bänder: Bühne, die Poster jeder Reihe, der Anpassen-Knopf. Die View hängt eine Fokus-Sektion
/// genau dann an ein Element, wenn es in `bands` vorkommt.
///
/// Seit B-965 (Nutzerentscheid 2026-12-11) ist eine Reihenüberschrift nie mehr ein Fokusziel —
/// wie in der Apple-TV-App springt Hoch/Runter direkt von Posterreihe zu Posterreihe. Die
/// Reihenübersicht öffnet die „Alle anzeigen“-Kachel am Ende der Reihe; sie gehört zum Posterband.
///
/// `neighbor` ist die beabsichtigte Schrittfolge, keine Laufzeit-Navigation: Den Wechsel führt
/// die Fokus-Engine aus, sobald die Sektionen hängen. Die Tests halten die Folge, nicht den
/// geometrischen Weg von tvOS.
public enum HomeScreenFocusNavigation {
    public enum Direction: Equatable, Sendable {
        case up
        case down
    }

    /// Die Bänder von oben nach unten: je Reihe genau ein Posterband.
    public static func bands(
        hasHero: Bool,
        railCount: Int,
        hasCustomize: Bool
    ) -> [HomeScreenFocusBand] {
        var bands: [HomeScreenFocusBand] = []
        if hasHero {
            bands.append(.hero)
        }
        for index in 0..<max(railCount, 0) {
            bands.append(.railPosters(index))
        }
        if hasCustomize {
            bands.append(.customize)
        }
        return bands
    }

    /// Der direkte Nachbar in der vertikalen Kette. `nil` am Seitenende oder wenn das Band auf
    /// dieser Seite nicht vorkommt. Die horizontale Position ist absichtlich kein Eingang.
    public static func neighbor(
        of current: HomeScreenFocusBand,
        direction: Direction,
        in bands: [HomeScreenFocusBand]
    ) -> HomeScreenFocusBand? {
        guard let index = bands.firstIndex(of: current) else { return nil }
        switch direction {
        case .up:
            return index > 0 ? bands[index - 1] : nil
        case .down:
            return index + 1 < bands.count ? bands[index + 1] : nil
        }
    }
}

/// Ein vertikales Fokusziel der Startseite. Die Reihenfolge in
/// `HomeScreenFocusNavigation.bands` ist die Navigationsreihenfolge.
public enum HomeScreenFocusBand: Equatable, Sendable {
    case hero
    case railPosters(Int)
    case customize
}
