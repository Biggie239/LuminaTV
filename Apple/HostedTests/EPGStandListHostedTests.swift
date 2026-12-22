import Foundation
import Testing
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **Liste: Bedarfsrückgabe** (B-905 PR 5d, Fix-Plan Z L4, T-L1 bis T-L3): Wird ein Aufrufer abgebrochen, während der Sender
/// von einer anderen Zeile noch gebraucht wird, liest die Liste ihn über eine eigene Task neu; ein unsichtbarer Sender löst
/// nichts aus. Hilfsmittel stammen aus den Suiten `NowNextViewStoreCheckedReadHostedTests` (Seitenweg) und
/// `NowNextViewStoreSingleReadHostedTests` (Einzelweg); alle Warteschleifen haben einen Zeitdeckel.
extension NowNextViewStoreCheckedReadHostedTests {
    /// T-L1 (Seitenweg): Der abgebrochene Aufrufer gibt den noch sichtbaren Sender zurück; die Liste liest ihn neu.
    @Test func aCancelledRowHandsItsVisibleChannelBackToTheStore() async throws {
        let fx = makeFixture()
        let one = try lookup("a")
        await fx.script.holdTheNextRead()
        let task = Task { await fx.store.rowAppeared(one, at: .now) } // die Zeile bleibt sichtbar gemeldet
        #expect(await waitUntil { await fx.script.holding == 1 })
        task.cancel()
        await fx.script.release()
        await task.value
        #expect(await waitUntil { fx.store.entry(for: one) != nil }, "die Bedarfsrückgabe hat den Sender neu gelesen")
        #expect(await fx.script.reads.count == 2)
    }

    /// T-L2: Ein Sender, den niemand mehr braucht, löst nach dem Abbruch nichts aus.
    @Test func aCancelledRowOfAnInvisibleChannelTriggersNothing() async throws {
        let fx = makeFixture()
        let one = try lookup("a")
        await fx.script.holdTheNextRead()
        let task = Task { await fx.store.rowAppeared(one, at: .now) }
        #expect(await waitUntil { await fx.script.holding == 1 })
        fx.store.rowDisappeared(one)
        task.cancel()
        await fx.script.release()
        await task.value
        try? await Task.sleep(for: .milliseconds(80))
        #expect(fx.store.entry(for: one) == nil)
        #expect(await fx.script.reads.count == 1, "kein zweiter Leseaufruf")
    }

    /// T-L3: Ein neu gestarteter Minutentakt verliert das Nachladen nicht. Der alte Takt wird abgebrochen, der neue findet
    /// den Sender in Arbeit vor und kehrt zurück — die Bedarfsrückgabe liest ihn.
    @Test func aRestartedMinuteTickNeverLosesTheReload() async throws {
        let fx = makeFixture()
        let one = try lookup("a")
        let now = Date.now
        await fx.script.set(title: "Alt")
        await fx.store.rowAppeared(one, at: now)
        let later = now.addingTimeInterval(4000) // der Eintrag ist abgelaufen
        #expect(fx.store.tick(one, at: later))
        await fx.script.set(title: "Neu")
        await fx.script.holdTheNextRead()
        let oldTick = Task { await fx.store.loadIfNeeded(one, at: later) }
        #expect(await waitUntil { await fx.script.holding == 1 })
        oldTick.cancel() // der Takt startet neu …
        await fx.store.loadIfNeeded(one, at: later) // … und findet den Sender in Arbeit vor
        await fx.script.release()
        await oldTick.value
        #expect(await waitUntil { fx.store.entry(for: one)?.now?.title == "Neu" }, "der Nachlauf ging nicht verloren")
    }
}

extension NowNextViewStoreSingleReadHostedTests {
    /// T-L1 (Einzelweg, Beschreibungs-Speicher): wie im Seitenweg.
    @Test func aCancelledSingleRowHandsItsVisibleChannelBackToTheStore() async throws {
        let epoch = EpochBox()
        let single = SingleScript()
        let store = NowNextViewStore(
            reader: single, sourceID: UUID(), pageReader: nil,
            consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        )
        let one = try lookup("a")
        await single.holdTheNextRead()
        let task = Task { await store.rowAppeared(one, at: .now) }
        #expect(await waitUntil { await single.holding == 1 })
        task.cancel()
        await single.release()
        await task.value
        #expect(await waitUntil { store.entry(for: one) != nil })
        #expect(await single.calls == 2)
    }
}

// MARK: - Offener Weg (B-905 PR 5d)

