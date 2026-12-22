import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Sperrkette: Titelfelder schreibt nur, wer das Nutzerdaten-Tor hält **und** die Katalogklammer der Quelle per
/// Sofortversuch bekommen hat. Besetzt heißt: kein Stempel, der Fortschritt wird trotzdem gespeichert, der Ausfall-Zähler steigt.
extension WatchProgressTitleStamp {
    @Suite struct Klammer: StampTestBed {
        /// Bühne und Aufruf je Weg; `id` ist die Stream-Kennung der Zeile.
        private func setup(_ weg: StampWeg) throws -> StampStage {
            switch weg {
            case .film:
                let world = try TitleWorld()
                try world.channel("11")
                return StampStage(world: world, id: "11", run: { try await play(world, "11", .vod, claim: claim(film: "11", in: world)) })
            case .xtreamFolge:
                let world = try xtreamWorld()
                return StampStage(world: world, id: "501", run: {
                    try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
                })
            case .m3uFolge:
                let world = try m3uWorld()
                return StampStage(world: world, id: "e1", run: { try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world)) })
            case .abschluss:
                let world = try m3uWorld()
                return StampStage(world: world, id: "e1", run: { try await finish(world, "e1", claim: claim(episode: "e1", parent: nil, in: world)) })
            }
        }

        /// Läuft `run` (in der Zeit des Halters) fertig? Wartet höchstens fünf Sekunden; sonst gilt es als blockiert.
        private func finishes(_ run: @escaping @Sendable () async throws -> Void) async throws -> Bool {
            let done = StampFlag()
            let task = Task { try await run(); done.set() }
            for _ in 0..<500 where !done.isSet { try await Task.sleep(for: .milliseconds(10)) }
            guard done.isSet else { return false }
            try await task.value
            return true
        }

        // MARK: - Fremder Halter

        @Test(arguments: StampWeg.allCases)
        func fremderHalterSpeichertDenFortschrittOhneStempelUndOhneZuWarten(_ weg: StampWeg) async throws {
            let stage = try setup(weg)
            let (world, id, run) = (stage.world, stage.id, stage.run)
            let holder = StampHolder()
            try await holder.start(world.source)
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            let finished = try await finishes(run)
            await holder.release()
            #expect(finished, "\(weg): wartet nicht auf den Katalogschreiber")
            #expect(try fields(world, id) == .none, "\(weg): kein Stempel")
            #expect(try world.progressRows().contains { $0.streamID == id }, "\(weg): der Fortschritt ist gespeichert")
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + 1, "\(weg): Ausfall +1")
        }

        @Test(arguments: StampWeg.allCases)
        func ohneHalterWirdGestempeltUndDerZaehlerBleibt(_ weg: StampWeg) async throws {
            let stage = try setup(weg)
            let (world, id, run) = (stage.world, stage.id, stage.run)
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            try await run()
            #expect(try fields(world, id).key == world.key, "\(weg): gestempelt")
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before)
        }

        // MARK: - Ein Schreiber im Haken nach der letzten Prüfung wartet

        @Test func einKatalogschreiberNachDerLetztenPruefungWartetBisNachDemSpeichern() async throws {
            let world = try xtreamWorld()
            let seenByWriter = ProgressSeen()
            let writer = TaskBox()
            let probe = WatchProgressRepository.TitleStampProbe(beforeSave: {
                writer.set(Task {
                    try await SourceWriteGate.withExclusiveAccess(sourceID: world.source) {
                        seenByWriter.set((try? ModelContext(world.container).fetch(FetchDescriptor<WatchProgress>()).first?.titleKey) ?? nil)
                    }
                })
                Thread.sleep(forTimeInterval: 0.3)
            })
            try await WatchProgressRepository.TitleStampProbe.$current.withValue(probe) {
                try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
            }
            _ = try await writer.task?.value
            #expect(try fields(world, "501").key == world.key, "gestempelt")
            #expect(seenByWriter.value == world.key, "der Schreiber lief erst nach dem Speichern (er sah den Stempel schon)")
        }

        // MARK: - Vollständige Zeile, Wurf

        @Test func eineVollstaendigeZeileNimmtKeineKlammer() async throws {
            let world = try TitleWorld()
            try world.channel("11")
            try await play(world, "11", .vod, claim: claim(film: "11", in: world))
            #expect(try fields(world, "11").key == world.key)
            let holder = StampHolder()
            try await holder.start(world.source)
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            let finished = try await finishes { try await play(world, "11", .vod, position: 200, claim: claim(film: "11", in: world)) }
            await holder.release()
            #expect(finished)
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before, "kein Ausfall: es fehlt kein Stempel")
            #expect(try position(world, "11") == 200)
        }

        @Test func einWurfImBelegSpeichertDenFortschrittUndLaesstAlleToreFrei() async throws {
            let world = try TitleWorld()
            try world.channel("11")
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            let probe = WatchProgressRepository.TitleStampProbe(generationReader: { _, _ in throw StampBoom() })
            try await WatchProgressRepository.TitleStampProbe.$current.withValue(probe) {
                try await play(world, "11", .vod, claim: claim(film: "11", in: world))
            }
            #expect(try fields(world, "11") == .none)
            #expect(try position(world, "11") == 100, "der Fortschritt ist gespeichert")
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + 1, "Wurf zählt als Ausfall")
            #expect(await !SourceWriteGate.shared.state(sourceID: world.source).isBusy, "Katalog-Tor frei")
            #expect(await !SourceWriteGate.syncedUserData.state(sourceID: world.source).isBusy, "Nutzerdaten-Tor frei")
            try await SourceWriteGate.withExclusiveAccess(sourceID: world.source) {}
        }

        @Test func eineGeaenderteRevisionZaehltAlsAusfall() async throws {
            let world = try m3uWorld()
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            let source = world.source
            let probe = WatchProgressRepository.TitleStampProbe(afterDirectoryPrepared: {
                for _ in 0..<2 { CatalogRevision.shared.bump(sourceID: source) }
            })
            try await WatchProgressRepository.TitleStampProbe.$current.withValue(probe) {
                try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
            }
            #expect(try fields(world, "e1") == .none)
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + 1)
        }

        // MARK: - Der Zähler zählt nur ein tatsächlich vorübergehendes Hindernis

        /// Zeile mit bereits gesetzter, **widersprechender** Identität bei belegter Klammer: Der Widerspruch ist dauerhaft, also kein
        /// Sofortversuch und kein Ausfall; der Fortschritt wird gespeichert.
        @Test(arguments: ["abweichende Kennung", "halbes Folgenpaar", "andere Nummern"])
        func einDauerhafterWiderspruchBeiBelegterKlammerZaehltNicht(_ name: String) async throws {
            let world = try m3uWorld()
            switch name {
            case "abweichende Kennung": try world.progress("e1", kind: .series, key: "t:fremd")
            case "halbes Folgenpaar": try world.progress("e1", kind: .series, season: 2)
            default: try world.progress("e1", kind: .series, season: 1, episode: 1)
            }
            let holder = StampHolder()
            try await holder.start(world.source)
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            let finished = try await finishes {
                try await play(world, "e1", .series, position: 200, claim: claim(episode: "e1", parent: nil, in: world))
            }
            await holder.release()
            #expect(finished)
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before, "\(name): dauerhaft, kein Ausfall")
            #expect(try position(world, "e1") == 200, "der Fortschritt ist gespeichert")
        }

        /// Ein ungerader Stand (Schreiber im Tor) lässt die Vorlesung `nil`: Die Nummern der Folge widersprechen dem Anker
        /// **dauerhaft**, also kein Ausfall; mit passenden Nummern ist es dagegen ein vorübergehender Ausfall (Gegenprobe).
        @Test(arguments: [false, true])
        func eineFehlendeVorlesungZaehltNurBeiPassendemAnker(matching: Bool) async throws {
            let world = matching ? try m3uWorld() : try m3uWorld(season: 1, number: 1)
            let source = world.source
            CatalogRevision.shared.bump(sourceID: source)
            defer { CatalogRevision.shared.bump(sourceID: source) }
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
            #expect(try fields(world, "e1") == .none)
            #expect(try position(world, "e1") == 100)
            let delta = StampOutageCounter.shared.value(sourceID: world.source) - before
            #expect(delta == (matching ? 1 : 0), matching ? "passender Anker: vorübergehend, +1" : "falsche Nummern: dauerhaft, +0")
        }

        @Test(arguments: [false, true])
        func altesVerzeichnisZaehltNurBeiPassendenNummern(matching: Bool) async throws {
            let world = try m3uWorld(number: matching ? 3 : 1)
            let context = ModelContext(world.container)
            let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
            meta.seriesDirectoryTitleKeyVersion = 0
            try context.save()
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world))
            #expect(try fields(world, "e1") == .none)
            #expect(try position(world, "e1") == 100)
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + (matching ? 1 : 0))
        }

        @Test(arguments: [false, true], [false, true])
        func alterKennungsstempelZaehltAberEinWiderspruchNicht(film: Bool, stale: Bool) async throws {
            let world = try TitleWorld(kind: .xtream, stamped: !stale)
            let id = film ? "11" : "501"
            try world.channel(film ? id : "P1", kind: film ? .vod : .series, key: stale ? world.key : "t:999")
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            if film {
                try await play(world, id, .vod, claim: claim(film: id, in: world))
                #expect(try position(world, id) == 100)
            } else {
                try await finish(world, id, claim: claim(episode: id, parent: "P1", in: world))
                #expect(try world.progressRows().first?.finished == true)
            }
            #expect(try fields(world, id) == .none)
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before + (stale ? 1 : 0))
        }

        @Test func listenwiderspruchZaehltAuchBeiAltemKennungsstempelNicht() async throws {
            let world = try TitleWorld(kind: .xtream, stamped: false)
            try world.channel("P1", kind: .series)
            try storeList(world, json: WatchProgressTitleStamp.list(#"{"id":501,"episodeNum":9,"season":2}"#))
            let before = StampOutageCounter.shared.value(sourceID: world.source)
            try await play(world, "501", .series, claim: claim(episode: "501", parent: "P1", in: world))
            #expect(try fields(world, "501") == .none)
            #expect(try position(world, "501") == 100)
            #expect(StampOutageCounter.shared.value(sourceID: world.source) == before)
        }

        // MARK: - Eine Nachstempel-Einheit macht den Speicher nicht ungültig

        @Test func eineNachstempelEinheitEntwertetDenSpeicherNicht() async throws {
            let world = try m3uWorld(directoryKey: "t:anderes")
            let cache = StampDirectoryCache(), counter = StampReadCounter()
            func tick() async throws {
                try await StampDirectoryCache.$current.withValue(cache) {
                    try await WatchProgressRepository.TitleStampProbe.$current.withValue(
                        .init(afterDirectoryRead: { counter.hit() })
                    ) { try await play(world, "e1", .series, claim: claim(episode: "e1", parent: nil, in: world)) }
                }
            }
            try await tick()
            let unit: Void? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: world.source) {}
            #expect(unit != nil)
            try await tick()
            #expect(counter.count == 1, "der Sofortversuch zählt nicht: der Eintrag gilt weiter")
            try await SourceWriteGate.withExclusiveAccess(sourceID: world.source) {}
            try await tick()
            #expect(counter.count == 2, "ein echter Katalogschreiber entwertet ihn")
        }
    }
}

