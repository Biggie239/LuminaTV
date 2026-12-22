import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

// B-908 P6-3b: Prüfnaht des Favoriten-Tabs, nur Debug-Builds (eigene Datei wie `SearchProbe`; die Produktionsdatei
// `FavoritesScreen+TitleList.swift` trägt nur die Rechnungen des Tabs).

/// Warum ein Ladelauf verworfen wurde (B-908 G2: die Übernahme `TitleFavoriteSettle`, die Prüfung, die zuerst griff). `retry`: Die Marke wich ab,
/// der aktuelle Lauf läuft einmal neu.
enum FavoritesDiscard: Equatable {
    case cancelled, lock, replaced, baseFailed, retry

    init(_ discard: TitleFavoriteSettle.Discard) {
        switch discard {
        case .cancelled: self = .cancelled
        case .lock: self = .lock
        case .replaced: self = .replaced
        case .baseFailed: self = .baseFailed
        }
    }
}

/// Wie ein Ladelauf des Tabs endete: übernommen, verworfen oder nach einem zusätzlichen Basislauf übernommen.
enum FavoritesLoadOutcome: Equatable {
    case adopted, fallback
    case discarded(FavoritesDiscard)
}

/// Wie ein Entfernen endete: über das heutige `toggle`, nichts geschrieben (Erfassung oder Marke weicht ab, die Seite lädt
/// neu), oder über Tickets. `failed` trägt die Ergebnisse der Tickets, die gelaufen sind; ein Teilerfolg heißt `failed`.
enum FavoritesRemoveResult: Equatable {
    case toggled, stale, applied
    case failed([TitleFavoriteOutcome])
}

#if DEBUG
/// **Prüfnaht des Favoriten-Tabs** (nur Debug, Muster `SearchProbe`): Je Quelle (die Tests haben je eine eigene) lassen sich
/// Läufe zählen, die Lesung und der Rückfall anhalten, Marke und Leser ersetzen und der Tab bei jeder Quittung eines Laufs
/// beobachten. Ohne Eintrag ändert sie nichts. Sie trägt weder Protokollzeilen noch Signposts.
@MainActor enum FavoritesProbe {
    /// Die gesetzten Ziele des Tabs (Stream-Kennung bzw. Serien-Schlüssel).
    struct Targets: Equatable {
        var movie: String?
        var series: String?
        var directory: String?
    }

    /// Die Quittung eines Ladelaufs mit den Karten, die der Tab danach zeigt (Kennungen), und den Händen eines Tests.
    struct Loaded {
        let outcome: FavoritesLoadOutcome
        let isGrouping: Bool
        let cards: [String]
        /// Die Karten, die der Tab **in diesem Augenblick** zeigt, unter derselben Anzeigebedingung wie der `body` (Ladezustand und Sperr-Epoche; auch bei
        /// einem verworfenen Lauf, `cards` ist dort leer).
        let shownCards: [String]
        let listGeneration: Int
        /// Ob der Tab in diesem Augenblick eine gemerkte Lesung hält (`titleList.held`).
        let hasHeldReading: Bool
        let tap: @MainActor (String) -> Void
        /// Entfernt die Karte mit dieser Kennung (der Weg des Kontextmenüs) aus der Test-Task.
        let remove: @MainActor (String) -> Void
        let targets: @MainActor () -> Targets
    }

