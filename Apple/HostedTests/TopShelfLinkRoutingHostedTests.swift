import Foundation
import Testing
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-747 PR 1: Wahrheitstabelle der Entscheidungsregel `TopShelfLinkRouting.destination`.
/// Lebt hier (nicht im Paket), weil die Regel `ChannelRouting` und `Source` aus der App nutzt.
///
/// **Was dieser Test zeigt, nicht mehr:** die reine Entscheidung Link+Quelle+Snapshot → Ziel.
/// Er instanziiert weder den Navigation-Modifier noch `onOpenURL` — der Konsum-Pfad läuft
/// `#if os(tvOS)` und wird in diesem iOS-Hosted-Ziel nicht kompiliert (dokumentierte Grenze,
/// Muster `SourceSettingsRoutingHostedTests`). Den echten Sprung prüft die Geräteabnahme (PR 4).
@Suite struct TopShelfLinkRoutingHostedTests {
    private func makeLink(kind: ChannelKind, sourceID: UUID, streamID: String = "42") -> TopShelfDeepLink {
        TopShelfDeepLink(kind: kind, sourceID: sourceID, streamID: streamID)!
    }

    private func makeSnapshot(kind: ChannelKind, sourceID: UUID, streamID: String = "42") -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: streamID, name: "Titel", kind: kind, sourceID: sourceID)
    }

    @Test func xtreamMovieResolvesToMovieDestination() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .vod, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: source, snapshot: makeSnapshot(kind: .vod, sourceID: source.id)
        )
        guard case .movie(let snapshot, let sourceSnapshot)? = destination else {
            Issue.record("erwartet .movie, war \(String(describing: destination))")
            return
        }
        #expect(snapshot.streamID == "42")
        #expect(sourceSnapshot.id == source.id)
    }

    /// B-421: auch M3U-Filme haben eine Detailseite — die Regel muss das mittragen.
    @Test func m3uMovieResolvesToMovieDestination() {
        let source = Source(kind: .m3uURL, displayName: "Testanbieter A")
        let link = makeLink(kind: .vod, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: source, snapshot: makeSnapshot(kind: .vod, sourceID: source.id)
        )
        #expect(destination != nil)
        if case .series = destination { Issue.record("M3U-Film darf nicht als Serie routen") }
    }

    @Test func xtreamSeriesResolvesToSeriesDestination() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .series, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: source, snapshot: makeSnapshot(kind: .series, sourceID: source.id)
        )
        guard case .series? = destination else {
            Issue.record("erwartet .series, war \(String(describing: destination))")
            return
        }
    }

    /// Entscheid Nr. 7 (Plan): M3U-Serien routen `directPlay` — der Link wird verworfen,
    /// nie abgespielt.
    @Test func m3uSeriesIsDiscarded() {
        let source = Source(kind: .m3uURL, displayName: "Testanbieter A")
        let link = makeLink(kind: .series, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: source, snapshot: makeSnapshot(kind: .series, sourceID: source.id)
        )
        #expect(destination == nil)
    }

    /// Wiedergabe kann dieser Weg nicht auslösen — Live ist immer `directPlay`.
    @Test func liveIsDiscarded() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .live, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: source, snapshot: makeSnapshot(kind: .live, sourceID: source.id)
        )
        #expect(destination == nil)
    }

    /// Regel 6: Nur die aktive Quelle ist sichtbarer Kontext — ein Link auf eine andere
    /// Quelle wird verworfen, auch wenn deren Katalog den Kanal kennte.
    @Test func linkToForeignSourceIsDiscarded() {
        let active = Source(kind: .xtream, displayName: "Testanbieter B")
        let foreignID = UUID()
        let link = makeLink(kind: .vod, sourceID: foreignID)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: active, snapshot: makeSnapshot(kind: .vod, sourceID: foreignID)
        )
        #expect(destination == nil)
    }

    @Test func withoutActiveSourceEverythingIsDiscarded() {
        let sourceID = UUID()
        let link = makeLink(kind: .vod, sourceID: sourceID)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: nil, snapshot: makeSnapshot(kind: .vod, sourceID: sourceID)
        )
        #expect(destination == nil)
    }

    @Test func unknownChannelIsDiscarded() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .vod, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(for: link, activeSource: source, snapshot: nil)
        #expect(destination == nil)
    }

    // MARK: Warte-Regel

    /// Der Kaltstartfall, der den Blocker ausgeloest hat: Der Link steht bereits, `@Query`
    /// hat aber noch nichts geliefert. Vorher wurde er hier geloescht und war fuer immer weg.
    @Test func pendingLinkSurvivesEmptySourcesAndResolvesWhenTheyArrive() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .vod, sourceID: source.id)

        let whileLoading = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: [], activeSourceID: source.id
        )
        #expect(whileLoading.keepPending)
        #expect(whileLoading.source == nil)

        let afterArrival = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: [source], activeSourceID: source.id
        )
        #expect(!afterArrival.keepPending)
        #expect(afterArrival.source?.id == source.id)
    }

    /// Aktive Kennung gesetzt, zugehoerige Zeile noch nicht geliefert — ebenfalls Ladefall.
    @Test func pendingLinkWaitsWhileActiveSourceRowIsMissing() {
        let activeID = UUID()
        let other = Source(kind: .m3uURL, displayName: "Andere")
        let link = makeLink(kind: .vod, sourceID: activeID)
        let resolution = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: [other], activeSourceID: activeID
        )
        #expect(resolution.keepPending)
    }

    /// Fremde Quelle wird ENDGUELTIG verworfen, nicht geparkt — ein geparkter Link wuerde
    /// nach einem spaeteren Quellenwechsel ungefragt eine Detailseite oeffnen.
    @Test func linkToForeignSourceIsDiscardedPermanently() {
        let active = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .vod, sourceID: UUID())
        let resolution = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: [active], activeSourceID: active.id
        )
        #expect(!resolution.keepPending)
        #expect(resolution.source == nil)
    }

    /// Quellen vorhanden, aber keine aktiv: gegenstandslos, nicht Ladefall.
    @Test func withoutActiveSourceButLoadedSourcesTheLinkIsDiscarded() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .vod, sourceID: source.id)
        let resolution = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: [source], activeSourceID: nil
        )
        #expect(!resolution.keepPending)
        #expect(resolution.source == nil)
    }

    /// Frische Installation ohne jede Quelle: warten, nicht wegwerfen — die Quellen koennen
    /// per iCloud noch eintreffen.
    @Test func withoutAnySourcesTheLinkWaits() {
        let link = makeLink(kind: .vod, sourceID: UUID())
        let resolution = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: [], activeSourceID: nil
        )
        #expect(resolution.keepPending)
    }

    // MARK: - Gueltigkeit nach der Katalogabfrage

    /// Der Normalfall: Nichts hat sich waehrend der Abfrage geaendert, das Ergebnis zaehlt.
    @Test func theStillCurrentTicketIsApplied() {
        let quelle = UUID()
        let link = makeLink(kind: .vod, sourceID: quelle)
        #expect(TopShelfLinkRouting.mayApplyResult(
            for: link,
            resolvedSourceID: quelle,
            pendingLink: link,
            activeSourceID: quelle,
            isCancelled: false
        ))
    }

    /// Waehrend der Abfrage traf ein ZWEITER Link ein. Das alte Ergebnis darf weder
    /// navigieren noch den neuen Wunsch konsumieren.
    @Test func aStaleResultDoesNotOverwriteANewerLink() {
        let quelle = UUID()
        let alt = makeLink(kind: .vod, sourceID: quelle, streamID: "42")
        let neu = makeLink(kind: .vod, sourceID: quelle, streamID: "99")
        #expect(!TopShelfLinkRouting.mayApplyResult(
            for: alt,
            resolvedSourceID: quelle,
            pendingLink: neu,
            activeSourceID: quelle,
            isCancelled: false
        ))
    }

    /// Waehrend der Abfrage wechselte die aktive Quelle. Der Link ist derselbe Wert
    /// geblieben — der Linkvergleich allein wuerde hier also durchwinken.
    @Test func aStaleResultDoesNotApplyAfterTheActiveSourceChanged() {
        let alteQuelle = UUID()
        let link = makeLink(kind: .vod, sourceID: alteQuelle)
        #expect(!TopShelfLinkRouting.mayApplyResult(
            for: link,
            resolvedSourceID: alteQuelle,
            pendingLink: link,
            activeSourceID: UUID(),
            isCancelled: false
        ))
    }

    /// Der Nutzer hat waehrend der Abfrage die Quelle ganz abgewaehlt.
    @Test func aStaleResultDoesNotApplyWithoutAnyActiveSource() {
        let quelle = UUID()
        let link = makeLink(kind: .vod, sourceID: quelle)
        #expect(!TopShelfLinkRouting.mayApplyResult(
            for: link,
            resolvedSourceID: quelle,
            pendingLink: link,
            activeSourceID: nil,
            isCancelled: false
        ))
    }

    /// Der wartende Link wurde zwischenzeitlich konsumiert oder verworfen.
    @Test func aStaleResultDoesNotApplyWhenNothingIsPendingAnymore() {
        let quelle = UUID()
        let link = makeLink(kind: .vod, sourceID: quelle)
        #expect(!TopShelfLinkRouting.mayApplyResult(
            for: link,
            resolvedSourceID: quelle,
            pendingLink: nil,
            activeSourceID: quelle,
            isCancelled: false
        ))
    }

    /// Abgebrochene Aufgabe: Auch wenn sonst alles passt, wird nichts mehr angewandt.
    @Test func aCancelledTaskAppliesNothing() {
        let quelle = UUID()
        let link = makeLink(kind: .vod, sourceID: quelle)
        #expect(!TopShelfLinkRouting.mayApplyResult(
            for: link,
            resolvedSourceID: quelle,
            pendingLink: link,
            activeSourceID: quelle,
            isCancelled: true
        ))
    }

    /// Ein Snapshot, dessen Art nicht zur Link-Art passt (Katalog hat sich seit dem Schreiben
    /// der Bühne geändert), wird verworfen statt umgedeutet.
    @Test func kindMismatchBetweenLinkAndSnapshotIsDiscarded() {
        let source = Source(kind: .xtream, displayName: "Testanbieter B")
        let link = makeLink(kind: .series, sourceID: source.id)
        let destination = TopShelfLinkRouting.destination(
            for: link, activeSource: source, snapshot: makeSnapshot(kind: .vod, sourceID: source.id)
        )
        #expect(destination == nil)
    }

    // MARK: - B-877: Ausgeblendete Bereiche

    private func hiddenSectionsLink(_ kind: ChannelKind) -> TopShelfDeepLink {
        TopShelfDeepLink(kind: kind, sourceID: UUID(), streamID: "42")!
    }

    @Test func topShelfLinkOpensWithAllSectionsVisible() {
        let alle = ContentSection.allCases

        #expect(TopShelfLinkRouting.mayOpen(hiddenSectionsLink(.vod), visible: alle))
        #expect(TopShelfLinkRouting.mayOpen(hiddenSectionsLink(.series), visible: alle))
    }

    @Test func topShelfLinkIsDiscardedWithoutHome() {
        #expect(!TopShelfLinkRouting.mayOpen(hiddenSectionsLink(.vod), visible: [.films, .series, .liveTV]))
    }

    @Test func topShelfLinkIsDiscardedForAHiddenKind() {
        #expect(!TopShelfLinkRouting.mayOpen(hiddenSectionsLink(.vod), visible: [.home, .series, .liveTV]))
        #expect(!TopShelfLinkRouting.mayOpen(hiddenSectionsLink(.series), visible: [.home, .films, .liveTV]))
        #expect(TopShelfLinkRouting.mayOpen(hiddenSectionsLink(.series), visible: [.home, .series]))
    }
}
