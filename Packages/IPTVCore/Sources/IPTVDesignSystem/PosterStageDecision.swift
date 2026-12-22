import Foundation

/// **Entscheidungslogik der Plakat-Darstellung** (B-882): rein und ohne Rendering prüfbar.
///
/// Die Variante gilt je Modus und Gerät, **nie je Titel** — sonst spränge die Bühnenhöhe beim
/// Folienwechsel (B-427).
public enum PosterStageDecision {
    /// Plakate ab dieser Breite (Pixel) dürfen auf die Bühne, kleinere nur in die Leisten
    /// (Nutzerentscheid 2026-11-13).
    public static let minimumStagePosterPixelWidth = 400

    public enum Eligibility: Sendable, Equatable {
        case eligible
        case tooSmall
        /// Die Breite ist noch nicht bekannt (nicht gemerkt, nicht auf der Platte).
        case unknown
    }

    public static func eligibility(sourcePixelWidth: Int?) -> Eligibility {
        guard let sourcePixelWidth else { return .unknown }
        return sourcePixelWidth >= minimumStagePosterPixelWidth ? .eligible : .tooSmall
    }

    // MARK: - Varianten

    /// Die Bühnenvariante der **Apple TV**. iPhone und iPad entscheiden nach Fensterbreite und Fensterform
    /// (`HomeStageMetrics.arrangement`), nicht nach Gerät (B-898 R3b).
    public enum StageVariant: Sendable, Equatable {
        /// Szenenbild mit Beschriftung darunter.
        case backdropCaption
        /// Plakat links, Text daneben.
        case programmheftSplit
    }

    /// Welche Darstellung die Detailseite der **Apple TV** trägt. iPhone und iPad entscheiden nach
    /// Fensterbreite und Fensterform (`DetailStageMetrics.arrangement`), nicht nach Gerät.
    public enum DetailVariant: Sendable, Equatable {
        /// Szenenbild oben, Text darunter.
        case backdropOnTop
        /// Plakat links, Text daneben.
        case programmheftSplit
    }

    /// Die Bühnenvariante der **Apple TV**: im Modus „Plakat“ zweigeteilt, sonst Szenenbild. Hängt nur an der
    /// Wahl, nie am Gerät oder Fenster (B-898 R3b). iPhone und iPad entscheiden nach Fensterbreite und
    /// Fensterform (`HomeStageMetrics.arrangement`).
    public static func tvStageVariant(style: ArtworkPresentationStyle) -> StageVariant {
        style == .poster ? .programmheftSplit : .backdropCaption
    }

    /// Die Detailvariante der **Apple TV**: im Modus „Plakat" zweigeteilt, sonst Szenenbild. iPhone und
    /// iPad entscheiden nach Fensterbreite und Fensterform (`DetailStageMetrics.arrangement`), nicht nach
    /// Gerät (B-898 R5a, Nutzerentscheid 2026-11-22). Hängt nur an der Wahl, nie am Titel (B-427).
    public static func tvDetailVariant(style: ArtworkPresentationStyle) -> DetailVariant {
        style == .poster ? .programmheftSplit : .backdropOnTop
    }

    /// Die Reservezeile der Detailseite bleibt, wenn Angaben nachkommen können: bei Xtream oder
    /// aktiver Anreicherung. M3U ohne Anreicherung bekommt keine leere Zeile (Nutzerentscheid
    /// 2026-11-12).
    public static func reservesMetaRow(isXtream: Bool, enrichmentActive: Bool) -> Bool {
        isXtream || enrichmentActive
    }

    // MARK: - Auswahl der Bühnentitel

    /// Ein Kandidat für die Bühne mit der bekannten Plakatbreite (`nil` = unbekannt).
    public struct StageCandidate<ID: Hashable & Sendable>: Sendable {
        public let id: ID
        public let sourcePixelWidth: Int?

        public init(id: ID, sourcePixelWidth: Int?) {
            self.id = id
            self.sourcePixelWidth = sourcePixelWidth
        }
    }

    public struct StageSelection<ID: Hashable & Sendable>: Sendable {
        /// Die Titel für die Bühne, in der Reihenfolge der Kandidaten.
        public let ids: [ID]
        /// `true`, wenn kein Plakat die Mindestbreite erreicht und die Grenze gelockert wurde.
        public let isRelaxed: Bool

        public init(ids: [ID], isRelaxed: Bool) {
            self.ids = ids
            self.isRelaxed = isRelaxed
        }
    }