    struct Hooks {
        /// Ein Ladelauf in Betriebsart hat begonnen.
        var loadStarted: (() -> Void)?
        /// Der Tick-Lauscher läuft (nur in Betriebsart).
        var listening: (() -> Void)?
        /// Ein Ladelauf ist zu Ende (übernommen, verworfen oder Rückfall). In Betriebsart meldet auch ein abgebrochener Lauf
        /// (`.discarded(.cancelled)`); nur ein abgebrochener Lauf des heutigen Wegs (ohne Betriebsart) meldet nichts.
        var loaded: ((Loaded) -> Void)?
        /// Nach der Lesung, vor den Prüfungen (Anhaltepunkt).
        var afterRead: (() async -> Void)?
        /// Nach dem zusätzlichen Basislauf, vor den erneuten Prüfungen (Anhaltepunkt).
        var afterFallback: (() async -> Void)?
        /// Der zusätzliche Basislauf hat gelesen.
        var baseRead: (() -> Void)?
        /// Ersetzt den Leser der Marke von jetzt.
        var markRead: ((ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey>)?
        /// Ein Listen-Tipp ist zu Ende (Reservierung freigegeben) — mit oder ohne gesetztes Ziel.
        var tapEnded: (() -> Void)?
        /// Ersetzt den Leser des gruppierten Einstiegs.
        var reader: ((GroupedEntryCandidates) async -> GroupedEntryResult?)?
        /// Der Ladeschlüssel des Tabs wurde ausgewertet (jede Auswertung des Auslösers im `body`): Quittung für „der Tab hat
        /// sich nach einer Zuweisung neu gezeichnet“.
        var keyEvaluated: (() -> Void)?
        /// Ein Entfernen ist zu Ende (mit dem Weg, den es nahm).
        var removeEnded: ((FavoritesRemoveResult) -> Void)?
        /// Die Detailseiten werden nicht gepusht (die Tests setzen nur das Ziel und lesen es).
        var suppressDestinations = false
        /// B-908 P6-7c-1b: Ersetzt die Lesung des Schreib-Tors für die entfernten Fassungen (nur Tests; Grundsatz 5).
        var writeGate: (() -> TitleGroupingReleaseGate.Snapshot)?
        /// B-908 G2: Ersetzt die Gruppenlesung des Tabs: eine Lesung (gilt), `nil` (die echte Lesung läuft) oder ein Wurf (Lesefehler). Sie sieht
        /// die Anfrage, also auch, ob es die Basislesung ist (`star`).
        var groupRead: ((TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading?)?
    }

    static var hooks: [UUID: Hooks] = [:]
}

extension FavoritesContent {
    var probeHooks: FavoritesProbe.Hooks? { activeSourceID.flatMap { FavoritesProbe.hooks[$0] } }

    func notifyProbeLoadStarted() { probeHooks?.loadStarted?() }
    func notifyProbeListening() { probeHooks?.listening?() }
    func notifyProbeBaseRead() { probeHooks?.baseRead?() }
    func notifyProbeTapEnded() { probeHooks?.tapEnded?() }
    func notifyProbeKeyEvaluated() { probeHooks?.keyEvaluated?() }
    func notifyProbeRemoved(_ result: FavoritesRemoveResult) { probeHooks?.removeEnded?(result) }

    func notifyProbeLoaded(_ outcome: FavoritesLoadOutcome, isGrouping: Bool) {
        guard let loaded = probeHooks?.loaded else { return }
        let shown: [String]
        if case .discarded = outcome { shown = [] } else { shown = cardIDs }
        let (cards, entries) = (channels, favoriteSeries)
        loaded(FavoritesProbe.Loaded(
            outcome: outcome, isGrouping: isGrouping, cards: shown, shownCards: (isLoading || !isDataPermitted) ? [] : cardIDs,
            listGeneration: titleList.listGeneration,
            hasHeldReading: titleList.held != nil,
            tap: { id in
                if let channel = cards.first(where: { FavoriteGridEntry.channel($0).id == id }) { selectCard(channel) }
                if let series = entries.first(where: { FavoriteGridEntry.series($0).id == id }) { selectCard(series) }
            },
            remove: { id in
                if let pair = titleCards().first(where: { $0.card.id == id }) { removeCard(pair.card) }
            },
            targets: {
                FavoritesProbe.Targets(
                    movie: movieTarget?.channel.streamID, series: seriesTarget?.channel.streamID,
                    directory: m3uSeriesTarget?.series.seriesKey
                )
            }
        ))
    }
}
#else
extension FavoritesContent {
    func notifyProbeLoadStarted() {}
    func notifyProbeListening() {}
    func notifyProbeBaseRead() {}
    func notifyProbeTapEnded() {}
    func notifyProbeKeyEvaluated() {}
    func notifyProbeRemoved(_ result: FavoritesRemoveResult) {}
    func notifyProbeLoaded(_ outcome: FavoritesLoadOutcome, isGrouping: Bool) {}
}
#endif
