import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4e-1 (Plan §28.8, App rein P1 bis P4 und gehostet R1 bis R9 am Ablauf `GroupedEntryRouting.finish`): Die
/// Prüfungen laufen am eigenen Baustein ohne Startseite, mit Händen, deren Leser angehalten und quittiert werden kann.
@MainActor
@Suite struct GroupedEntryHostedTests {
    private let source = UUID()

    private func row(_ id: String, _ name: String, group: String? = "G") -> CachedChannelSnapshot {
        CachedChannelSnapshot(
            streamID: id, name: name, groupTitle: group, kind: .vod, sourceID: source, titleKey: "t:1"
        )
    }

    private func deck(_ rows: [CachedChannelSnapshot]) -> TitleVersionDeck {
        TitleVersionDeck(
            entry: .film(sourceID: source, streamID: rows[0].streamID),
            scope: .init(sourceID: source, kind: .vod, titleKey: "t:1"), generation: nil, versions: rows
        )
    }

    private func world(
        revision: Int = 0, catalog: Int = 0, generation: Int = 0, navigation: Int = 0, tab: Int = 0, gate: Int = 0
    ) -> GroupedEntryWorld {
        GroupedEntryWorld(
            gate: .init(isOpen: true, generation: gate), revision: revision, catalogEpoch: catalog,
            catalogGeneration: generation, navigation: navigation, tab: tab
        )
    }

    // MARK: P1 bis P3: die Vorauswahl

    @Test func p1ReihenfolgeGemerktSpracheQualitaetPosition() {
        let rows = [row("a", "EN - Film HD"), row("b", "DE - Film HD"), row("c", "DE - Film 4K")]
        func pick(remembered: String?, languages: [String]) -> String? {
            guard case .channel(let landing)? = GroupedEntryPick.resolve(
                .channels(deck(rows), remembered: remembered, downloaded: []), preferredLanguages: languages
            ) else { return nil }
            return landing.streamID
        }
        #expect(pick(remembered: "a", languages: ["de-DE"]) == "a", "gemerkt vor Sprache")
        #expect(pick(remembered: nil, languages: ["de-DE"]) == "c", "Sprache, darin beste Qualität")
        #expect(pick(remembered: nil, languages: ["fr-FR"]) == "c", "keine Sprache passt: beste Qualität")
        let equal = [row("x", "Film"), row("y", "Film")]
        guard case .channel(let first)? = GroupedEntryPick.resolve(
            .channels(deck(equal), remembered: nil, downloaded: []), preferredLanguages: []
        ) else { Issue.record("erwartet: Ziel"); return }
        #expect(first.streamID == "x", "frühere Position bei Gleichstand")
    }

    @Test func p2OfflineNurGeladeneDannGemerkte() {
        let rows = [row("a", "Film 4K"), row("b", "Film SD"), row("c", "Film HD")]
        func pick(remembered: String?, downloaded: Set<String>) -> String? {
            guard case .channel(let landing)? = GroupedEntryPick.resolve(
                .channels(deck(rows), remembered: remembered, downloaded: downloaded), preferredLanguages: []
            ) else { return nil }
            return landing.streamID
        }
        #expect(pick(remembered: "a", downloaded: ["b"]) == "b", "A9: Downloads vor der gemerkten Fassung")
        #expect(pick(remembered: "c", downloaded: ["b", "c"]) == "c", "gemerkt innerhalb der geladenen")
        #expect(pick(remembered: nil, downloaded: []) == "a", "online: Qualität")
    }

    @Test func p3GemerkteAusserhalbDesDecksHatKeineWirkung() {
        let rows = [row("a", "Film SD"), row("b", "Film 4K")]
        let withRow = GroupedEntryPick.resolve(.channels(deck(rows), remembered: "fremd", downloaded: []), preferredLanguages: [])
        let withoutRow = GroupedEntryPick.resolve(.channels(deck(rows), remembered: nil, downloaded: []), preferredLanguages: [])
        #expect(withRow == withoutRow)
        #expect(GroupedEntryPick.resolve(.ungrouped) == nil && GroupedEntryPick.resolve(.entryExcluded) == nil)
    }

    // MARK: P4: die Tabelle der Prüfung