private final class ProgressSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    func set(_ value: String?) { lock.lock(); stored = value; lock.unlock() }
    var value: String? { lock.lock(); defer { lock.unlock() }; return stored }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Task<Void, Error>?
    func set(_ task: Task<Void, Error>) { lock.lock(); stored = task; lock.unlock() }
    var task: Task<Void, Error>? { lock.lock(); defer { lock.unlock() }; return stored }
}

enum StampWeg: CaseIterable { case film, xtreamFolge, m3uFolge, abschluss }

/// Ein fremder Katalogschreiber, der das Katalog-Tor der Quelle hält, bis `release()` gerufen wird.
final class StampHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private(set) var task: Task<Void, Error>?
    func start(_ source: UUID) async throws {
        task = Task { [self] in
            try await SourceWriteGate.withExclusiveAccess(sourceID: source) {
                while !isOpen { try await Task.sleep(for: .milliseconds(10)) }
            }
        }
        while !(await SourceWriteGate.shared.state(sourceID: source).isBusy) { try await Task.sleep(for: .milliseconds(5)) }
    }
    private var isOpen: Bool { lock.withLock { open } }
    func release() async { lock.withLock { open = true }; _ = try? await task?.value }
}

final class StampFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

struct StampStage {
    let world: TitleWorld
    let id: String
    let run: @Sendable () async throws -> Void
}

private struct StampBoom: Error {}