/// B-905 PR 5d, Plan §23.6: Die Senderliste liest offen seitenweise und prüft Epoche, Lesenummer und Fassung an der
/// Schreibstelle (V-03 bis V-10, V-23). Der Wächter ist injiziert; „Ereignis gesendet“ ist das Hochzählen des Zählers
/// ohne Zustellung. Warteschleifen haben einen Zeitdeckel.
@Suite("NowNextViewStore · Offener Weg")
@MainActor
struct NowNextViewStoreCheckedReadHostedTests {
    typealias Lookup = NowNextViewStore.Lookup

    final class EpochBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 100
        var current: UInt64 { lock.withLock { value } }
        func bump() { lock.withLock { value += 1 } }
    }

    nonisolated static let versionOne = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: nil))])
    nonisolated static let versionTwo = EPGReadVersion(stores: [EPGReadStore(storeID: UUID(), access: .ownLegacy(generation: UUID()))])

    /// Der Seitenleser-Ersatz: Titel und Fassung änderbar; die nächste Lesung hält fest oder scheitert. Zählt jede Lesung.
    actor PageScript {
        private(set) var reads: [[Lookup]] = []
        private var title = "Eins"
        private var version = NowNextViewStoreCheckedReadHostedTests.versionOne
        private var failNext = false
        private var holdNext = false
        private var holdThenFail = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func set(title: String? = nil, version: EPGReadVersion? = nil) {
            if let title { self.title = title }
            if let version { self.version = version }
        }
        func failTheNextRead() { failNext = true }
        func holdTheNextRead() { holdNext = true }
        /// Die nächste Lesung wird festgehalten und scheitert nach der Freigabe.
        func holdTheNextReadThenFail() {
            holdNext = true
            holdThenFail = true
        }
        var holding: Int { held.count }
        func release() {
            let all = held
            held.removeAll()
            for continuation in all { continuation.resume() }
        }

        func read(_ lookups: [Lookup], at: Date) async throws -> ProgrammeNowNextBatchRead {
            reads.append(lookups)
            // Die Antwort steht beim Fragen fest, wie bei einer echten Lesung.
            let answerTitle = title
            let answerVersion = version
            if failNext {
                failNext = false
                throw URLError(.cannotOpenFile)
            }
            if holdNext {
                holdNext = false
                await withCheckedContinuation { held.append($0) }
                if holdThenFail {
                    holdThenFail = false
                    throw URLError(.cannotOpenFile)
                }
            }
            let programme = NowNext(
                now: ProgrammeInfo(title: answerTitle, start: at.addingTimeInterval(-600), stop: at.addingTimeInterval(3600)),
                next: nil
            )
            return ProgrammeNowNextBatchRead(
                results: Dictionary(uniqueKeysWithValues: lookups.map { ($0, programme) }), version: answerVersion
            )
        }
    }

    struct NoSingleReads: NowNextReading {
        func nowNext(_ lookup: Lookup, sourceID: UUID, at: Date) async throws -> NowNext {
            Issue.record("der Einzelweg darf im Seitenweg nicht lesen")
            return NowNext(now: nil, next: nil)
        }
    }

    struct Fixture {
        let store: NowNextViewStore
        let script: PageScript
        let epoch: EpochBox
        let pageReader: NowNextPageReader
    }

    func makeFixture(enforced: Bool = true) -> Fixture {
        let epoch = EpochBox()
        let script = PageScript()
        let pageReader = NowNextPageReader(window: .milliseconds(10)) { lookups, at in try await script.read(lookups, at: at) }
        let guardian = EPGConsumerGuard(isEnforced: enforced, epochSource: { epoch.current })
        let store = NowNextViewStore(
            reader: NoSingleReads(), sourceID: UUID(), pageReader: pageReader, consumerGuard: guardian
        )
        return Fixture(store: store, script: script, epoch: epoch, pageReader: pageReader)
    }

    func lookup(_ id: String) throws -> Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: id, name: "Sender \(id)", shiftSeconds: nil))
    }

    func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<400 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    @Test func questionsWithinTheWindowBecomeOneRead() async throws {
        let fx = makeFixture()
        let lookups = try ["a", "b", "c"].map(lookup)
        let loads = lookups.map { lookup in Task { await fx.store.rowAppeared(lookup, at: .now) } }
        for load in loads { await load.value }
        let reads = await fx.script.reads
        #expect(reads.count == 1)
        #expect(Set(reads[0]) == Set(lookups))
        #expect(lookups.allSatisfy { fx.store.entry(for: $0)?.now?.title == "Eins" })
    }

    @Test func duplicateRowsShareOneLookupInTheRead() async throws {
        let fx = makeFixture()
        let lookup = try lookup("a")
        let loads = [1, 2].map { _ in Task { await fx.store.rowAppeared(lookup, at: .now) } }
        for load in loads { await load.value }
        #expect(await fx.script.reads == [[lookup]])
    }

    @Test func aCancelledRowWritesNothing() async throws {
        let fx = makeFixture()
        await fx.script.holdTheNextRead()
        let (first, second) = try (lookup("a"), lookup("b"))
        let running = Task { await fx.store.rowAppeared(first, at: .now) }
        #expect(await waitUntil { await fx.script.holding == 1 })
        let waiting = Task { await fx.store.rowAppeared(second, at: .now) }
        #expect(await waitUntil { fx.pageReader.pendingCount == 1 })
        fx.store.rowDisappeared(second) // die Zeile ist verschwunden
        waiting.cancel()
        await waiting.value
        await fx.script.release()
        await running.value
        #expect(fx.store.entry(for: second) == nil)
        #expect(await fx.script.reads.count == 1, "der abgebrochene Sender wurde nie gelesen")
    }

    @Test func aFailedReloadClearsOnlyAnExpiredEntry() async throws {
        let fx = makeFixture()
        let (expiring, fresh) = try (lookup("a"), lookup("b"))
        let now = Date.now
        await fx.script.set(title: "Kurz")
        await fx.store.rowAppeared(expiring, at: now)
        await fx.script.set(title: "Lang")
        await fx.store.rowAppeared(fresh, at: now)
        await fx.script.failTheNextRead()
        await fx.store.loadIfNeeded(expiring, at: now.addingTimeInterval(4000))
        #expect(fx.store.entry(for: expiring) == nil, "ein abgelaufener Eintrag wird bei Lesefehler geleert")
        #expect(fx.store.entry(for: fresh)?.now?.title == "Lang", "ein gültiger Eintrag bleibt unberührt")
    }

    @Test func b7AnAnswerFromBeforeAReadOrderChangeIsDiscardedAndAskedAgain() async throws {
        let fx = makeFixture()
        let lookup = try lookup("a")
        await fx.script.set(title: "Alt")
        await fx.script.holdTheNextRead()
        let load = Task { await fx.store.rowAppeared(lookup, at: .now) }
        #expect(await waitUntil { await fx.script.holding == 1 })
        await fx.script.set(title: "Neu")
        fx.epoch.bump() // Ereignis gesendet, nicht zugestellt
        await fx.script.release()
        await load.value
        #expect(fx.store.entry(for: lookup)?.now?.title == "Neu")
        #expect(await fx.script.reads.count == 2)
    }

    @Test func b7ADifferentVersionInvalidatesEveryStoredEntry() async throws {
        let fx = makeFixture()
        let (one, two, three) = try (lookup("a"), lookup("b"), lookup("c"))
        let now = Date.now
        await fx.store.rowAppeared(one, at: now)
        await fx.store.rowAppeared(two, at: now)
        #expect(!fx.store.tick(one, at: now.addingTimeInterval(30)))

        await fx.script.set(title: "Anders", version: Self.versionTwo)
        await fx.store.rowAppeared(three, at: now.addingTimeInterval(30))
        #expect(fx.store.tick(one, at: now.addingTimeInterval(30)))
        #expect(fx.store.tick(two, at: now.addingTimeInterval(30)))
        #expect(!fx.store.tick(three, at: now.addingTimeInterval(30)))
        #expect(await waitUntil { fx.store.entry(for: one)?.now?.title == "Anders" && fx.store.entry(for: two)?.now?.title == "Anders" })
    }

    /// V-05/V-06: Ein Lesefehler, der ein Ereignis überquert hat, gehört zu einem ersetzten Auftrag.
    /// Der sichtbare (abgelaufene) Eintrag bleibt stehen, die Wiederholung liest neu — der Fehler leert nichts.
    @Test func anOverrunReadFailureNeverClearsTheVisibleEntry() async throws {
        let fx = makeFixture()
        let lookup = try lookup("a")
        let now = Date.now
        await fx.script.set(title: "Alt")
        await fx.store.rowAppeared(lookup, at: now)
        #expect(fx.store.entry(for: lookup)?.now?.title == "Alt")

        await fx.script.set(title: "Neu")
        await fx.script.holdTheNextReadThenFail()
        let later = now.addingTimeInterval(4000) // der Eintrag ist abgelaufen
        let reload = Task { await fx.store.loadIfNeeded(lookup, at: later) }
        #expect(await waitUntil { await fx.script.holding == 1 })
        #expect(fx.store.entry(for: lookup)?.now?.title == "Alt", "bis zum Ersatz bleibt der alte Eintrag sichtbar")
        await fx.script.holdTheNextRead() // die Wiederholung (dritte Lesung) wird ebenfalls gehalten
        fx.epoch.bump() // Ereignis gesendet, nicht zugestellt
        await fx.script.release()
        // Der Fehler ist verarbeitet, die Wiederholung hängt: der alte Eintrag muss JETZT noch stehen (kein zwischenzeitliches Leeren).
        #expect(await waitUntil { await fx.script.holding == 1 })
        #expect(fx.store.entry(for: lookup)?.now?.title == "Alt", "der überholte Fehler hat nichts geleert")
        await fx.script.release()
        await reload.value
        #expect(fx.store.entry(for: lookup)?.now?.title == "Neu", "die Wiederholung liest neu")
        #expect(await fx.script.reads.count == 3)
    }

    @Test func anOlderReadNumberNeverOverwritesANewerOne() async throws {
        let fx = makeFixture()
        let lookup = try lookup("a")
        fx.store.setLastReadNumberForTesting(50)
        await fx.store.rowAppeared(lookup, at: .now)
        #expect(fx.store.entry(for: lookup) == nil)
        #expect(await fx.script.reads.count == 3, "höchstens zweimal neu gefragt")
    }
    @Test func anEntryFromAnOlderEpochCountsAsExpired() async throws {
        let fx = makeFixture()
        let lookup = try lookup("a")
        let now = Date.now
        await fx.store.rowAppeared(lookup, at: now)
        fx.epoch.bump()
        #expect(fx.store.tick(lookup, at: now.addingTimeInterval(1)))
        #expect(fx.store.entry(for: lookup)?.now?.title == "Eins", "der alte Eintrag bleibt bis zum Ersatz stehen")
        await fx.script.set(title: "Zwei")
        await fx.store.loadIfNeeded(lookup, at: now.addingTimeInterval(1))
        #expect(fx.store.entry(for: lookup)?.now?.title == "Zwei")
        #expect(!fx.store.tick(lookup, at: now.addingTimeInterval(2)))
    }
}

