import Foundation
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-2 (Plan §30.b B, Auslöser „Tipp“): der gruppierte Einstieg für eine **Listenkarte**. Der Ablauf selbst
// (Reservierung, Ticket, Leser, Prüfung an der Schreibstelle) ist der unveränderte `GroupedEntryRouting`; hier stehen
// nur die Hände einer Liste. Der Kandidat ist die Karte selbst — die Liste zeigt genau eine freie Fassung, und das Deck
// des Titels kennt der Leser. Ein Blatt „Welche Fassung?“ gibt es hier nie: Jeder Rückfall (`.ungrouped`,
// `.entryExcluded`, Lesefehler, ausgeblendete Zielgruppe) ist der Basisweg der angetippten Karte.

/// **Alles, was ein Listen-Tipp von der Fläche liest und schreibt**, als Werte und Closures: Der Auftrag fängt weder die
/// Ansicht noch einen Modifier ein (Lehre #848). Jede Closure läuft auf dem Hauptakteur und liest **frisch**.
struct GroupedEntryListSurface {
    /// Die Welt von jetzt (Zähler und Tor), ein Wert für Ticket und Prüfung.
    var world: @MainActor () -> GroupedEntryWorld
    /// Reserviert den Tipp-Weg; `nil`, wenn schon ein Auftrag hält (Doppeltipp).
    var reserve: @MainActor () -> Int?
    var holder: @MainActor () -> Int?
    var release: @MainActor (Int) -> Void
    /// Der Zähler der Trefferliste: steigt bei jeder Zuweisung und beim Leeren. Dieselbe Kennung in einer neuen Liste ist
    /// ein anderer Auslöser.
    var listGeneration: @MainActor () -> Int
    /// Ob die Karte in der **tatsächlich angezeigten** Liste steht.
    var isShown: @MainActor (String) -> Bool
    /// Ob das Ziel noch frei ist (kein Ziel, kein Spieler gesetzt).
    var isTargetFree: @MainActor () -> Bool
    /// Die Ausblendungszeilen der Quelle von jetzt aus dem Speicher; `nil` bei Lesefehler.
    var hiddenRows: @MainActor () -> [HiddenGroup]?
    /// Die Quelle von jetzt; `nil`, wenn es sie nicht mehr gibt.
    var source: @MainActor () -> SourceSnapshot?
    /// Der Leser (zweites Warten); `nil` bei Lesefehler. Nie eine Freigabe.
    var read: @MainActor (GroupedEntryCandidates) async -> GroupedEntryResult?
    /// Der Basisweg **dieser Karte von jetzt** (Quelle von jetzt, Route wie heute); `nil` ohne Detailweg.
    var base: @MainActor () -> CatalogHeroPickedTarget?
    /// Setzt das Ziel.
    var apply: @MainActor (CatalogHeroPickedTarget) -> Void
    /// Der heutige synchrone Weg (Betriebsart aus).
    var immediate: @MainActor () -> Void
    var preferredLanguages: @MainActor () -> [String] = { Locale.preferredLanguages }
}

enum GroupedEntryListTap {
    /// **Der Plan einer Karte mit Detailweg**, aus Werten: der Kandidat (die Karte selbst) und das Ziel des Basisweges.
    /// Die **einzige** Zuordnung Route → Ziel dieses Einstiegs.
    struct Plan {
        let candidates: GroupedEntryCandidates
        /// Die Quelle, gegen die der Basisweg frisch gelesen wird.
        let sourceID: UUID?
        /// Das Ziel des Basisweges für die Quelle von jetzt.
        let target: (SourceSnapshot) -> CatalogHeroPickedTarget
    }

    /// Film- oder Xtream-Serien-Karte nach Route. Direktwiedergabe hat keinen Detailweg und damit keinen Plan — sie geht
    /// wörtlich den heutigen Weg, ohne Leser.
    static func plan(route: ChannelRoute, snapshot: CachedChannelSnapshot) -> Plan? {
        switch route {
        case .movieDetail:
            Plan(candidates: .film([snapshot]), sourceID: snapshot.sourceID) {
                .movie(ChannelDetailTarget(channel: snapshot, source: $0))
            }
        case .seriesDetail:
            Plan(candidates: .xtreamSeries([snapshot]), sourceID: snapshot.sourceID) {
                .xtreamSeries(ChannelDetailTarget(channel: snapshot, source: $0))
            }
        case .directPlay: nil
        }
    }

    /// M3U-Serienkarte (Verzeichnis-Eintrag).
    static func plan(series: CachedSeriesSnapshot) -> Plan {
        Plan(candidates: .directory([series]), sourceID: series.sourceID) {
            .m3uSeries(M3USeriesDetailTarget(series: series, source: $0))
        }
    }

    /// **Der Tipp auf eine Listenkarte** mit Detailweg (Film, Xtream-Serie, M3U-Serie). Betriebsart aus: der heutige
    /// Weg ohne Reservierung und ohne Leser. Sonst Ticket beim Auslöser und ein Auftrag aus Werten und Händen.
    @MainActor @discardableResult
    static func tap(
        cardID: String, candidates: GroupedEntryCandidates, isGrouping: Bool, surface: GroupedEntryListSurface
    ) -> Task<Void, Never>? {
        let hands = GroupedEntryHands(
            world: surface.world, holder: surface.holder, release: surface.release,
            isSubjectOpen: surface.isTargetFree, subject: { subject(cardID: cardID, surface: surface) },
            read: surface.read, preferredLanguages: surface.preferredLanguages
        )
        return GroupedEntryRouting.tap(
            entry: .known(candidates), isGrouping: isGrouping, reserve: { surface.reserve() }, hands: hands,
            flow: .init(
                immediate: { surface.immediate() },
                base: { .init(outcome: surface.base(), candidates: candidates) },
                landing: { outcome(for: $0, surface: surface) },
                apply: { surface.apply($0) }
            )
        )
    }

    /// **Der Auslöser von jetzt:** Karte in der tatsächlich angezeigten Liste, Zähler der Liste und Fingerabdruck der
    /// Ausblendungen — frisch gelesen. `nil`: Die Karte steht nicht mehr da.
    @MainActor
    static func subject(cardID: String, surface: GroupedEntryListSurface) -> GroupedEntrySubject? {
        guard surface.isShown(cardID) else { return nil }
        return GroupedEntrySubject(
            id: cardID, generation: 0, hidden: GroupedEntryHidden.fingerprint(surface.hiddenRows()),
            list: surface.listGeneration()
        )
    }

    /// Das Ziel der gewählten Fassung. Die Gruppe des Ziels muss jetzt nachweislich sichtbar sein (frisch gelesen, ein
    /// Lesefehler gilt als ausgeblendet); sonst gilt der Basisweg der angetippten Karte.
    @MainActor
    static func outcome(for landing: GroupedEntryPick.Landing, surface: GroupedEntryListSurface) -> CatalogHeroPickedTarget? {
        guard !GroupedEntryHidden.isHidden(landing, rows: surface.hiddenRows()), let source = surface.source() else { return nil }
        return CatalogHeroPickedTarget(landing: landing, source: source)
    }
}
