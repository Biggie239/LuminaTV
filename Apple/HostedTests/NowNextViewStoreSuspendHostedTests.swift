import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-878: Der Vertrag, auf dem der Wechsel „Liste" ↔ „EPG aus" beruht.
///
/// `NowNextRegistration` setzt ihren Merker vor `rowAppeared` und meldet sich nie von selbst neu
/// an. Deshalb darf `rowAppeared` bei pausiertem Store die Sichtbarkeit nicht verwerfen: Pausiert
/// wird nur das LADEN, und `resume()` holt alles Verbuchte nach.
///
/// **Grenze:** Echte SwiftUI-Zeilen lassen sich in einem Hosted-Test nicht aufbauen. Die Tests
/// prüfen den Store-Vertrag, nicht die Verdrahtung (Zweigwechsel, Task-Reihenfolge).
@Suite("NowNextViewStore · Pausieren und Fortsetzen")
@MainActor
struct NowNextViewStoreSuspendHostedTests {
    private let tvgID = "sport.one"

    private func lookup() throws -> NowNextViewStore.Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: tvgID, name: "Sport One", shiftSeconds: nil))
    }

    /// Container mit einer Sendung, die jetzt läuft (sie beginnt vor einer Stunde).
    private func makeStore() throws -> NowNextViewStore {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = ModelContext(container)
        context.insert(
            CachedProgramme(
                channelTvgID: tvgID, title: "Sportschau",
                start: Date.now.addingTimeInterval(-3600), stop: Date.now.addingTimeInterval(3600),
                sourceID: sourceID
            )
        )
        try context.save()
        return NowNextViewStore(container: container, sourceID: sourceID)
    }

    /// Wartet begrenzt (Zahl der Versuche, keine Wanduhr-Schwelle) auf einen Eintrag.
    private func waitForEntry(_ store: NowNextViewStore, _ lookup: NowNextViewStore.Lookup) async -> NowNext? {
        for _ in 0..<400 {
            if let entry = store.entry(for: lookup) { return entry }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return store.entry(for: lookup)
    }

    @Test func aRegistrationWhilePausedLoadsNothingButIsReplayedByResume() async throws {
        let store = try makeStore()
        let lookup = try lookup()

        store.suspend()
        await store.rowAppeared(lookup, at: .now)
        // (c) Pausiert: keine Abfrage — ein Eintrag wäre der einzige Beleg einer solchen.
        #expect(store.entry(for: lookup) == nil)

        store.resume()
        let entry = await waitForEntry(store, lookup)
        #expect(entry?.now?.title == "Sportschau")
    }

    @Test func switchingBackWhilePausedKeepsTheCachedEntryAndResumeKeepsItVisible() async throws {
        let store = try makeStore()
        let lookup = try lookup()

        await store.rowAppeared(lookup, at: .now)
        let first = store.entry(for: lookup)
        #expect(first?.now?.title == "Sportschau")

        // „EPG aus": pausieren, Zeile verschwindet. Zurück: Zeile erscheint, noch pausiert.
        store.suspend()
        store.rowDisappeared(lookup)
        await store.rowAppeared(lookup, at: .now)
        #expect(store.entry(for: lookup)?.now?.title == "Sportschau")

        store.resume()
        let after = await waitForEntry(store, lookup)
        #expect(after?.now?.title == "Sportschau")
        #expect(after?.now?.start == first?.now?.start)
    }

    @Test func aRowThatLeftWhilePausedIsNotReloadedByResume() async throws {
        let store = try makeStore()
        let lookup = try lookup()

        store.suspend()
        await store.rowAppeared(lookup, at: .now)
        store.rowDisappeared(lookup)

        store.resume()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(store.entry(for: lookup) == nil)
    }
}