    @Test func p4TabelleVonMayApply() {
        let ticket = GroupedEntryTicket(order: 3, subject: GroupedEntryHarness.subject0, world: world(), isGrouping: true)
        func may(
            now: GroupedEntryWorld? = nil, holder: Int? = 3, open: Bool = true, cancelled: Bool = false,
            subject: GroupedEntrySubject? = GroupedEntryHarness.subject0
        ) -> Bool {
            GroupedEntryRouting.mayApply(ticket: ticket, now: GroupedEntryNow(
                world: now ?? world(), holder: holder, subject: subject, isTargetFree: open, isCancelled: cancelled
            ))
        }
        #expect(may())
        #expect(!may(cancelled: true), "Abbruch")
        #expect(!may(holder: 4) && !may(holder: nil), "ersetzter oder freigegebener Auftrag")
        #expect(!may(now: world(revision: 1)), "Sperrwechsel")
        #expect(!may(now: world(catalog: 1)), "Katalogwechsel ohne PIN")
        #expect(!may(now: world(generation: 1)), "Katalog-Generation")
        #expect(!may(now: world(navigation: 1)), "Stack ersetzt")
        #expect(!may(now: world(tab: 1)), "Tab gewechselt")
        #expect(!may(now: world(gate: 1)), "Tor umgeschaltet")
        #expect(!may(open: false), "anderes Ziel gesetzt")
        #expect(!may(subject: nil), "Karte oder Platz nicht mehr angezeigt")
        #expect(!may(subject: GroupedEntrySubject(id: "k", generation: 1, hidden: [])), "neu aufgebaut, dieselbe Kennung")
        #expect(!may(subject: GroupedEntrySubject(id: "k", generation: 0, hidden: ["vod|Movies EN"])), "Ausblendung geändert")
    }

    @Test func reservierungGibtNurDerHalterFrei() {
        var reservation = GroupedEntryReservation()
        let first = reservation.reserve()
        #expect(first == 1 && reservation.reserve() == nil, "zweiter Tipp abgelehnt")
        reservation.release(99)
        #expect(reservation.holder == 1, "ein Fremder gibt nichts frei")
        reservation.release(1)
        let second = reservation.reserve()
        #expect(second == 2)
        reservation.release(1)
        #expect(reservation.holder == 2, "alter Abschluss nach neuer Reservierung")
    }

    // MARK: Ablauf mit angehaltenem Leser

    private func candidates() -> GroupedEntryCandidates { .film([row("a", "Film 4K"), row("b", "Film HD")]) }
    private func landingResult() -> GroupedEntryResult {
        .channels(deck([row("a", "Film 4K"), row("b", "Film HD")]), remembered: "b", downloaded: [])
    }

