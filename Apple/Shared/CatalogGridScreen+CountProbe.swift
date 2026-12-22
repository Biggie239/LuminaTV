import Foundation
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-7c-2a: Prüfnaht der Zahl an der Zeile „Favoriten“, nur Debug-Builds (Muster `FavoritesProbe`). Ohne Eintrag ändert sie nichts
// und trägt weder Protokollzeilen noch Titel. Die Verwerfungsgründe sind die des Tabs (`FavoritesDiscard`).

/// Wie ein Zähllauf endete: übernommen, nach dem Rückfall übernommen oder verworfen.
enum CatalogCountOutcome: Equatable {
    case adopted(Int), fallback(Int)
    case discarded(FavoritesDiscard)
}

#if DEBUG
@MainActor enum CatalogCountProbe {
    struct Hooks {
        /// `loadGroups` hat begonnen (erste Anweisung, vor jedem `await`).
        var started: (() -> Void)?
        /// Ein Zähllauf ist zu Ende; auch ein verworfener meldet sich.
        var finished: ((CatalogCountOutcome) -> Void)?
        /// Die vorbereitete Zahl blieb stehen, es gibt keinen Zähllauf (Gegenstück zu `started`).
        var kept: (() -> Void)?
        /// Die Zahl, die die Zeile zeigt (`nil`: nichts gilt), bei jeder Änderung und beim Aufbau.
        var shown: ((Int?) -> Void)?
        /// Nach der Lesung, vor den Prüfungen der Übernahme (Anhaltepunkt).
        var afterRead: (() async -> Void)?
        /// Nach dem Rückfall, vor den erneuten Prüfungen (Anhaltepunkt).
        var afterFallback: (() async -> Void)?
        /// Ersetzt die Gruppenlesung: eine Lesung (gilt), `nil` (die echte Lesung läuft) oder ein Wurf (Lesefehler); sie sieht die Anfrage.
        var groupRead: ((TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading?)?
        /// Ersetzt den Leser der Ausblendungsmarke von jetzt.
        var markRead: ((ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey>)?
        /// Ersetzt die Lesung des Schreib-Tors (Grundsatz 5): Die Umgebung des Tests öffnet das echte Tor nicht.
        var writeGate: (() -> TitleGroupingReleaseGate.Snapshot)?
    }

    static var hooks: [UUID: Hooks] = [:]
}

extension CatalogGroupContent {
    var probeHooks: CatalogCountProbe.Hooks? { activeSourceID.flatMap { CatalogCountProbe.hooks[$0] } }
    func notifyCountStarted() { probeHooks?.started?() }
    func notifyCountFinished(_ outcome: CatalogCountOutcome) { probeHooks?.finished?(outcome) }
    func notifyCountPreparedKept() { probeHooks?.kept?() }
    func notifyCountShown(_ count: Int?) { probeHooks?.shown?(count) }
}
#else
extension CatalogGroupContent {
    func notifyCountStarted() {}
    func notifyCountFinished(_ outcome: CatalogCountOutcome) {}
    func notifyCountPreparedKept() {}
}
#endif