    /// Bevorzugt Kandidaten mit bekannter Breite ab `minimumStagePosterPixelWidth`. Erreicht
    /// **keiner** die Grenze, wird sie gelockert: Dann dürfen auch kleinere und unbekannte auf die
    /// Bühne — lieber unscharf als leer (Nutzerentscheid 2026-11-13). Die Reihenfolge bleibt.
    public static func selectStageTitles<ID: Hashable & Sendable>(
        from candidates: [StageCandidate<ID>]
    ) -> StageSelection<ID> {
        let eligible = candidates.filter {
            eligibility(sourcePixelWidth: $0.sourcePixelWidth) == .eligible
        }
        if !eligible.isEmpty {
            return StageSelection(ids: eligible.map(\.id), isRelaxed: false)
        }
        return StageSelection(ids: candidates.map(\.id), isRelaxed: !candidates.isEmpty)
    }
}

// MARK: - Nachziehen der Bühne (Durchgang 2)

extension PosterStageDecision {
    /// **Die Bühne nach der Netzprüfung (Durchgang 2) — nachträglich wird nichts entfernt.**
    ///
    /// - War Durchgang 1 **gelockert** (kein Plakat erreichte die Grenze), bleibt die Bühne, wie
    ///   sie steht: Die jetzt bekannten Breiten liegen in der Merkliste, der nächste reguläre
    ///   Neuaufbau wechselt dann von selbst. Mitten in der Anzeige zu tauschen wäre ein Sprung.
    /// - Sonst bleiben alle gezeigten Titel; freie Plätze bis `limit` füllen die neu bestätigten
    ///   Titel (`refreshed.ids`, nur Plakate ab der Grenze), deterministisch nach `seed`.
    ///
    /// Rückgabe: die endgültige Reihenfolge — erst `current`, dann die Zugänge.
    public static func extendStage(
        current: [String], wasRelaxed: Bool, refreshed: StageSelection<String>,
        limit: Int, seed: UInt64
    ) -> [String] {
        guard !wasRelaxed, !refreshed.isRelaxed, current.count < limit else { return current }
        let shown = Set(current)
        let additions = refreshed.ids.filter { !shown.contains($0) }
        return current + HeroSlideSelection.pick(
            candidates: additions, seed: seed, limit: limit - current.count
        )
    }
}

// MARK: - Durchgang 2 bei wechselnder Herkunft (B-979)

extension PosterStageDecision {
    /// Was Durchgang 2 mit der gezeigten Bühne tut.
    public struct NetworkPassPlan: Equatable, Sendable {
        /// Gezeigte Titel, die bleiben (bei Neuaufbau leer).
        public let kept: [String]
        /// Titel, die dazukommen — beim Neuaufbau alle bestätigten, die der Bauer nach `seed` zieht.
        public let additions: [String]
        /// `true`: Die Bühne wird nach der eigenen Bildentscheidung neu gebaut; ihre Lockerung gilt ab jetzt.
        public let isRebuild: Bool

        public init(kept: [String], additions: [String], isRebuild: Bool) {
            self.kept = kept
            self.additions = additions
            self.isRebuild = isRebuild
        }
    }

    /// **Durchgang 2 erweitert nur eine Bühne derselben Herkunft** (Kategorie bzw. Favoriten).
    ///
    /// Stammt die gezeigte Bühne aus einer anderen Herkunft — etwa eine gelockerte Kategorie-Bühne, weil in
    /// Durchgang 1 noch kein Favoritenplakat bekannt war —, gelten weder ihre Folien noch ihre Lockerung: Durchgang 2
    /// baut aus `refreshed` neu. **Eine leere Bühne gilt ebenso als Neuaufbau**: Es gibt nichts zu
    /// erhalten, und die erstmals gefundenen Plakate sollen nach ihrer eigenen Bildentscheidung erscheinen (lieber
    /// unscharf als leer). Bei gleicher Herkunft und gezeigten Titeln gilt unverändert `extendStage`.
    ///
    /// - Parameter sameOrigin: die gezeigten Titel, wenn sie aus derselben Herkunft stammen; `nil` bei anderer Herkunft.
    public static func networkPass(
        sameOrigin current: [String]?, wasRelaxed: Bool,
        refreshed: StageSelection<String>, limit: Int, seed: UInt64
    ) -> NetworkPassPlan {
        guard let current, !current.isEmpty else {
            return NetworkPassPlan(kept: [], additions: refreshed.ids, isRebuild: true)
        }
        let extended = extendStage(
            current: current, wasRelaxed: wasRelaxed, refreshed: refreshed, limit: limit, seed: seed
        )
        return NetworkPassPlan(kept: current, additions: Array(extended.dropFirst(current.count)), isRebuild: false)
    }
}