/// Weitere Tests der offenen Senderliste: gleiche Suite, eigene Datei wegen der Dateilänge.
extension NowNextViewStoreCheckedReadHostedTests {
    /// Seitenweg: Ein Aufrufer, dessen Frage schon gelesen wird und der dann abgebrochen wird,
    /// übernimmt den erfolgreichen Rücklauf nicht und veraltet nichts.
    @Test func aCancelledCallerOfATakenPageReadWritesAndOutdatesNothing() async throws {
        let fx = makeFixture()
        let (one, two) = try (lookup("a"), lookup("b"))
        let now = Date.now
        await fx.store.rowAppeared(one, at: now)
        await fx.script.set(title: "Andere Fassung", version: Self.versionTwo)
        await fx.script.holdTheNextRead()
        let task = Task { await fx.store.rowAppeared(two, at: now) }
        #expect(await waitUntil { await fx.script.holding == 1 })
        fx.store.rowDisappeared(two) // die Zeile ist verschwunden: niemand braucht den Sender mehr
        task.cancel()
        await fx.script.release()
        await task.value
        #expect(fx.store.entry(for: two) == nil)
        #expect(!fx.store.tick(one, at: now), "die gemerkte Fassung hat sich nicht geändert")
        #expect(fx.store.entry(for: one)?.now?.title == "Eins")
    }

