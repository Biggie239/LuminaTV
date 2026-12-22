import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

// B-908 P6-2: Prüfnaht der Suchseite, nur Debug-Builds (eigene Datei wie `HomeRebuildProbe`; die Produktionsdatei
// `SearchScreen+TitleList.swift` trägt nur die Rechnungen der Seite).

#if DEBUG
/// **Prüfnaht der Suchseite** (nur Debug, Muster `HomeRebuildProbe`): Je Quelle (die Tests haben je eine eigene) lassen
/// sich der Aufruf des Suchers beobachten, der Rücklauf des Suchers anhalten, die Marke und der Leser ersetzen und die
/// Seite beim Zuweisen der Treffer beobachten. Ohne Eintrag ändert sie nichts. Sie trägt weder Protokollzeilen noch
/// Signposts.
@MainActor enum SearchProbe {
    /// Was die Seite nach einer Zuweisung der Treffer zeigt (Karten-Kennungen) und wie ein Test sie antippt.
    struct Shown {
        let cards: [String]
        let hitsGeneration: Int
        let tap: @MainActor (String) -> Void
        let targets: @MainActor () -> Targets
    }

    /// Die gesetzten Ziele der Seite (Stream-Kennung bzw. Serien-Schlüssel).
    struct Targets: Equatable {
        var movie: String?
        var series: String?
        var directory: String?
    }

    struct Hooks {
        /// Ein Lauf hat den Sucher gerufen, mit der übergebenen Betriebsart (`nil` = heutiger Weg).
        var searched: ((TitleListMode?) -> Void)?
        /// Die Schlüsselaufgabe (`.task(id:)`) der Seite ist gestartet — vor der Entprellung, also synchron beim Neuzeichnen.
        /// Jeder Schlüsselwechsel, auch ein überflüssiger, wird so als Ereignis sichtbar (nicht erst nach 250 ms als Lauf).
        var keyTaskStarted: (() -> Void)?
        /// Zwischen Rücklauf des Suchers und den Prüfungen (Anhaltepunkt) — nach **jedem** Aufruf des Suchers, auch dem
        /// Rückfall ohne Betriebsart (Q5).
        var afterSearch: (() async -> Void)?
        /// Ersetzt den Leser der Marke von jetzt.
        var markRead: ((ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey>)?
        /// Ein Listen-Tipp ist zu Ende (Reservierung freigegeben) — mit oder ohne gesetztes Ziel.
        var tapEnded: (() -> Void)?
        /// Ersetzt den Leser des gruppierten Einstiegs.
        var reader: ((GroupedEntryCandidates) async -> GroupedEntryResult?)?
        /// Die Seite steht: Sie reicht einen Setter für den Suchtext (Tests geben so den Begriff ein; das Systemfeld der
        /// Leiste ist im Host nicht bedienbar).
        var queryReady: ((@escaping (String) -> Void) -> Void)?
        /// Die Treffer wurden geleert (`clearHits`).
        var cleared: (() -> Void)?
        /// Die Treffer wurden zugewiesen.
        var shown: ((Shown) -> Void)?
        /// Die Detailseiten werden nicht gepusht (die Tests setzen nur das Ziel und lesen es).
        var suppressDestinations = false
    }

    static var hooks: [UUID: Hooks] = [:]
}

extension SearchContent {
    var probeHooks: SearchProbe.Hooks? { activeSourceID.flatMap { SearchProbe.hooks[$0] } }

    func notifyProbeReady() { probeHooks?.queryReady?({ queryText = $0 }) }
    func notifyProbeCleared() { probeHooks?.cleared?() }
    func notifyProbeKeyTaskStarted() { probeHooks?.keyTaskStarted?() }
    func notifyProbeTapEnded() { probeHooks?.tapEnded?() }

    func notifyProbeShown() {
        guard let shown = probeHooks?.shown else { return }
        // Die Karten von jetzt: Ein späterer Tipp auf diese Kennung trifft auch dann die Karte von damals, wenn die Liste
        // inzwischen eine andere ist (Test „Karte nicht mehr angezeigt“).
        let cards = movieCards + seriesCards
        shown(SearchProbe.Shown(
            cards: cards.map(\.id), hitsGeneration: hitsGeneration,
            tap: { id in
                guard let card = cards.first(where: { $0.id == id }) else { return }
                select(card)
            },
            targets: {
                SearchProbe.Targets(
                    movie: movieTarget?.channel.streamID, series: seriesTarget?.channel.streamID,
                    directory: m3uSeriesTarget?.series.seriesKey
                )
            }
        ))
    }
}
#else
extension SearchContent {
    func notifyProbeReady() {}
    func notifyProbeCleared() {}
    func notifyProbeKeyTaskStarted() {}
    func notifyProbeTapEnded() {}
    func notifyProbeShown() {}
}
#endif
