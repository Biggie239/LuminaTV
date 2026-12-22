import Foundation
import Testing
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayerSession

/// **Der Player-Cache unter der Veröffentlichungsepoche** (B-905 PR 5d, Plan §23.6, §23.11): V-02, V-11 (B8).
///
/// Die Epochenquelle ist hier ein Zähler des Tests: „Ereignis gesendet“ ist `bump()`, die Zustellung an einen
/// Abonnenten findet gar nicht statt — genau das Fenster, das die Epoche absichern soll. Warteschleifen haben
/// einen Zeitdeckel (Fehlschlag statt Hängen).
@MainActor
@Suite("PlayerNowNextCache – Epoche und Fassung")
struct PlayerNowNextCacheEpochTests {
    private final class EpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 7
        var current: UInt64 { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    /// Eine Lesung, die auf Wunsch festgehalten wird, und deren Ergebnis der Test vorgibt.
    private actor ScriptedRead {
        private var held: [CheckedContinuation<Void, Never>] = []
        private var holdNext = false
        private(set) var calls = 0
        private var results: [(nowNext: NowNext, version: EPGReadVersion?)] = []

        func script(_ results: [(nowNext: NowNext, version: EPGReadVersion?)], holdFirst: Bool = false) {
            self.results = results
            holdNext = holdFirst
        }

        var holding: Int { held.count }

        func read() async -> (nowNext: NowNext, version: EPGReadVersion?) {
            calls += 1
            let result = results.isEmpty ? (nowNext: NowNext(now: nil, next: nil), version: nil) : results.removeFirst()
            if holdNext {
                holdNext = false
                await withCheckedContinuation { held.append($0) }
            }
            return result
        }

        func release() {
            let all = held
            held.removeAll()
            for continuation in all { continuation.resume() }
        }
    }

    private static let version1 = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: nil))])
    private static let version2 = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: UUID()))])
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func programme(_ title: String) -> NowNext {
        NowNext(now: ProgrammeInfo(title: title, start: start, stop: start.addingTimeInterval(3600)), next: nil)
    }

    private func read(_ title: String, _ version: EPGReadVersion? = nil) -> (nowNext: NowNext, version: EPGReadVersion?) {
        (nowNext: programme(title), version: version)
    }

    private func lookup(_ id: String) throws -> LiveProgrammeLayout.ChannelLookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: id, shiftSeconds: nil))
    }

    private func makeCache(
        enforced: Bool, epoch: EpochBox, script: ScriptedRead
    ) -> PlayerNowNextCache {
        PlayerNowNextCache(
            sourceID: UUID(), consumerGuard: EPGConsumerGuard(isEnforced: enforced, epochSource: { epoch.current })
        ) { _, _, _ in await script.read() }
    }

    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<2_000 {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }

    @Test func b8AnAnswerAcrossAnEventIsDiscarded() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("Alt"), read("Neu")], holdFirst: true)
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let channel = try lookup("a")

        let load = Task { @MainActor in await cache.loadIfNeeded(channel, at: start.addingTimeInterval(60)) }
        #expect(await waitUntil { await script.holding == 1 })
        // Das Ereignis ist gesendet (Epoche gestiegen), aber niemand hat es zugestellt bekommen.
        epoch.bump()
        await script.release()
        await load.value

        // Die alte Antwort wurde verworfen, neu gefragt; es steht „Neu“.
        #expect(cache.entry(for: channel)?.now?.title == "Neu")
        #expect(await script.calls == 2)
    }

    /// Cachetreffer: Das Lesen eines gespeicherten Eintrags prüft die Epoche, bevor ein Ereignis zugestellt wurde.
    @Test func aCacheHitFromAnOlderEpochIsNotReturned() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("Eins"), read("Zwei")])
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let channel = try lookup("a")
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: channel)?.now?.title == "Eins")

        epoch.bump()
        #expect(cache.entry(for: channel) == nil, "vor der Zustellung gelesen: der alte Treffer gilt nicht")
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(61))
        #expect(cache.entry(for: channel)?.now?.title == "Zwei")
        #expect(await script.calls == 2)
    }

    /// Reset und Containerwechsel: Beides sendet `post(sourceID: nil)`, also steigt dieselbe Epoche; der Cache des alten
    /// Containers liefert danach nichts mehr (der neue Player baut einen frischen Cache).
    @Test func aResetOrContainerChangeInvalidatesTheCacheLikeAnyEvent() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("Eins")])
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let channel = try lookup("a")
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(60))
        epoch.bump() // Reset oder Neuaufbau des Containers
        #expect(cache.entry(for: channel) == nil)
    }

    @Test func b8ADifferentVersionClearsTheOtherEntries() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("A", Self.version1), read("B", Self.version1), read("C", Self.version2)])
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let (one, two, three) = try (lookup("a"), lookup("b"), lookup("c"))
        await cache.loadIfNeeded(one, at: start.addingTimeInterval(60))
        await cache.loadIfNeeded(two, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: one) != nil && cache.entry(for: two) != nil)

        await cache.loadIfNeeded(three, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: three)?.now?.title == "C")
        #expect(cache.entry(for: one) == nil)
        #expect(cache.entry(for: two) == nil)
    }

    /// V-02: Geschlossen ändern weder Epoche noch Fassung etwas — wie auf `release/2.0`.
    @Test func closedGatePlayerCacheIgnoresEpochAndVersion() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("A", Self.version1), read("B", Self.version2)])
        let cache = makeCache(enforced: false, epoch: epoch, script: script)
        let (one, two) = try (lookup("a"), lookup("b"))
        await cache.loadIfNeeded(one, at: start.addingTimeInterval(60))
        epoch.bump()
        #expect(cache.entry(for: one)?.now?.title == "A")
        await cache.loadIfNeeded(one, at: start.addingTimeInterval(61))
        #expect(await script.calls == 1, "der Cachetreffer gilt weiter")
        await cache.loadIfNeeded(two, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: one)?.now?.title == "A", "eine andere Fassung räumt geschlossen nichts")
        #expect(cache.entry(for: two)?.now?.title == "B")
    }

    /// V-23: Parallele Einzellesungen verschiedener Sender können vertauscht eintreffen. Eine
    /// verspätete Lesung mit älterer Fassung darf die neuere Fassung weder ausräumen noch als „Wechsel“ gemerkt lassen.
    @Test func aLateReadOfAnOlderVersionNeverClearsANewerOne() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        // Reihenfolge der Aufrufe: A (Fassung 1, festgehalten), B (Fassung 2), danach die Wiederholung von A (Fassung 2).
        await script.script([read("A alt", Self.version1), read("B", Self.version2), read("A neu", Self.version2)], holdFirst: true)
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let (one, two) = try (lookup("a"), lookup("b"))
        let first = Task { @MainActor in await cache.loadIfNeeded(one, at: start.addingTimeInterval(60)) }
        #expect(await waitUntil { await script.holding == 1 })
        await cache.loadIfNeeded(two, at: start.addingTimeInterval(60))
        #expect(cache.entry(for: two)?.now?.title == "B")

        await script.release()
        await first.value
        #expect(cache.entry(for: two)?.now?.title == "B", "die neuere Fassung bleibt stehen")
        #expect(cache.entry(for: one)?.now?.title == "A neu", "die verspätete Lesung wurde verworfen und neu gefragt")
        // Danach liefert die neuere Fassung weiter Cachetreffer, ohne einen Wechsel auszulösen.
        await cache.loadIfNeeded(two, at: start.addingTimeInterval(61))
        #expect(cache.entry(for: two)?.now?.title == "B")
    }

    /// V-23: Die Fassungsordnung darf nicht an der Startreihenfolge hängen. Anfrage 1
    /// startet zuerst, liest aber nach Anfrage 2 (Fassung A); sie sieht B und wird übernommen. Antwort 2 (A) trifft danach
    /// ein und darf B weder ausräumen noch ersetzen.
    @Test func theVersionOrderDoesNotDependOnTheStartOrder() async throws {
        let epoch = EpochBox()
        let stepped = SteppedRead([
            .init(result: read("B", Self.version2), holdBefore: true),
            .init(result: read("A", Self.version1), holdAfter: true),
            .init(result: read("B2", Self.version2))
        ])
        let cache = PlayerNowNextCache(
            sourceID: UUID(), consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        ) { _, _, _ in await stepped.read() }
        let (one, two) = try (lookup("a"), lookup("b"))
        let first = Task { @MainActor in await cache.loadIfNeeded(one, at: start.addingTimeInterval(60)) }
        #expect(await waitUntil { await stepped.holding.contains("before0") })
        let second = Task { @MainActor in await cache.loadIfNeeded(two, at: start.addingTimeInterval(60)) }
        #expect(await waitUntil { await stepped.holding.contains("after1") })

        await stepped.release("before0") // Anfrage 1 liest B und wird übernommen
        await first.value
        #expect(cache.entry(for: one)?.now?.title == "B")
        await stepped.release("after1") // Antwort 2 (A) trifft danach ein
        await second.value
        #expect(cache.entry(for: one)?.now?.title == "B", "B bleibt gültig")
        #expect(cache.entry(for: two)?.now?.title == "B2", "die ältere Antwort wurde verworfen und neu gefragt")
    }

    /// T-P1 (Z P3, Grenze G-4): Ein verworfener, abgebrochener Rücklauf hinterlässt keinen Eintrag und keine Sperre — die
    /// nächste Auffrischung (der 30-s-Takt der Anzeige) liest den Sender wieder.
    @Test func aDiscardedCancelledReadIsReadAgainByTheNextRefresh() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("Verworfen", Self.version1), read("Neu", Self.version1)])
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let channel = try lookup("a")
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await cache.loadIfNeeded(channel, at: start.addingTimeInterval(60))
        }
        await cancelled.value
        #expect(cache.entry(for: channel) == nil)
        await cache.loadIfNeeded(channel, at: start.addingTimeInterval(90))
        #expect(cache.entry(for: channel)?.now?.title == "Neu")
        #expect(await script.calls == 2)
    }

    /// Player-Seite: Ein abgebrochener Aufrufer übernimmt bei offenem Schalter nichts — auch keinen Erfolg.
    @Test func aCancelledCallerWritesAndClearsNothing() async throws {
        let epoch = EpochBox()
        let script = ScriptedRead()
        await script.script([read("A", Self.version1), read("B", Self.version2)], holdFirst: false)
        let cache = makeCache(enforced: true, epoch: epoch, script: script)
        let (one, two) = try (lookup("a"), lookup("b"))
        await cache.loadIfNeeded(one, at: start.addingTimeInterval(60))
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await cache.loadIfNeeded(two, at: start.addingTimeInterval(60))
        }
        await cancelled.value
        #expect(cache.entry(for: two) == nil)
        #expect(cache.entry(for: one)?.now?.title == "A", "ein abgebrochener Rücklauf räumt nichts aus")
    }
}

/// Eine Lesung mit getrennten Haltepunkten vor der Lesung und nach Erzeugung des Ergebnisses.
private actor SteppedRead {
    struct Step {
        let result: (nowNext: NowNext, version: EPGReadVersion?)
        var holdBefore = false
        var holdAfter = false
    }
    private var steps: [Step]
    private var next = 0
    private var gates: [String: CheckedContinuation<Void, Never>] = [:]
    init(_ steps: [Step]) { self.steps = steps }
    var holding: Set<String> { Set(gates.keys) }
    func release(_ name: String) {
        gates.removeValue(forKey: name)?.resume()
    }
    func read() async -> (nowNext: NowNext, version: EPGReadVersion?) {
        let index = next
        next += 1
        let step = steps[min(index, steps.count - 1)]
        if step.holdBefore { await withCheckedContinuation { gates["before\(index)"] = $0 } }
        if step.holdAfter { await withCheckedContinuation { gates["after\(index)"] = $0 } }
        return step.result
    }
}