/// B-895: Die Senderliste liest über ihre Lesestelle (`NowNextReading`) statt direkt am
/// `ProgrammeStore`. Ein zurückgehaltener Leser macht die Rennen beim schnellen Scrollen und
/// Pausieren deterministisch prüfbar.
///
/// **Gleiche Datei, eigene Suite:** Die gehosteten Tests stehen einzeln im pbxproj; eine neue
/// Datei verlangte `xcodegen generate` samt `pod install` (XcodeGen-Hazard).
@Suite("NowNextViewStore · Lesen im Hintergrund")
@MainActor
struct NowNextViewStoreBackgroundHostedTests {
    /// Hält jede Lesung fest, bis der Test sie freigibt — mit einem Ergebnis oder einem Fehler.
    private actor HeldReader: NowNextReading {
        private var waiting: [(LiveProgrammeLayout.ChannelLookup, CheckedContinuation<NowNext, any Error>)] = []
        private(set) var calls = 0

        nonisolated func nowNext(
            _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
        ) async throws -> NowNext {
            try await hold(lookup)
        }

        private func hold(_ lookup: LiveProgrammeLayout.ChannelLookup) async throws -> NowNext {
            calls += 1
            return try await withCheckedThrowingContinuation { waiting.append((lookup, $0)) }
        }

        var pending: Int { waiting.count }

        func release(with value: NowNext) {
            let first = waiting.removeFirst()
            first.1.resume(returning: value)
        }

        func fail() {
            let first = waiting.removeFirst()
            first.1.resume(throwing: URLError(.cannotOpenFile))
        }
    }

    private func lookup(_ tvgID: String = "sport.one") throws -> NowNextViewStore.Lookup {
        try #require(LiveProgrammeLayout.channelLookup(tvgID: tvgID, name: "Sender \(tvgID)", shiftSeconds: nil))
    }

    private func programme(_ title: String, endsIn seconds: TimeInterval, now: Date) -> NowNext {
        NowNext(
            now: ProgrammeInfo(title: title, start: now.addingTimeInterval(-600), stop: now.addingTimeInterval(seconds)),
            next: nil
        )
    }

