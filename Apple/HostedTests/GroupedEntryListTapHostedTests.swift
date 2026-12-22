import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-2 (Plan §30.d SH8–SH14): der Listen-Tipp am echten Auslöser (`GroupedEntryListTap` über
/// `GroupedEntryRouting.tap`), mit angehaltenem Leser und Quittung. Die Hände liefern Zähler, Fingerabdruck und Quelle
/// wie die Suchseite; Ordnung nur über Halter, Quittungen und Zähler.
@MainActor
@Suite struct GroupedEntryListTapHostedTests {
    private let sourceID = UUID()

    private func snapshot(_ id: String, group: String = "Frei", kind: ChannelKind = .vod) -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: id, name: "Moonlit Platform", groupTitle: group, kind: kind, sourceID: sourceID, titleKey: "t:1")
    }

    private func deck(remembered: String) -> GroupedEntryResult {
        .channels(
            TitleVersionDeck(
                entry: .film(sourceID: sourceID, streamID: "a"), scope: .init(sourceID: sourceID, kind: .vod, titleKey: "t:1"),
                generation: nil, versions: [snapshot("a"), snapshot("b", group: "Movies EN")]
            ),
            remembered: remembered, downloaded: []
        )
    }

    private func name(_ target: CatalogHeroPickedTarget) -> String {
        switch target {
        case .movie(let value): "film:\(value.channel.streamID)"
        case .xtreamSeries(let value): "serie:\(value.channel.streamID)"
        case .m3uSeries(let value): "verzeichnis:\(value.series.seriesKey)"
        }
    }

    /// Eine Seite aus Werten: dieselben Closures, die die Suchseite füllt.
    private final class Fake {
        var reservation = GroupedEntryReservation()
        var world = GroupedEntryWorld(
            gate: .init(isOpen: true, generation: 0), revision: 0, catalogEpoch: 0, catalogGeneration: 0, navigation: 0, tab: 0
        )
        var listGeneration = 1
        var shown: Set<String> = ["karte-a"]
        var targetFree = true
        var hiddenRows: [HiddenGroup]? = []
        var result: GroupedEntryResult?
        var applied: [String] = []
        var immediateCalls = 0
        var readCalls = 0
        let reached: AsyncStream<Void>
        private let reachedContinuation: AsyncStream<Void>.Continuation
        private let go: AsyncStream<Void>
        let goContinuation: AsyncStream<Void>.Continuation
        let source = SourceSnapshot(copying: Source(kind: .xtream, displayName: "Test", credentialRef: UUID()))

        init() {
            (reached, reachedContinuation) = AsyncStream.makeStream(of: Void.self)
            (go, goContinuation) = AsyncStream.makeStream(of: Void.self)
        }

        @MainActor func surface(
            base: CatalogHeroPickedTarget?, name: @escaping (CatalogHeroPickedTarget) -> String
        ) -> GroupedEntryListSurface {
            GroupedEntryListSurface(
                world: { self.world }, reserve: { self.reservation.reserve() }, holder: { self.reservation.holder },
                release: { self.reservation.release($0) }, listGeneration: { self.listGeneration },
                isShown: { self.shown.contains($0) }, isTargetFree: { self.targetFree }, hiddenRows: { self.hiddenRows },
                source: { self.source },
                read: { _ in
                    self.readCalls += 1
                    self.reachedContinuation.yield()
                    for await _ in self.go { break }
                    return self.result
                },
                base: { base }, apply: { self.applied.append(name($0)) },
                immediate: { self.immediateCalls += 1 }, preferredLanguages: { [] }
            )
        }
    }

    private func fixture() -> (Fake, GroupedEntryListSurface) {
        let fake = Fake()
        fake.result = deck(remembered: "b")
        let base = CatalogHeroPickedTarget.movie(ChannelDetailTarget(channel: snapshot("a"), source: fake.source))
        return (fake, fake.surface(base: base, name: name))
    }

    private func tap(_ surface: GroupedEntryListSurface, grouping: Bool = true) -> Task<Void, Never>? {
        GroupedEntryListTap.tap(cardID: "karte-a", candidates: .film([snapshot("a")]), isGrouping: grouping, surface: surface)
    }

    private func waitForReader(_ fake: Fake) async { for await _ in fake.reached { break } }

    /// SH8: Der Leser liefert die gemerkte Fassung B; das Ziel ist B, auch wenn die Karte A zeigt.
    @Test func sh8TheReaderPicksTheRememberedVersion() async throws {
        let (fake, surface) = fixture()
        let task = try #require(tap(surface))
        await waitForReader(fake)
        fake.goContinuation.yield()
        await task.value
        #expect(fake.applied == ["film:b"])
        #expect(fake.reservation.holder == nil)
    }

    /// SH9: Die Welt wechselt, während der Leser wartet (Sperre, Katalog, Tor, Tab): kein Ziel.
    @Test(arguments: ["revision", "catalog", "gate", "tab"])
    func sh9AWorldChangeWhileTheReaderWaitsSetsNoTarget(change: String) async throws {
        let (fake, surface) = fixture()
        let task = try #require(tap(surface))
        await waitForReader(fake)
        let w = fake.world
        func world(
            gate: TitleGroupingReadGate.Snapshot? = nil, revision: Int? = nil, catalog: Int? = nil, tab: Int? = nil
        ) -> GroupedEntryWorld {
            GroupedEntryWorld(
                gate: gate ?? w.gate, revision: revision ?? w.revision, catalogEpoch: catalog ?? w.catalogEpoch,
                catalogGeneration: catalog ?? w.catalogGeneration, navigation: w.navigation, tab: tab ?? w.tab
            )
        }
        switch change {
        case "revision": fake.world = world(revision: 1)
        case "catalog": fake.world = world(catalog: 1)
        case "gate": fake.world = world(gate: .init(isOpen: true, generation: 1))
        default: fake.world = world(tab: 1)
        }
        fake.goContinuation.yield()
        await task.value
        #expect(fake.applied.isEmpty, "\(change): weder Ziel noch Basisweg")
        #expect(fake.reservation.holder == nil)
    }

    /// SH10: Ausblenden, während der Leser wartet: der Fingerabdruck im Auslöser entwertet den Auftrag.
    @Test func sh10HidingWhileTheReaderWaitsSetsNoTarget() async throws {
        let (fake, surface) = fixture()
        let task = try #require(tap(surface))
        await waitForReader(fake)
        fake.hiddenRows = [HiddenGroup(sourceID: sourceID, kind: .vod, groupTitle: "Irgendeine")]
        fake.goContinuation.yield()
        await task.value
        #expect(fake.applied.isEmpty)
    }

    /// SH10b: Liefert der Leser ein Ziel in einer ausgeblendeten Gruppe (bei unverändertem Fingerabdruck der Karte),
    /// gilt der Basisweg der angetippten Karte. Rot, wenn `isHidden` entfällt.
    @Test func sh10bATargetInAHiddenGroupFallsBackToTheTappedCard() async throws {
        let (fake, surface) = fixture()
        fake.hiddenRows = [HiddenGroup(sourceID: sourceID, kind: .vod, groupTitle: "Movies EN")] // Ziel B liegt dort
        let task = try #require(tap(surface))
        await waitForReader(fake)
        fake.goContinuation.yield()
        await task.value
        #expect(fake.applied == ["film:a"], "der Basisweg der angetippten Karte, kein Blatt")
    }

    /// SH11: Lesefehler, `.ungrouped` und `.entryExcluded` gehen denselben Basisweg; nie ein Blatt.
    @Test(arguments: ["fehler", "ungrouped", "ausgeschlossen"])
    func sh11EveryFallbackIsTheBaseOfTheTappedCard(kind: String) async throws {
        let (fake, surface) = fixture()
        switch kind {
        case "fehler": fake.result = nil
        case "ungrouped": fake.result = .ungrouped
        default: fake.result = .entryExcluded
        }
        let task = try #require(tap(surface))
        await waitForReader(fake)
        fake.goContinuation.yield()
        await task.value
        #expect(fake.applied == ["film:a"])
    }

    /// SH12: Doppeltipp: der zweite Tipp wird abgelehnt (kein Auftrag, kein Basisweg); am Ende genau ein Ziel.
    @Test func sh12ADoubleTapRunsOnce() async throws {
        let (fake, surface) = fixture()
        let first = try #require(tap(surface))
        await waitForReader(fake)
        #expect(tap(surface) == nil)
        #expect(fake.immediateCalls == 0)
        fake.goContinuation.yield()
        fake.goContinuation.yield() // ein zweiter Leser (nur ohne Reservierung) bliebe sonst für immer angehalten
        await first.value
        #expect(fake.applied == ["film:b"])
        #expect(fake.readCalls == 1)
    }

    /// SH13: Eine neue Trefferliste mit derselben Karte entwertet den wartenden Auftrag (Zähler der Liste).
    @Test func sh13ANewListWithTheSameCardInvalidatesTheWaitingTap() async throws {
        let (fake, surface) = fixture()
        let task = try #require(tap(surface))
        await waitForReader(fake)
        fake.listGeneration += 1
        fake.goContinuation.yield()
        await task.value
        #expect(fake.applied.isEmpty)
    }

    /// Die Karte steht nicht mehr in der Liste: kein Auftrag, kein Leser.
    @Test func aCardThatIsNotShownAnymoreStartsNothing() {
        let (fake, surface) = fixture()
        fake.shown = []
        #expect(tap(surface) == nil)
        #expect(fake.readCalls == 0 && fake.reservation.holder == nil)
    }

    /// SH1 (Tipp): Betriebsart aus: der heutige synchrone Weg, ohne Reservierung und ohne Leser.
    @Test func theModeOffTapIsTheSynchronousBaseWithoutAReader() {
        let (fake, surface) = fixture()
        #expect(tap(surface, grouping: false) == nil)
        #expect(fake.immediateCalls == 1 && fake.readCalls == 0 && fake.reservation.holder == nil)
    }

    /// SH14: Karten mit Direktwiedergabe haben keinen Plan und damit keinen Leser; Film und Xtream-Serie sind die Karte
    /// selbst, und ihr Basisweg folgt der Route, mit der Quelle von jetzt.
    @Test func sh14DirectPlayHasNoPlanAndDetailRoutesAreTheCardItself() throws {
        let row = snapshot("a")
        let source = SourceSnapshot(copying: Source(kind: .xtream, displayName: "Test", credentialRef: UUID()))
        #expect(GroupedEntryListTap.plan(route: .directPlay, snapshot: row) == nil)
        let movie = try #require(GroupedEntryListTap.plan(route: .movieDetail, snapshot: row))
        #expect(movie.candidates.count == 1 && movie.sourceID == sourceID)
        if case .movie(let target) = movie.target(source) { #expect(target.channel == row) } else { Issue.record("Film ohne Filmziel") }
        let series = try #require(GroupedEntryListTap.plan(route: .seriesDetail, snapshot: row))
        if case .xtreamSeries(let rows) = series.candidates { #expect(rows == [row]) } else { Issue.record("Serie ohne Kandidat") }
        if case .xtreamSeries(let target) = series.target(source) { #expect(target.channel == row) } else { Issue.record("Serie ohne Serienziel") }
    }
}
