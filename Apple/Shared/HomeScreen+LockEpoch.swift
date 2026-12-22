import Foundation
import IPTVModels
import IPTVSync

// B-876 PR 7b (Schicht B): Die Lese-Epoche der Startseite.
//
// **Die Regel (Plan `2026-11-15-b876-pr7-generationsfest.md`, §3):** Gefilterte Daten entstehen nur als
// Paar aus einer Lese-Klammer und leben nur unter der Lese-Epoche, für die sie gelesen wurden. Das
// Sperr-Urteil fällt deshalb in den Lesewegen des Pakets (`locks:`), und `railData` sowie die
// Entdecken-Sektionen tragen die Epoche, unter der sie gebaut wurden. Weicht sie ab — Wieder-Sperren,
// Entsperren, Import unter greifender Sperre —, zeigt die Startseite **synchron** die neutrale Fläche
// (vor jedem `await` des Neuaufbaus) und baut neu.
//
// Ohne PIN und in offener Sitzung ist die Epoche konstant: keine Abfrage, kein Neuaufbau mehr als bisher.

/// Das Urteil über Weiterschauen-Folgen ohne eigene Katalogzeile (Xtream-Folgen tragen ihre Serie, nicht
/// sich selbst, im Katalog). Es fällt asynchron im Aufbau (`ContentLockResolver`) und gilt nur für die
/// Epoche, unter der es gefällt wurde; fehlt es, bleibt die Folge unter greifender Sperre verborgen.
struct ContinueEpisodeVerdicts {
    var epoch: ContentLockEpoch?
    var allowed: Set<ProgressKey> = []

    func allows(_ key: ProgressKey, under current: ContentLockEpoch) -> Bool {
        current.permitsData(builtFor: epoch) && allowed.contains(key)
    }
}

extension HomeRailData {
    /// Die Reihen, die unter `current` gezeigt werden dürfen — sonst die neutrale Fläche (leer). Eine
    /// reine Entscheidung, damit sie ohne Ansicht prüfbar ist.
    func shown(under current: ContentLockEpoch) -> HomeRailData {
        current.permitsData(builtFor: epoch) ? self : HomeRailData()
    }
}

extension HomeContent {
    /// Die Lese-Epoche jetzt.
    var currentLockEpoch: ContentLockEpoch { parentalControl.lockEpoch }

    /// Ob die veröffentlichten Reihen unter der jetzigen Epoche gezeigt werden dürfen. Unter
    /// greifender Sperre nur bei gleichem Sperrstand **und** Katalog-Zähler; sonst immer.
    var isRailDataPermitted: Bool { currentLockEpoch.permitsData(builtFor: railData.epoch) }

    /// Was die Ansicht zeigt: die Reihen, wenn sie zulässig sind, sonst die neutrale Fläche. Jeder
    /// Leser von `railData`, der Karten **anzeigt, vorwärmt oder veröffentlicht**, liest hier.
    var shownRailData: HomeRailData { railData.shown(under: currentLockEpoch, favoritesKey: { currentFavoriteOverviewStamp }) }

    /// Ob ein laufender Aufbau, der unter `epoch` begann, noch schreiben darf: nicht abgebrochen, nicht von einer neueren
    /// Kennung seines `restartingTask` überholt (B-984; SwiftUI kann den Abbruch erst später zustellen) und die Epoche unter
    /// greifender Sperre unverändert. Steht an **jeder** Mutation von `railData` und der Entdecken-Sektionen.
    func isRailBuildCurrent(_ epoch: ContentLockEpoch) -> Bool {
        !Task.isCancelled && RestartingTaskRun.isCurrentRun && currentLockEpoch.permitsData(builtFor: epoch)
    }

    /// Ob der laufende Code noch schreiben darf, ohne Epochen-Bezug: nicht abgebrochen und nicht von einer neueren Kennung seines
    /// `restartingTask` überholt (B-984). Für die Zustellungen in `railData`, die nur Abbruch und Zulässigkeit prüfen; außerhalb eines
    /// solchen Laufs genau `!Task.isCancelled`.
    var isBuildAlive: Bool { !Task.isCancelled && RestartingTaskRun.isCurrentRun }

    /// Entdecken-Sektionen nur unter der Epoche, für die sie gelesen wurden.
    var isDiscoverDataPermitted: Bool { currentLockEpoch.permitsData(builtFor: discoverSectionsEpoch) }
}

/// Die Lesewege der Startseite, die eine Lese-Epoche tragen: der Katalog-Leser und die Epoche, unter
/// der gelesen wird. **Ein Wert statt zweier Parameter**, damit keine Lesestelle den Sperrstand
/// vergessen oder aus einem anderen Aufbau übernehmen kann.
struct LockedCatalogReads {
    let cache: ChannelCacheRepository
    let epoch: ContentLockEpoch

    var locks: ContentLockSnapshot { epoch.snapshot }
    /// Für die Kategorielisten (`groups`): in offener Sitzung mit Markierungsliste, die nichts verbirgt.
    var scope: ContentLockScope { epoch.scope }
}

/// Die Eingaben eines Bühnen-Aufbaus: Sitzungs-Seed der Würfelung und die Lese-Epoche, unter der er läuft.
struct HeroStageBuild {
    let seed: UInt64
    let epoch: ContentLockEpoch
}
