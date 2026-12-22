import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// Die Fortschrittslesung der Filmseite als Naht der gehosteten Tests (B-908 P4d-1): zählt die Abrufe, liefert je Abruf
/// (nach Reihenfolge, ab 1) einen festen Wert und kann einzelne Abrufe anhalten und gezielt freigeben.
final class MovieProgressScript: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var values: [Int: WatchProgressSnapshot?] = [:]
    private var fallback: WatchProgressSnapshot?
    private var holding: Set<Int> = []
    private var held: [Int: CheckedContinuation<Void, Never>] = [:]

    var calls: Int { lock.withLock { count } }
    var heldCalls: [Int] { lock.withLock { held.keys.sorted() } }
    func setDefault(_ value: WatchProgressSnapshot?) { lock.withLock { fallback = value } }
    func set(_ value: WatchProgressSnapshot?, call: Int) { lock.withLock { values[call] = .some(value) } }
    func hold(call: Int) { lock.withLock { _ = holding.insert(call) } }

    func release(call: Int) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            holding.remove(call)
            return held.removeValue(forKey: call)
        }
        waiting?.resume()
    }

    var loading: MovieDetailLoading { MovieDetailLoading(readProgress: { [self] _, _, _, _ in await read() }) }

    private func read() async -> WatchProgressSnapshot? {
        let (index, hold) = lock.withLock { () -> (Int, Bool) in
            count += 1
            return (count, holding.contains(count))
        }
        if hold { await withCheckedContinuation { continuation in lock.withLock { held[index] = continuation } } }
        return lock.withLock { values[index] ?? fallback }
    }
}