    @Test func e5ResumeChecksAtOnceAndReadsEverythingBundled() async throws {
        let fx = makeFixture()
        let lookups = try ["a", "b", "c"].map(lookup)
        for lookup in lookups { await fx.store.rowAppeared(lookup, at: .now) }
        fx.store.suspend()
        fx.epoch.bump()
        await fx.script.set(title: "Nach dem Ereignis")
        let readsBefore = await fx.script.reads.count
        fx.store.resume()
        #expect(await waitUntil { lookups.allSatisfy { fx.store.entry(for: $0)?.now?.title == "Nach dem Ereignis" } })
        let reads = await fx.script.reads
        #expect(reads.count == readsBefore + 1, "eine gebündelte Lesung statt einer je Zeile")
        #expect(Set(reads[readsBefore]) == Set(lookups))
    }
    @Test func aPausedOpenStoreReadsNothingUntilResumed() async throws {
        let fx = makeFixture()
        let lookup = try lookup("a")
        fx.store.suspend()
        await fx.store.rowAppeared(lookup, at: .now)
        #expect(fx.store.entry(for: lookup) == nil)
        #expect(await fx.script.reads.isEmpty)
        fx.store.resume()
        #expect(await waitUntil { fx.store.entry(for: lookup)?.now?.title == "Eins" })
    }

