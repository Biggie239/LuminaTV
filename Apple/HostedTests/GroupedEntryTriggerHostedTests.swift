import Foundation
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P4e-1 (Klasse „Ein Rücklauf wirkt nur unter der Identität seiner Entstehung“): Tests am
/// Auslöser `GroupedEntryRouting.tap`, den Bühne und Trend-Karte benutzen, mit angehaltenem Leser bzw. angehaltenem
/// ersten Wartepunkt und Quittung. Die Hände liefern die Zähler und die Identität des Auslösers wie die Ansichten.
@MainActor
@Suite struct GroupedEntryTriggerHostedTests {
    private let source = UUID()

    private func row(_ id: String, group: String = "Filme") -> CachedChannelSnapshot {
        CachedChannelSnapshot(streamID: id, name: "Moonlit Platform", groupTitle: group, kind: .vod, sourceID: source, titleKey: "t:1")
    }

    private func deckResult(remembered: String = "b") -> GroupedEntryResult {
        let rows = [row("a"), row("b", group: "Movies EN")]
        return .channels(
            TitleVersionDeck(
                entry: .film(sourceID: source, streamID: "a"), scope: .init(sourceID: source, kind: .vod, titleKey: "t:1"),
                generation: nil, versions: rows
            ),
            remembered: remembered, downloaded: []
        )
    }

    private func harness() -> GroupedEntryHarness {
        let harness = GroupedEntryHarness(world: GroupedEntryWorld(
            gate: .init(isOpen: true, generation: 0), revision: 0, catalogEpoch: 0, catalogGeneration: 0, navigation: 0, tab: 0
        ))
        harness.candidates = .film([row("a")])      // der Platz trägt nur die Fassung „Filme“
        harness.result = deckResult()
        return harness
    }

    private func waitForReader(_ harness: GroupedEntryHarness) async {
        for await _ in harness.reached { break }
    }

    // MARK: Doppeltipp auf der Bühne

    @Test func doppeltippVorFreigabeNullZieleDanachDasZielDerErstenAuswahl() async throws {
        let harness = harness()
        let first = try #require(harness.tap(candidates: harness.candidates))
        await waitForReader(harness)
        let second = harness.tap(candidates: harness.candidates)
        #expect(second == nil, "belegt: zurück, kein Auftrag")
        #expect(harness.immediateCalls == 0, "kein synchroner Basisweg, der dem ersten Auftrag zuvorkäme")
        #expect(harness.applied.isEmpty, "vor der Freigabe null Ziele")
        harness.goContinuation.yield()
        await first.value
        #expect(harness.applied == ["ziel:b"], "genau das Ziel der ersten Auswahl")
        #expect(harness.immediateCalls == 0)
    }

    @Test func betriebsartAusIstDerSynchroneWegOhneReservierung() {
        let harness = harness()
        #expect(harness.tap(candidates: harness.candidates, grouping: false) == nil)
        #expect(harness.immediateCalls == 1 && harness.reservation.holder == nil && harness.readCalls == 0)
    }

    // MARK: Trend-Karte: beide Wartepunkte

    @Test(arguments: ["verschwindet", "reiheAktualisiert", "ausgeblendet"])
    func trendKarteGiltNachDemErstenWartepunktNichtMehr(change: String) async throws {
        let harness = harness()
        harness.pausesFirstWait = true
        harness.goContinuation.yield() // der Leser würde sofort antworten; ohne Wächter käme es also zu einem Ziel
        let task = try #require(harness.tap(candidates: nil, known: false))
        for await _ in harness.firstReached { break }
        apply(change, to: harness)
        harness.firstGoContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty, "\(change): weder Ziel noch Blatt")
        #expect(harness.readCalls == 0, "der Leser läuft für einen entwerteten Auftrag gar nicht")
        #expect(harness.reservation.holder == nil)
    }

    @Test(arguments: ["verschwindet", "reiheAktualisiert", "ausgeblendet"])
    func trendKarteGiltNachDemLeserNichtMehr(change: String) async throws {
        let harness = harness()
        let task = try #require(harness.tap(candidates: nil, known: false))
        await waitForReader(harness)
        apply(change, to: harness)
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty, "\(change): weder Ziel noch Blatt")
        #expect(harness.reservation.holder == nil)
    }

    @Test func trendKarteGueltigSetztGenauEinZiel() async throws {
        let harness = harness()
        harness.pausesFirstWait = true
        let task = try #require(harness.tap(candidates: nil, known: false))
        for await _ in harness.firstReached { break }
        harness.firstGoContinuation.yield()
        await waitForReader(harness)
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied == ["ziel:b"])
    }

    // MARK: Bühne: Neuaufbau mit derselben Kennung, Ausblendung nach dem Lesen

    @Test func buehneNeuAufgebautMitDerselbenKennungGiltNichtMehr() async throws {
        let harness = harness()
        let task = try #require(harness.tap(candidates: harness.candidates))
        await waitForReader(harness)
        harness.subjectNow = GroupedEntrySubject(id: "k", generation: 1, hidden: []) // gleiche ID, neue Aufbau-Generation
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty)
    }

    @Test func gruppeNachDemLesenAusgeblendetOeffnetDieseFassungNicht() async throws {
        let harness = harness()
        let task = try #require(harness.tap(candidates: harness.candidates))
        await waitForReader(harness)
        harness.hiddenRows = [HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Movies EN")] // Ziel b: Gruppe „Movies EN“
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied == ["blatt"], "nicht das ausgeblendete Ziel; der neu gerechnete Basisweg gilt")
    }

    @Test func ausblendungDerZielgruppeUndLesefehlerImBlatt() {
        let target = GroupedEntryPick.Landing.channel(row("b", group: "Movies EN"))
        let hidden = [HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Movies EN")]
        #expect(GroupedEntryHidden.isHidden(target, rows: hidden))
        #expect(!GroupedEntryHidden.isHidden(target, rows: []))
        #expect(!GroupedEntryHidden.isHidden(target, rows: [HiddenGroup(sourceID: source, kind: .series, groupTitle: "Movies EN")]), "andere Art")
        #expect(GroupedEntryHidden.isHidden(target, rows: nil), "Lesefehler gilt als ausgeblendet")
        #expect(GroupedEntryHidden.fingerprint(hidden) == ["vod|Movies EN"])
    }

    @Test func spaeterLesefehlOeffnetKeinBlattEinesEntwertetenAuftrags() async throws {
        let harness = harness()
        harness.result = nil // Lesefehler
        let task = try #require(harness.tap(candidates: harness.candidates))
        await waitForReader(harness)
        harness.subjectNow = nil
        harness.goContinuation.yield()
        await task.value
        #expect(harness.applied.isEmpty)
    }

    private func apply(_ change: String, to harness: GroupedEntryHarness) {
        switch change {
        case "verschwindet": harness.subjectNow = nil
        case "reiheAktualisiert": harness.subjectNow = GroupedEntrySubject(id: "k", generation: 1, hidden: [])
        default: harness.subjectNow = GroupedEntrySubject(id: "k", generation: 0, hidden: ["vod|Movies EN"])
        }
    }
}