/// **Die Fortschritts-Schreibstelle der Filmseite** (B-908 P4d-1, B-937, HF1 bis HF6 und A6): Nur die jüngste Anforderung
/// im jetzigen Besuch schreibt `resumeSnapshot` und `hasResolvedProgress`. Die echte Seite mit der Ladenaht; die
/// Schreibentscheidungen meldet die Prüfnaht (`progressWrites`), die Quittung des Rückkehr-Tasks (`returnGate`) kommt am
/// Ende der Operation in der Seite.
@Suite(.serialized) @MainActor struct MovieProgressHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func snapshot(_ position: Double) async throws -> WatchProgressSnapshot {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(WatchProgress(
            streamID: "a", sourceID: sourceSnapshot.id, kind: .vod, positionSeconds: position, durationSeconds: 6_000
        ))
        try context.save()
        return try #require(
            try await WatchProgressRepository.make(modelContainer: container)
                .progress(streamID: "a", sourceID: sourceSnapshot.id, kind: .vod)
        )
    }

    /// Der Stand des Knopfes: Restzeit (nil ohne Fortsetzpunkt) und ob er aktiv ist.
    private func shown(_ hosted: DetailVersionHosted) -> (remaining: Double?, enabled: Bool)? {
        hosted.probe.starts.last.map { ($0.remaining, $0.enabled) }
    }

    private func isShown(_ hosted: DetailVersionHosted, _ remaining: Double?) -> Bool {
        guard let state = shown(hosted) else { return false }
        return state.enabled && state.remaining == remaining
    }

    private func page(
        _ script: MovieProgressScript, entry: String = "a", standReader: DetailVersionStandReader = DetailVersionStandReader()
    ) throws -> DetailVersionHosted {
        let reader = DetailVersionDeckReader()
        provide(reader, ids: ["a", "b"])
        return try host(reader: reader, entry: entry, standReader: standReader, loading: script.loading)
    }

    // MARK: - HF1, HF2: zwei Rückkehren

    @Test func hf1AeltereRueckkehrNachDerJuengerenSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(600))
            let hosted = try page(script)
            await settle { isShown(hosted, 5_400) }
            await settle { hosted.probe.loadRunEnds >= 1 }
            let base = script.calls
            script.set(try await snapshot(1_200), call: base + 1)
            script.set(try await snapshot(3_000), call: base + 2)
            script.hold(call: base + 1)
            let dismissed = try #require(hosted.probe.playerDismissed)
            dismissed()
            await settle { script.heldCalls == [base + 1] }
            #expect(script.heldCalls == [base + 1], "die ältere Rückkehr hängt an ihrer Lesung")
            dismissed()
            await settle { isShown(hosted, 3_000) }
            #expect(isShown(hosted, 3_000), "die jüngere Rückkehr gilt")
            script.release(call: base + 1)
            await settle { hosted.probe.returnGate.ends == 2 }
            #expect(hosted.probe.returnGate.ends == 2, "beide Tasks sind zu Ende")
            #expect(isShown(hosted, 3_000), "die ältere Antwort überschreibt die jüngere nicht")
            #expect(hosted.probe.progressWrites.suffix(2).map(\.accepted) == [true, false])
            await hosted.close()
        }
    }

    @Test func hf2VerspaeteterLeerwertUndFehlerGegenJuengerenErfolgUndUmgekehrt() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(600))
            let hosted = try page(script)
            await settle { isShown(hosted, 5_400) }
            await settle { hosted.probe.loadRunEnds >= 1 }
            let dismissed = try #require(hosted.probe.playerDismissed)
            // a) Ältere Antwort leer (Lesefehler ergibt „kein Stand“), jüngere Antwort ein Erfolg: Der Erfolg bleibt.
            var base = script.calls
            script.set(nil, call: base + 1)
            script.set(try await snapshot(3_000), call: base + 2)
            script.hold(call: base + 1)
            dismissed()
            await settle { script.heldCalls == [base + 1] }
            dismissed()
            await settle { isShown(hosted, 3_000) }
            script.release(call: base + 1)
            await settle { hosted.probe.returnGate.ends == 2 }
            #expect(isShown(hosted, 3_000), "der verspätete Leerwert löscht den jüngeren Erfolg nicht")
            #expect(hosted.probe.progressWrites.suffix(2).map(\.accepted) == [true, false])
            // b) Ältere Antwort ein Erfolg, jüngere leer: Die jüngste Anforderung gilt, auch als „kein Stand“.
            base = script.calls
            script.set(try await snapshot(1_000), call: base + 1)
            script.set(nil, call: base + 2)
            script.hold(call: base + 1)
            dismissed()
            await settle { script.heldCalls == [base + 1] }
            dismissed()
            await settle { isShown(hosted, nil) }
            script.release(call: base + 1)
            await settle { hosted.probe.returnGate.ends == 4 }
            #expect(isShown(hosted, nil), "der verspätete Erfolg setzt keinen älteren Stand wieder ein")
            #expect(hosted.probe.progressWrites.suffix(2).map(\.accepted) == [true, false])
            await hosted.close()
        }
    }

    // MARK: - HF3, HF4: Neuladen

    @Test func hf3RueckkehrTaskStartetErstNachBeginnEinesNeuenLadelaufs() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(600))
            let hosted = try page(script)
            await settle { isShown(hosted, 5_400) }
            await settle { hosted.probe.loadRunEnds >= 1 }
            let dismissed = try #require(hosted.probe.playerDismissed)
            let reload = try #require(hosted.probe.reload)
            hosted.probe.returnGate.holds = true
            dismissed()
            await settle { hosted.probe.returnGate.heldCount == 1 }
            #expect(hosted.probe.returnGate.heldCount == 1, "der Task der Rückkehr ist angehalten, bevor er etwas tut")
            let base = script.calls
            script.set(try await snapshot(1_200), call: base + 2)   // die Lesung des alten Tasks: überholt
            script.set(try await snapshot(3_000), call: base + 1)   // die Lesung des neuen Ladelaufs
            script.hold(call: base + 1)
            reload()
            await settle { script.heldCalls == [base + 1] }
            #expect(script.heldCalls == [base + 1], "der neue Lauf hängt nachweislich an seiner Fortschrittslesung")
            hosted.probe.returnGate.release()
            await settle { hosted.probe.returnGate.ends == 1 }
            #expect(hosted.probe.returnGate.ends == 1, "der alte Task ist zu Ende, bevor der neue Abruf freigegeben wird")
            #expect(shown(hosted)?.enabled == false, "der überholte Task macht den Knopf nicht bereit")
            #expect(hosted.probe.progressWrites.last?.accepted == false)
            script.release(call: base + 1)
            await settle { isShown(hosted, 3_000) }
            #expect(isShown(hosted, 3_000), "der Ladelauf schreibt selbst: Knopf bereit, kein Hängen")
            await hosted.close()
        }
    }

    @Test func hf4AbgebrochenerLadelaufOhneErsatzantwortMachtNichtBereitDerErsatzSchon() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(600))
            let hosted = try page(script)
            await settle { isShown(hosted, 5_400) }
            await settle { hosted.probe.loadRunEnds >= 1 }
            let reload = try #require(hosted.probe.reload)
            let base = script.calls
            script.set(try await snapshot(1_200), call: base + 1)   // der abgebrochene Lauf
            script.set(try await snapshot(3_000), call: base + 2)   // sein Ersatz
            script.hold(call: base + 1)
            script.hold(call: base + 2)
            reload()
            await settle { script.heldCalls == [base + 1] }
            reload()
            await settle { script.heldCalls == [base + 1, base + 2] }
            #expect(script.heldCalls == [base + 1, base + 2], "beide Läufe hängen an ihrer Lesung")
            script.release(call: base + 1)
            await settle { hosted.probe.progressWrites.last?.accepted == false }
            #expect(hosted.probe.progressWrites.last?.accepted == false, "die Antwort des abgebrochenen Laufs wird verworfen")
            #expect(shown(hosted)?.enabled == false, "ohne Antwort des Ersatzes wird der Knopf nicht bereit")
            script.release(call: base + 2)
            await settle { isShown(hosted, 3_000) }
            #expect(isShown(hosted, 3_000), "der Ersatz hält die jüngere Nummer: Knopf bereit")
            await hosted.close()
        }
    }

    // MARK: - HF5: Besuch ersetzt

    @Test func hf5NichtGestarteterTaskVonAWirdNachWechselUndRueckwechselNichtMehrGelesen() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(600))
            let hosted = try page(script)
            await settle { isShown(hosted, 5_400) }
            await settle { hosted.probe.loadRunEnds >= 1 }
            let dismissed = try #require(hosted.probe.playerDismissed)
            hosted.probe.returnGate.holds = true
            dismissed()
            await settle { hosted.probe.returnGate.heldCount == 1 }
            #expect(hosted.probe.returnGate.heldCount == 1, "der Task von A ist angehalten, bevor er etwas tut")
            // A → B → A: Die Seite A ist neu gebaut, der Besuch ein anderer.
            let (toB, chooseB) = try #require(choice(hosted, "b"))
            chooseB(toB)
            await settle { shownID(hosted) == "b" }
            let (toA, chooseA) = try #require(choice(hosted, "a"))
            chooseA(toA)
            await settle { shownID(hosted) == "a" }
            await settle { isShown(hosted, 5_400) }
            let readsBefore = script.calls
            let writesBefore = hosted.probe.progressWrites.count
            hosted.probe.returnGate.release()
            await settle { hosted.probe.returnGate.ends == 1 }
            #expect(hosted.probe.returnGate.ends == 1, "der Task von A ist abgeschlossen")
            #expect(script.calls == readsBefore, "für den ersetzten Besuch wurde nicht mehr gelesen")
            #expect(hosted.probe.progressWrites.count == writesBefore, "und nichts geschrieben")
            await hosted.close()
        }
    }

    @Test func hf5LaufendeLesungVonAWirdNachDemWechselAmSchreibenGehindert() async throws {
        try await withDebugGate(true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(600))
            let hosted = try page(script)
            await settle { isShown(hosted, 5_400) }
            await settle { hosted.probe.loadRunEnds >= 1 }
            let dismissed = try #require(hosted.probe.playerDismissed)
            let base = script.calls
            script.set(try await snapshot(3_000), call: base + 1)
            script.hold(call: base + 1)
            dismissed()
            await settle { script.heldCalls == [base + 1] }
            #expect(script.heldCalls == [base + 1], "die Lesung von A läuft")
            let (toB, chooseB) = try #require(choice(hosted, "b"))
            chooseB(toB)
            await settle { shownID(hosted) == "b" }
            await settle { isShown(hosted, 5_400) }
            script.release(call: base + 1)
            await settle { hosted.probe.returnGate.ends == 1 }
            #expect(hosted.probe.returnGate.ends == 1)
            #expect(hosted.probe.progressWrites.last == .init(request: 2, accepted: false), "die späte Antwort von A wird verworfen")
            #expect(isShown(hosted, 5_400), "Seite B bleibt bei ihrem Stand")
            await hosted.close()
        }
    }

    // MARK: - HF6: ohne Fassungswahl

    enum Wiring: CaseIterable, CustomTestStringConvertible {
        case directPage, entryGateClosed, entryUserOff
        var testDescription: String { String(describing: self) }
    }

    @Test("Ohne Fassungswahl: Werte wie in der Basis, eine überholte Lesung wird verworfen", arguments: Wiring.allCases)
    func hf6OhneFassungswahlWerteWieBasisUeberholteLesungVerworfen(wiring: Wiring) async throws {
        try await withDebugGate(wiring == .entryGateClosed ? nil : true) {
            let script = MovieProgressScript()
            script.setDefault(try await snapshot(2_400))
            let standReader = DetailVersionStandReader()
            let reader = DetailVersionDeckReader()
            provide(reader, ids: ["a", "b"])
            // Die Hülle friert die Betriebsart beim Erzeugen ein: Tor zu oder Schalter aus ergibt den Aus-Zweig.
            let visit = DetailVersionVisit(
                kind: .vod, gateOpen: wiring != .entryGateClosed, userEnabled: wiring != .entryUserOff
            )
            let hosted = try host(
                reader: reader, visit: visit, standReader: standReader, loading: script.loading, direct: wiring == .directPage
            )
            await settle { isShown(hosted, 3_600) }
            #expect(isShown(hosted, 3_600), "Fortsetzen mit der Restzeit des eigenen Standes")
            #expect(hosted.probe.starts.last?.requiresChoice == true)
            #expect(reader.calls.isEmpty && standReader.calls.isEmpty, "weder Deck noch Titelstand werden gelesen")
            await settle { hosted.probe.loadRunEnds >= 1 }
            let dismissed = try #require(hosted.probe.playerDismissed)
            let base = script.calls
            script.set(try await snapshot(1_200), call: base + 1)
            script.set(try await snapshot(3_000), call: base + 2)
            script.hold(call: base + 1)
            dismissed()
            await settle { script.heldCalls == [base + 1] }
            dismissed()
            await settle { isShown(hosted, 3_000) }
            script.release(call: base + 1)
            await settle { hosted.probe.returnGate.ends == 2 }
            #expect(isShown(hosted, 3_000), "die überholte Lesung ist verworfen")
            #expect(hosted.probe.progressWrites.suffix(2).map(\.accepted) == [true, false])
            await hosted.close()
        }
    }
}
#endif