    @Test func aRekeyedRowIsReadUnderItsNewKey() async throws {
        let fx = makeFixture()
        let (old, new) = try (lookup("a"), lookup("b"))
        await fx.store.rowAppeared(old, at: .now)
        await fx.store.rowAppeared(new, replacing: old, at: .now)
        #expect(fx.store.entry(for: new)?.now?.title == "Eins")
        #expect(await fx.script.reads.last == [new])
    }
}

/// Ein Seitenleser-Ersatz mit **tatsächlich vertauschter Ankunft** (V-08): Antwort 1 (Fassung 1) wird gehalten,
/// Antwort 2 (Fassung 2) kommt zuerst an; danach wird Antwort 1 freigegeben. Weitere Fragen werden fortlaufend mit Fassung 2
/// beantwortet.
@MainActor
final class SwappedPageAnswerer: NowNextPageAnswering {
    private var calls = 0
    private var gate: CheckedContinuation<Void, Never>?
    let first: EPGReadVersion
    let second: EPGReadVersion

    init(first: EPGReadVersion, second: EPGReadVersion) {
        self.first = first
        self.second = second
    }

    var isHolding: Bool { gate != nil }
    func release() {
        gate?.resume()
        gate = nil
    }

    func answer(for lookup: LiveProgrammeLayout.ChannelLookup, at: Date) async -> NowNextPageAnswer {
        let call = calls
        calls += 1
        let title = call == 0 ? "A1" : call == 1 ? "B2" : "X\(call)"
        if call == 0 { await withCheckedContinuation { gate = $0 } }
        let programme = NowNext(
            now: ProgrammeInfo(title: title, start: at.addingTimeInterval(-600), stop: at.addingTimeInterval(3600)), next: nil
        )
        return NowNextPageAnswer(
            outcome: .value(programme), version: call == 0 ? first : second, readNumber: UInt64(call + 1)
        )
    }
}

extension NowNextViewStoreCheckedReadHostedTests {
    /// V-08: Zwei echte Seitenantworten treffen vertauscht ein. Die ältere (Lesung 1, Fassung 1) wird nach der neueren (Lesung 2,
    /// Fassung 2) verworfen und neu gefragt; weder der neuere Eintrag noch der Fassungsstand werden zurückgesetzt.
    @Test func aSwappedArrivalOfPageAnswersNeverResetsTheNewerVersion() async throws {
        let epoch = EpochBox()
        let answerer = SwappedPageAnswerer(first: Self.versionOne, second: Self.versionTwo)
        let store = NowNextViewStore(
            reader: NoSingleReads(), sourceID: UUID(), pageReader: answerer,
            consumerGuard: EPGConsumerGuard(isEnforced: true, epochSource: { epoch.current })
        )
        let (one, two, three) = try (lookup("a"), lookup("b"), lookup("c"))
        let now = Date.now
        let older = Task { await store.rowAppeared(one, at: now) } // Lesung 1, wird gehalten
        #expect(await waitUntil { answerer.isHolding })
        await store.rowAppeared(two, at: now) // Lesung 2 kommt zuerst an
        #expect(store.entry(for: two)?.now?.title == "B2")
        answerer.release() // Antwort 1 trifft danach ein
        await older.value
        #expect(store.entry(for: two)?.now?.title == "B2", "der neuere Eintrag bleibt")
        #expect(!store.tick(two, at: now), "und gültig")
        #expect(store.entry(for: one)?.now?.title == "X2", "die ältere Antwort wurde verworfen und neu gefragt")
        // Der Fassungsstand ist nicht auf Fassung 1 zurückgefallen: Eine weitere Antwort mit Fassung 2 ist kein Wechsel.
        await store.rowAppeared(three, at: now)
        #expect(!store.tick(two, at: now), "keine Fassungsänderung ausgelöst")
    }
}