    /// Wartet begrenzt (Zahl der Versuche, keine Wanduhr-Schwelle), bis die Bedingung gilt.
    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<400 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    @Test func aResultArrivingAfterSuspendIsNotWritten() async throws {
        let reader = HeldReader()
        let store = NowNextViewStore(reader: reader, sourceID: UUID())
        let lookup = try lookup()
        let now = Date.now

        let load = Task { await store.rowAppeared(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        store.suspend()
        await reader.release(with: programme("Spät", endsIn: 3600, now: now))
        await load.value

        #expect(store.entry(for: lookup) == nil)
    }

    @Test func aReadPendingAcrossSuspendAndResumeIsWrittenOnceWithOneCall() async throws {
        let reader = HeldReader()
        let store = NowNextViewStore(reader: reader, sourceID: UUID())
        let lookup = try lookup()
        let now = Date.now

        let load = Task { await store.rowAppeared(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        store.suspend()
        store.resume()
        // Fester Synchronisationspunkt statt Schlafzeit: Bei nachweislich noch
        // gehaltener erster Antwort muss ein weiterer Ladeversuch über `inFlight` sofort
        // zurückkehren — ohne zweite Lesung.
        await store.loadIfNeeded(lookup, at: now)
        #expect(await reader.pending == 1)
        #expect(await reader.calls == 1)

        await reader.release(with: programme("Durchgelaufen", endsIn: 3600, now: now))
        await load.value
        #expect(store.entry(for: lookup)?.now?.title == "Durchgelaufen")
        #expect(await reader.calls == 1)
    }

    @Test func duplicateRowsShareOneRead() async throws {
        let reader = HeldReader()
        let store = NowNextViewStore(reader: reader, sourceID: UUID())
        let lookup = try lookup()
        let now = Date.now

        let first = Task { await store.rowAppeared(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        // Die zweite Zeile meldet sich an, während die erste Antwort nachweislich noch gehalten
        // wird: Sie muss sofort zurückkehren, ohne eigene Lesung.
        await store.rowAppeared(lookup, at: now)
        #expect(await reader.calls == 1)
        #expect(store.entry(for: lookup) == nil)

        await reader.release(with: programme("Einmal", endsIn: 3600, now: now))
        await first.value
        #expect(store.entry(for: lookup)?.now?.title == "Einmal")
    }

    /// Kein Flackern beim Sendungswechsel: Der abgelaufene Eintrag bleibt sichtbar, bis die
    /// neue Antwort da ist — auch wenn die Hintergrund-Lesung länger dauert als ein Bild.
    @Test func tickKeepsTheExpiredEntryUntilTheReloadReplacesIt() async throws {
        let reader = HeldReader()
        let store = NowNextViewStore(reader: reader, sourceID: UUID())
        let lookup = try lookup()
        let now = Date.now

        let load = Task { await store.rowAppeared(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        await reader.release(with: programme("Alt", endsIn: 60, now: now))
        await load.value

        let later = now.addingTimeInterval(120)
        #expect(store.tick(lookup, at: later))
        #expect(store.entry(for: lookup)?.now?.title == "Alt")

        let reload = Task { await store.loadIfNeeded(lookup, at: later) }
        #expect(await waitUntil { await reader.pending == 1 })
        #expect(store.entry(for: lookup)?.now?.title == "Alt")
        await reader.release(with: programme("Neu", endsIn: 3600, now: later))
        await reload.value
        #expect(store.entry(for: lookup)?.now?.title == "Neu")
    }

    /// Scheitert das Nachladen, darf keine beendete Sendung stehen bleiben.
    @Test func aFailedReloadClearsTheExpiredEntry() async throws {
        let reader = HeldReader()
        let store = NowNextViewStore(reader: reader, sourceID: UUID())
        let lookup = try lookup()
        let now = Date.now

        let load = Task { await store.rowAppeared(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        await reader.release(with: programme("Alt", endsIn: 60, now: now))
        await load.value

        let later = now.addingTimeInterval(120)
        #expect(store.tick(lookup, at: later))
        let reload = Task { await store.loadIfNeeded(lookup, at: later) }
        #expect(await waitUntil { await reader.pending == 1 })
        await reader.fail()
        await reload.value
        #expect(store.entry(for: lookup) == nil)
    }

    /// Ein fehlgeschlagener ERSTER Versuch lässt keinen Eintrag zurück und blockiert keinen zweiten.
    @Test func aFailedFirstReadAllowsTheNextAttempt() async throws {
        let reader = HeldReader()
        let store = NowNextViewStore(reader: reader, sourceID: UUID())
        let lookup = try lookup()
        let now = Date.now

        let first = Task { await store.loadIfNeeded(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        await reader.fail()
        await first.value
        #expect(store.entry(for: lookup) == nil)

        let second = Task { await store.loadIfNeeded(lookup, at: now) }
        #expect(await waitUntil { await reader.pending == 1 })
        await reader.release(with: programme("Zweiter Versuch", endsIn: 3600, now: now))
        await second.value
        #expect(store.entry(for: lookup)?.now?.title == "Zweiter Versuch")
    }
}

/// B-890: Der Hintergrund-Leser reicht den Schalter „mit Beschreibung" durch — und liest ohne ihn
/// wie bisher (Senderlisten bleiben unberührt).
@Suite("NowNextBackgroundReader · Beschreibung")
@MainActor
struct NowNextReaderDescriptionTests {
    private func makeContainer(sourceID: UUID) throws -> ModelContainer {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: "sport.one", title: "Sportschau", desc: " Fußball live ",
            start: Date.now.addingTimeInterval(-3600), stop: Date.now.addingTimeInterval(3600),
            sourceID: sourceID
        ))
        try context.save()
        return container
    }

    @Test func theDefaultReaderCarriesNoDescription() async throws {
        let sourceID = UUID()
        let reader = NowNextBackgroundReader(container: try makeContainer(sourceID: sourceID))
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "sport.one", name: "Sport", shiftSeconds: nil))
        let result = try await reader.nowNext(lookup, sourceID: sourceID, at: .now)
        #expect(result.now?.title == "Sportschau")
        #expect(result.now?.desc == nil)
    }

    @Test func theSwitchedOnReaderCarriesTheTrimmedDescription() async throws {
        let sourceID = UUID()
        let reader = NowNextBackgroundReader(
            container: try makeContainer(sourceID: sourceID), includingDescription: true
        )
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "sport.one", name: "Sport", shiftSeconds: nil))
        let result = try await reader.nowNext(lookup, sourceID: sourceID, at: .now)
        #expect(result.now?.desc == "Fußball live")
    }

    @Test func theViewStoreSwitchReachesTheReader() async throws {
        let sourceID = UUID()
        let container = try makeContainer(sourceID: sourceID)
        let lookup = try #require(LiveProgrammeLayout.channelLookup(tvgID: "sport.one", name: "Sport", shiftSeconds: nil))
        let plain = NowNextViewStore(container: container, sourceID: sourceID)
        let player = NowNextViewStore(container: container, sourceID: sourceID, includingDescription: true)
        await plain.loadIfNeeded(lookup, at: .now)
        await player.loadIfNeeded(lookup, at: .now)
        #expect(plain.entry(for: lookup)?.now?.desc == nil)
        #expect(player.entry(for: lookup)?.now?.desc == "Fußball live")
    }
}
