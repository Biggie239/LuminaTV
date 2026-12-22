import Foundation
import SwiftData
import IPTVModels

/// Entscheidet für die harte Grenze (B-876, Schicht A), ob ein Ziel gesperrt ist. Läuft als
/// `@ModelActor` abseits des Hauptakteurs; **jede Abfrage ist indexgestützt und gedeckelt:**
///
/// - die Zeilen eines Eintrags über `ChannelFetch.allByStreamID` (Index auf Quelle, Art, Kennung),
/// - die Serie einer Xtream-Episode über `seriesByExactTitle` mit `fetchLimit` (Quelle, Art, Titel),
/// - die Erwachsenen-Kategorien über die Gruppenzeilen **einer** Quelle und nur der gefragten Arten
///   (eine Zeile je Kategorie, nicht je Kanal).
///
/// Kein Katalog-Scan. Die Erwachsenen-Schlüssel werden je Aufruf in derselben Klammer gebildet wie
/// die Zeilen des Eintrags und nie gemerkt (B-876 PR 7a).
///
/// **Fail-closed:** Jeder Lesefehler, jede fehlende Zeile und jede Mehrdeutigkeit zählt als
/// gesperrt, sobald die Sperre greift. Ohne greifende Sperre (`.off`, `.unlocked`, leere Liste)
/// gibt es keinen Katalogzugriff und die Antwort ist immer `allowed`.
@ModelActor
public actor ContentLockResolver {
    public static func make(modelContainer: ModelContainer) -> ContentLockResolver {
        ContentLockResolver(modelContainer: modelContainer)
    }

    /// Zwei Kandidaten genügen, um „eindeutig" von „mehrdeutig" zu unterscheiden (Plan Abschnitt 6:
    /// eindeutig oder gesperrt). Ein Limit ist **nie** ein Beleg für Vollständigkeit.
    static let seriesTitleRowCap = 2

    /// Wie `make`, aber ausdrücklich abseits des UI-Executors: Ein `@ModelActor` bindet seinen
    /// `ModelContext` an den Executor, auf dem er erzeugt wird. Von einer View auf dem Hauptakteur
    /// erzeugt, liefen alle Abfragen auf der Main Queue (Muster `ChannelCacheRepository.makeBackground`).
    public static func makeBackground(modelContainer: ModelContainer) async -> ContentLockResolver {
        await Task.detached(priority: .userInitiated) {
            ContentLockResolver(modelContainer: modelContainer)
        }.value
    }

    /// Nur für Tests: Läuft dieser Akteur auf der Main Queue?
    func executesOnMainThread() -> Bool { Thread.isMainThread }

    public func verdict(for target: ContentLockTarget, snapshot: ContentLockSnapshot) -> ContentLockVerdict {
        Self.verdict(for: target, snapshot: snapshot, in: modelContext, generationReader: nil)
    }

    /// Wie `verdict(for:snapshot:)`, mit einspritzbarer Marker-Lesung (Testnaht, s.
    /// `ChannelFetch.readConsistently`).
    func verdict(
        for target: ContentLockTarget, snapshot: ContentLockSnapshot,
        generationReader: ChannelFetch.GenerationReader?
    ) -> ContentLockVerdict {
        Self.verdict(for: target, snapshot: snapshot, in: modelContext, generationReader: generationReader)
    }

    /// Synchrone Urteilsbildung auf dem `ModelContext` eines `@ModelActor`-Schreibers (B-933):
    /// erlaubt `FavoriteRepository` und `DownloadRegistry`, das Urteil hinter dem Tor-`await`
    /// ohne zusätzlichen Aktor-Wechsel direkt vor `ContentLockSnapshotBox.performOrderedMutation`
    /// zu fällen — mit genau derselben Klammer- und Fail-closed-Semantik wie `ContentLockResolver`.
    public nonisolated static func verdict(
        for target: ContentLockTarget, snapshot: ContentLockSnapshot, in modelContext: ModelContext
    ) -> ContentLockVerdict {
        verdict(for: target, snapshot: snapshot, in: modelContext, generationReader: nil)
    }

    nonisolated static func verdict(
        for target: ContentLockTarget, snapshot: ContentLockSnapshot,
        in modelContext: ModelContext, generationReader: ChannelFetch.GenerationReader?
    ) -> ContentLockVerdict {
        switch snapshot {
        case .off, .unlocked:
            return .allowed
        case .lockEverything:
            return .locked
        case .enforced(let list):
            guard list.canLockAnything else { return .allowed }
            do {
                return try decide(
                    target, snapshot: snapshot, list: list,
                    in: modelContext, generationReader: generationReader
                )
            } catch {
                return .locked
            }
        }
    }

    /// **Titel und Urteil in EINER Konsistenz-Klammer** (B-876 PR 7a): Die Gruppentitel des Eintrags
    /// und die Erwachsenen-Kategorien stammen aus derselben Generation. Zwei getrennte Lesungen
    /// konnten über einen Import hinweg zusammenfallen und einen Titel der neuen Generation gegen
    /// Schlüssel der alten prüfen.
    private nonisolated static func decide(
        _ target: ContentLockTarget, snapshot: ContentLockSnapshot, list: ContentLockList,
        in modelContext: ModelContext, generationReader: ChannelFetch.GenerationReader?
    ) throws -> ContentLockVerdict {
        func read(_ sourceID: UUID, _ kind: ChannelKind) -> LockedRead {
            LockedRead(sourceID: sourceID, kind: kind, locks: snapshot, generationReader: generationReader)
        }
        switch target {
        case .group(let key):
            return try read(key.sourceID, key.kind).run(in: modelContext) { _, filter in
                filter.allows(groupTitle: key.groupTitle) ? .allowed : .locked
            }
        case .channel(let key):
            let probe = EntryProbe(
                key: key, extraTitle: nil, seriesTitle: nil, allowsMissingRow: false, parentSeriesStreamID: nil,
                isXtreamEpisode: false, resolvesSeriesByTitle: false
            )
            return try decideEntry(probe, list: list, read: read(key.sourceID, key.kind), in: modelContext)
        case .playable(
            let sourceIDOrNil, let kind, let streamID, let groupTitle, let seriesTitle, let allowsMissing,
            let parentSeriesStreamID, let isXtreamEpisode, let resolvesSeriesByTitle
        ):
            // Ohne Quelle (lokale Datei ohne Katalogbezug) gibt es keine Kategorie, die greifen könnte.
            guard let source = sourceIDOrNil else { return .allowed }
            let probe = EntryProbe(
                key: LockedChannelKey(sourceID: source, kind: kind, streamID: streamID),
                extraTitle: groupTitle, seriesTitle: seriesTitle, allowsMissingRow: allowsMissing,
                parentSeriesStreamID: parentSeriesStreamID, isXtreamEpisode: isXtreamEpisode,
                resolvesSeriesByTitle: resolvesSeriesByTitle
            )
            return try decideEntry(probe, list: list, read: read(source, kind), in: modelContext)
        }
    }

    /// Was das Ziel über seine Zeilen verrät: die Kennung, ein bekannter Gruppentitel, der Serientitel
    /// (Xtream-Folge ohne eigene Zeile) und ob eine fehlende Zeile erlaubt ist (alter Download).
    private struct EntryProbe {
        let key: LockedChannelKey
        let extraTitle: String?
        let seriesTitle: String?
        let allowsMissingRow: Bool
        /// Elternserie einer Xtream-Folge: wird in der Klammer nachgeschlagen, nie aus einem Titel geglaubt.
        let parentSeriesStreamID: String?
        /// Die Kennung ist die einer Xtream-Folge: nie als Serienzeile nachschlagen (s. `ContentLockTarget`).
        let isXtreamEpisode: Bool
        /// Die Serie darf über ihren Titel gesucht werden (eindeutig oder gesperrt).
        let resolvesSeriesByTitle: Bool
    }

    /// Kategorien eines Eintrags: seine Zeilen, ein bekannter Gruppentitel und — für eine
    /// Xtream-Folge ohne eigene Zeile — die Serie über ihren Titel. Fehlt alles, ist der Eintrag
    /// gesperrt (fail-closed), außer bei einem alten Download (`allowsMissingRow`): Er bleibt
    /// sichtbar und spielbar (Nutzerentscheid 5; es gibt dafür keine Einzelsperre). Eine Xtream-Folge
    /// (`isXtreamEpisode`) wird nie unter ihrer eigenen Kennung nachgeschlagen. Gesperrt ist der Eintrag, sobald **eine** seiner
    /// Zeilen gesperrt ist (dieselbe Kennung kann in mehreren Gruppen stehen, M3U-Duplikate). Ein
    /// leerer Titel ist derselbe Eimer wie `nil`; der Filter faltet ihn.
    private nonisolated static func decideEntry(
        _ probe: EntryProbe, list: ContentLockList, read: LockedRead, in modelContext: ModelContext
    ) throws -> ContentLockVerdict {
        let key = probe.key
        return try read.run(in: modelContext) { generation, filter in
            let scope = ChannelFetch.Scope(sourceID: key.sourceID, kind: key.kind, activeGeneration: generation)
            // Eine Xtream-Folge hat keine Zeile unter ihrer eigenen Kennung: Dort stünde — wenn überhaupt —
            // eine fremde Serie mit zufällig gleicher Nummer (B-876 PR 8).
            var titles = probe.isXtreamEpisode ? [] : try modelContext.fetch(
                ChannelFetch.allByStreamID(streamID: key.streamID, scope: scope)
            ).map(\.groupTitle)
            if let extraTitle = probe.extraTitle { titles.append(extraTitle) }
            // B-876 PR 7b: Die Elternserie wird in dieser Klammer über ihre Kennung nachgeschlagen
            // (Index auf Quelle, Art, Kennung) und urteilt mit ihrer **heutigen** Kategorie. Fehlt die
            // Zeile in der aktuellen Generation, ist die Folge gesperrt (fail-closed).
            if let parentID = probe.parentSeriesStreamID {
                let parents = try modelContext.fetch(ChannelFetch.allByStreamID(streamID: parentID, scope: scope))
                    .map(\.groupTitle)
                guard !parents.isEmpty else { return .locked }
                titles += parents
            }
            // Der Serientitel ist eine Zuordnung für ältere Zeilen ohne Elternkennung (alte Downloads) und
            // für Weiterschauen (`resolvesSeriesByTitle`). Eine Online-Folge ohne Elternkennung und ohne
            // diese Erlaubnis hat keine Zuordnung: sie bleibt gesperrt (fail-closed).
            let mayUseSeriesTitle = !probe.isXtreamEpisode || probe.allowsMissingRow || probe.resolvesSeriesByTitle
            // Ein alter Xtream-Download ohne Elternkennung hat nur seinen gespeicherten Titel: Der darf die
            // heutige Serie nicht kurzschließen — der eindeutige Titel-Nachschlag läuft zusätzlich in
            // derselben Klammer (B-876 PR 8). Alle anderen Ziele behalten „nur wenn sonst nichts da ist".
            let alsoByTitle = probe.isXtreamEpisode && probe.parentSeriesStreamID == nil && probe.allowsMissingRow
            if titles.isEmpty || alsoByTitle, key.kind == .series, mayUseSeriesTitle,
               let seriesTitle = probe.seriesTitle {
                let candidates = try modelContext.fetch(
                    ChannelFetch.seriesByExactTitle(scope: scope, title: seriesTitle, limit: Self.seriesTitleRowCap)
                ).map(\.groupTitle)
                // Eindeutig oder gesperrt: Mehrere gleichnamige Serien lassen sich ohne eigene Zeile
                // der Folge nicht zuordnen; keine Zuordnung (leer) folgt der Regel für fehlende Zeilen.
                if candidates.count > 1 { return .locked }
                titles += candidates
            }
            if titles.isEmpty {
                // Keine Zuordnung: nur ein alter Download bleibt sichtbar (Nutzerentscheid 5).
                return probe.allowsMissingRow ? .allowed : .locked
            }
            if list.lockedChannels.contains(key) { return .locked }
            return titles.allSatisfy { filter.allows(groupTitle: $0) } ? .allowed : .locked
        }
    }
}
