#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-1: Ein Stempel wird nur geschrieben, wenn sein Beleg zum aktuellen Auftrag gehört
/// (Katalogstand, Importfenster, Reset-Epoche), das Schreibbudget zählt tatsächliche Zeilen je ganzer Identität, und ein
/// Abbruch meldet nie einen Bericht. Alle Namen und Kennungen sind erfunden.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Belegstand, Budget, Abbruch (B-908 P7-3a-1)") struct NachstempelnStand: NachstempelBed {
        /// Zwei Kandidaten „a“ (neuer, wird zuerst belegt) und „b“ als Fortschritt oder als Favorit.
        private func twoCandidates(favorite: Bool) throws -> TitleWorld {
            let world = try TitleWorld()
            for (index, id) in ["a", "b"].enumerated() {
                try world.channel(id)
                if favorite { try world.favorite(id, added: Double(10 - index)) } else { try world.progress(id, updated: Double(10 - index)) }
            }
            return world
        }

        private func keys(_ world: TitleWorld, favorite: Bool) throws -> [String?] {
            try ["a", "b"].map { favorite ? try key(world, favorite: $0) : try key(world, progress: $0) }
        }

        /// Beim zweiten Beleg (b) ändert sich der Katalog: `change` läuft in der Klammer von b. Ein echter Katalogschreiber
        /// läuft durch das Katalog-Tor und zählt die Revision (Beginn, Ende); der Haken ahmt das nach (zwei Schritte).
        private func changingDuringSecondProof(
            _ world: TitleWorld, _ change: @escaping @Sendable (ModelContext) -> Void
        ) async throws -> TitleStamping.Report {
            let calls = DeckReadCounter()
            let (container, source) = (world.container, world.source)
            let failures = NachstempelLog<String>()
            defer { #expect(failures.values.isEmpty, "die simulierte Katalogänderung wurde gespeichert") }
            return try await stamp(world) { probe, _ in
                probe.afterAnchor = {
                    calls.hit()
                    guard calls.value == 2 else { return }
                    let context = ModelContext(container)
                    CatalogRevision.shared.bump(sourceID: source)
                    change(context)
                    do { try context.save() } catch { failures.add("\(error)") }
                    CatalogRevision.shared.bump(sourceID: source)
                }
            }
        }

        // MARK: - Belegstand

        @Test func einKatalogwechselNachDemErstenBelegSchreibtDenAltenBelegNicht() async throws {
            for favorite in [false, true] {
                let world = try twoCandidates(favorite: favorite)
                let source = world.source
                let report = try await changingDuringSecondProof(world) { context in
                    for meta in (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? [] where meta.sourceID == source {
                        meta.setActiveChannelGeneration(UUID(), for: .vod)
                    }
                }
                #expect(try keys(world, favorite: favorite) == [nil, nil], "A stammt aus der alten Generation (favorit: \(favorite))")
                #expect(report.ended == .catalog)
            }
        }

        @Test func einKennungsStempelWechselOhneGenerationswechselSchreibtDenAltenBelegNicht() async throws {
            for favorite in [false, true] {
                let world = try twoCandidates(favorite: favorite)
                let source = world.source
                let report = try await changingDuringSecondProof(world) { context in
                    for meta in (try? context.fetch(FetchDescriptor<CachedSourceMeta>())) ?? [] where meta.sourceID == source {
                        meta.setTitleKeyVersion(0, for: .vod)
                    }
                }
                #expect(try keys(world, favorite: favorite) == [nil, nil], "favorit: \(favorite)")
                #expect(report.ended == .catalog)
            }
        }

        @Test func einVollstaendigZwischenPlanUndStapelLiegendesImportfensterEndetDenLauf() async throws {
            for favorite in [false, true] {
                let world = try twoCandidates(favorite: favorite)
                let source = world.source
                let report = try await stamp(world) { probe, _ in
                    probe.afterPlan = { ImportActivityRegistry.shared.begin(sourceID: source); ImportActivityRegistry.shared.end(sourceID: source) }
                }
                #expect(report.ended == .importing, "der Import ist beendet, das Fenster lag aber dazwischen")
                #expect(try keys(world, favorite: favorite) == [nil, nil])
            }
        }

        @Test func einResetNachDemZuweisenVorDemSpeichernLaesstNichtsStehenAuchNachDerFreigabe() async throws {
            let world = try twoCandidates(favorite: false)
            let quiesce = ActivityQuiesce()
            let report = try await stamp(world, quiesce: quiesce) { probe, _ in
                probe.beforeSave = { quiesce.engage(); quiesce.release() }
            }
            #expect(report.ended == .reset, "die Epoche hat gewechselt, auch wenn die Sperre schon frei ist")
            #expect(try keys(world, favorite: false) == [nil, nil])
        }

        // MARK: - Budget

        /// Eine Identität mit `rows` Zeilen für Film `id` (gleiche Katalogzeile, Duplikate des Fortschritts).
        private func identity(_ world: TitleWorld, _ id: String, rows: Int, updated: Double) throws {
            try world.channel(id)
            for index in 0..<rows { try world.progress(id, position: Double(index), updated: updated) }
        }

        @Test func eineIdentitaetDieNichtMehrInsRestbudgetPasstBleibtGanzUnberuehrt() async throws {
            let world = try TitleWorld()
            try identity(world, "x", rows: 2, updated: 10)
            try identity(world, "y", rows: 2, updated: 5)
            let limits = TitleStamping.Limits(pageSize: 10, scanCap: 40, stampCap: 3, batchSize: 10)
            let report = try await stamp(world) { probe, _ in probe.limits = limits }
            #expect(report.progressStamped == 2, "Restbudget 1, Gruppe mit 2 Zeilen: nie geteilt, nie überzogen")
            #expect(report.cappedEarly)
            #expect(try world.progressRows().filter { $0.streamID == "y" }.allSatisfy { $0.titleKey == nil })
        }

        @Test func eineIdentitaetUeberDemGanzenLaufdeckelWirdNieGeschrieben() async throws {
            let world = try TitleWorld()
            try identity(world, "x", rows: 5, updated: 10)
            let limits = TitleStamping.Limits(pageSize: 10, scanCap: 40, stampCap: 3, batchSize: 10)
            let report = try await stamp(world) { probe, _ in probe.limits = limits }
            #expect(report.progressStamped == 0)
            #expect(report.cappedEarly)
            #expect(try world.progressRows().allSatisfy { $0.titleKey == nil })
        }

        @Test func eineUebergrosseIdentitaetBekommtEinenEigenenStapelUndDieAndereBleibtGetrennt() async throws {
            let world = try TitleWorld()
            try identity(world, "q", rows: 1, updated: 10)
            try identity(world, "p", rows: 5, updated: 5)
            let saved = NachstempelLog<Int>()
            let limits = TitleStamping.Limits(pageSize: 10, scanCap: 40, stampCap: 100, batchSize: 3)
            let report = try await stamp(world) { probe, _ in
                probe.limits = limits
                probe.afterSave = { saved.add($0) }
            }
            #expect(report.progressStamped == 6)
            #expect(saved.values.filter { $0 > 0 } == [1, 5], "zwei Speicherungen: die normale Identität, dann die große allein")
        }

        // MARK: - Abbruch

        @Test func einAbbruchNachDerLetztenBeleglesungWirftUndLaesstDenStapelLeer() async throws {
            let world = try filmWorld()
            let task = Task { try await self.stamp(world) { probe, _ in probe.beforeSave = { Self.cancel() } } }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try key(world, progress: "11") == nil, "der aktuelle Stapel ist zurückgerollt")
        }

        @Test func einAbbruchNachDemLetztenSpeichernWirftObwohlDerStapelBleibt() async throws {
            let world = try filmWorld()
            let task = Task { try await self.stamp(world) { probe, _ in probe.afterSave = { _ in Self.cancel() } } }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try key(world, progress: "11") == world.key, "der gespeicherte Stapel bleibt, es gibt keinen Bericht")
        }

        private static func cancel() { withUnsafeCurrentTask { $0?.cancel() } }
    }
}
#endif