    @Test func r1TippLeserAngehaltenFreigegebenGenauEinZielDieGewaehlteFassung() async {
        let harness = GroupedEntryHarness(world: world())
        harness.candidates = candidates()
        harness.result = landingResult()
        let ticket = harness.ticket()
        let task = await harness.runUntilReaderWaits(ticket)
        #expect(harness.applied.isEmpty, "solange der Leser wartet, gibt es kein Ziel")
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied == ["ziel:b"])
        #expect(harness.reservation.holder == nil, "der Auftrag gibt seine Reservierung frei")
    }

    @Test(arguments: ["revision", "catalog", "generation", "tab", "navigation", "gate"])
    func r2bisR4WeltWechseltWaehrendDesLesensKeinZiel(change: String) async {
        let harness = GroupedEntryHarness(world: world())
        harness.candidates = candidates()
        harness.result = landingResult()
        let task = await harness.runUntilReaderWaits(harness.ticket())
        switch change {
        case "revision": harness.current = world(revision: 1)
        case "catalog": harness.current = world(catalog: 1)
        case "generation": harness.current = world(generation: 1)
        case "tab": harness.current = world(tab: 1)
        case "navigation": harness.current = world(navigation: 1)
        default: harness.current = world(gate: 1)
        }
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty, "\(change): weder Ziel noch Blatt")
        #expect(harness.reservation.holder == nil)
    }

    /// Hin- und Rückwahl (A→B→A) ändert die Zähler dauerhaft: Das Ticket ist nicht wieder gültig.
    @Test func quelleOderTabHinUndZurueckGiltNichtWieder() async {
        let harness = GroupedEntryHarness(world: world(tab: 0))
        harness.candidates = candidates()
        harness.result = landingResult()
        let task = await harness.runUntilReaderWaits(harness.ticket())
        harness.current = world(tab: 1)
        harness.current = world(tab: 2) // zurück auf den Ausgangs-Tab: andere Generation
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty)
    }

    @Test func r5ZweiterTippWirdAbgelehnt() async {
        let harness = GroupedEntryHarness(world: world())
        let first = harness.ticket()
        #expect(first.order == 1)
        #expect(harness.ticket().order == -1, "die Reservierung hält der erste Auftrag")
    }

    @Test func r6AnderesZielInzwischenGesetztKeinZweitesZiel() async {
        let harness = GroupedEntryHarness(world: world())
        harness.candidates = candidates()
        harness.result = landingResult()
        let task = await harness.runUntilReaderWaits(harness.ticket())
        harness.isOpen = false
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty)
    }

    @Test func r8LesefehlerUndUngroupedUndEntryExcludedGehenDenBasisweg() async {
        for result in [nil, GroupedEntryResult.ungrouped, .entryExcluded] {
            let harness = GroupedEntryHarness(world: world())
            harness.candidates = candidates()
            harness.result = result
            let task = await harness.runUntilReaderWaits(harness.ticket())
            harness.goContinuation.yield()
            await task.value
            #expect(harness.applied == ["blatt"], "neu gerechneter Basisweg, nie ein Ziel aus dem Ergebnis")
        }
    }

    @Test func r9BetriebsartAusOderKeineKandidatenNullLeseraufrufe() async {
        let off = GroupedEntryHarness(world: world())
        off.candidates = candidates()
        await off.run(off.ticket(grouping: false))
        #expect(off.applied == ["blatt"] && off.readCalls == 0)
        let none = GroupedEntryHarness(world: world())
        none.candidates = nil
        await none.run(none.ticket())
        #expect(none.applied == ["blatt"] && none.readCalls == 0)
    }

    /// **Befund der Sichtprüfung (B-908 P4e-1):** Ein Bühnenplatz aus dem Neuzugangs-Scan (und eine Trend-Karte
    /// mit nur einem Treffer) trägt genau **eine** Fassung, der Titel hat im Deck aber mehrere (E6: Die Vorauswahl gilt
    /// für alle freien Fassungen des Titels). Der Ablauf überging den Leser bei weniger als zwei Kandidaten und öffnete
    /// immer die Fassung des Platzes, nie die gemerkte.
    @Test func r11EinzelnerKandidatLiestTrotzdemDasDeckUndOeffnetDieGemerkte() async {
        let harness = GroupedEntryHarness(world: world())
        harness.candidates = .film([row("a", "Film 4K")])
        harness.result = landingResult() // Deck mit a und b, gemerkt: b
        harness.goContinuation.yield() // der Leser antwortet sofort; ohne Aufruf bliebe es beim Blatt
        await harness.run(harness.ticket())
        #expect(harness.readCalls == 1)
        #expect(harness.applied == ["ziel:b"], "die gemerkte Fassung gewinnt, nicht die einzige Fassung des Platzes")
    }

    @Test func r7WelleVorDemErstenSchrittKeinZielUndFreigabe() async {
        let harness = GroupedEntryHarness(world: world())
        harness.candidates = candidates()
        let ticket = harness.ticket()
        harness.current = world(gate: 1) // Tor zu und wieder auf, bevor der Ablauf beginnt
        await harness.run(ticket)
        #expect(harness.applied.isEmpty && harness.readCalls == 0)
        #expect(harness.reservation.holder == nil)
    }

    @Test func ersetzterAuftragGibtDieReservierungDesNeuerenNichtFrei() async {
        let harness = GroupedEntryHarness(world: world())
        harness.candidates = candidates()
        harness.result = landingResult()
        let old = harness.ticket()
        harness.reservation.release(old.order) // z. B. Quelle gewechselt, Fach neu
        let newer = harness.ticket()
        await harness.run(old) // alter Auftrag trifft verspätet ein
        #expect(harness.applied.isEmpty, "er hält nichts")
        #expect(harness.reservation.holder == newer.order, "die neuere Reservierung bleibt")
    }

    @Test func candidatesMakeFiltertAusgeblendeteUndTrenntNachArt() {
        let rows = [row("a", "A", group: "Zu"), row("b", "B", group: "Auf")]
        #expect(GroupedEntryCandidates.make(resolution: .movie(rows), isGroupHidden: { $0 == "Zu" }) == .film([rows[1]]))
        #expect(GroupedEntryCandidates.make(resolution: .xtreamSeries(rows), isGroupHidden: { _ in false }) == .xtreamSeries(rows))
        #expect(GroupedEntryCandidates.make(resolution: .miss, isGroupHidden: { _ in false }) == nil)
    }
}

@MainActor
final class GroupedEntryHarness {
    var current: GroupedEntryWorld
    var reservation = GroupedEntryReservation()
    var isOpen = true
    var applied: [String] = []
    var readCalls = 0
    var result: GroupedEntryResult?
    var baseOutcome: String? = "blatt"
    var candidates: GroupedEntryCandidates?
    let reached: AsyncStream<Void>
    private let reachedContinuation: AsyncStream<Void>.Continuation
    private let go: AsyncStream<Void>
    let goContinuation: AsyncStream<Void>.Continuation

    init(world: GroupedEntryWorld) {
        current = world
        (reached, reachedContinuation) = AsyncStream<Void>.makeStream()
        (go, goContinuation) = AsyncStream<Void>.makeStream()
        (firstReached, firstReachedContinuation) = AsyncStream<Void>.makeStream()
        (firstGo, firstGoContinuation) = AsyncStream<Void>.makeStream()
    }

    static let subject0 = GroupedEntrySubject(id: "k", generation: 0, hidden: [])
    /// Der Auslöser von jetzt (`nil`: nicht mehr angezeigt).
    var subjectNow: GroupedEntrySubject? = GroupedEntryHarness.subject0
    var immediateCalls = 0
    /// Ersetzt `subjectNow` durch den echten Weg (z. B. `TrendingRailStore.subject`).
    var subjectProvider: (() -> GroupedEntrySubject?)?
    /// Läuft als erster Wartepunkt (z. B. der echte Abgleich des Trend-Speichers).
    var firstAction: (() async -> Void)?
    /// Angehaltener erster Wartepunkt (Trend: der Abgleich) mit Quittung.
    var pausesFirstWait = false
    let firstReached: AsyncStream<Void>
    private let firstReachedContinuation: AsyncStream<Void>.Continuation
    private let firstGo: AsyncStream<Void>
    let firstGoContinuation: AsyncStream<Void>.Continuation
    /// Ausblendungszeilen von jetzt für die Prüfung des Ziels (`nil`: Lesefehler).
    var hiddenRows: [HiddenGroup]? = []

    func ticket(grouping: Bool = true) -> GroupedEntryTicket {
        GroupedEntryTicket(order: reservation.reserve() ?? -1, subject: Self.subject0, world: current, isGrouping: grouping)
    }

    func hands() -> GroupedEntryHands {
        GroupedEntryHands(
            world: { self.current }, holder: { self.reservation.holder }, release: { self.reservation.release($0) },
            isSubjectOpen: { self.isOpen },
            subject: { self.subjectProvider?() ?? self.subjectNow },
            read: { _ in
                self.readCalls += 1
                self.reachedContinuation.yield()
                for await _ in self.go { break }
                return self.result
            },
            preferredLanguages: { [] }
        )
    }

    func run(_ ticket: GroupedEntryTicket) async {
        await GroupedEntryRouting.finish(
            ticket: ticket, hands: hands(),
            base: { .init(outcome: self.baseOutcome, candidates: self.candidates) },
            landing: { landing in
                if case .channel(let row) = landing { return "ziel:\(row.streamID)" }
                return nil
            },
            apply: { self.applied.append($0) }
        )
    }

    /// Startet den Ablauf, wartet auf die Quittung des Lesers (er ist dort angehalten) und gibt den Task zurück.
    func runUntilReaderWaits(_ ticket: GroupedEntryTicket) async -> Task<Void, Never> {
        let task = Task { await self.run(ticket) }
        for await _ in reached { break }
        return task
    }
}

extension GroupedEntryHarness {
    /// Der echte Auslöser (`GroupedEntryRouting.tap`) mit den Händen dieses Prüfstands.
    func tap(
        candidates: GroupedEntryCandidates?, known: Bool = true, grouping: Bool = true
    ) -> Task<Void, Never>? {
        GroupedEntryRouting.tap(
            entry: known ? .known(candidates) : .afterFirstWait, isGrouping: grouping,
            reserve: { self.reservation.reserve() }, hands: hands(),
            flow: .init(
                immediate: { self.immediateCalls += 1 },
                first: {
                    await self.firstAction?()
                    guard self.pausesFirstWait else { return }
                    self.firstReachedContinuation.yield()
                    for await _ in self.firstGo { break }
                },
                base: { .init(outcome: self.baseOutcome, candidates: self.candidates) },
                landing: { landing in
                    guard !GroupedEntryHidden.isHidden(landing, rows: self.hiddenRows),
                          case .channel(let row) = landing else { return nil }
                    return "ziel:\(row.streamID)"
                },
                apply: { self.applied.append($0) }
            )
        )
    }
}
