#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 P7-3a-1 (Plan §31.8, NS13 bis NS15, NS19 bis NS25): Deckel, Identitäten und alles, was sich zwischen Plan und Stapel
/// ändern kann. Die Deckel laufen verkleinert (Seite 10, Stapel 10, Lesen 40, Stempeln 20 statt 500/200/20.000/2.000); die
/// Bedingungen sind dieselben. Alle Namen und Kennungen sind erfunden.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Deckel und Schreibstelle (B-908 P7-3a-1)") struct NachstempelnGrenzen: NachstempelBed {
        private let small = TitleStamping.Limits(pageSize: 10, scanCap: 40, stampCap: 20, batchSize: 10)

        // MARK: - Zwischen Plan und Stapel (NS13 bis NS15, NS24)

        @Test func ns13SchreibTorGenerationWechseltZwischenPlanUndStapel() async throws {
            let world = try filmWorld()
            let previous = TitleGroupingReleaseGate.debugWriteRawValue
            defer { TitleGroupingReleaseGate.setDebugWriteOverride(previous) }
            let report = try await stamp(world) { probe, _ in
                probe.afterPlan = { TitleGroupingReleaseGate.setDebugWriteOverride(nil) }
            }
            #expect(report.ended == .generation)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns13bSchalterWechseltZwischenPlanUndStapel() async throws {
            let world = try filmWorld()
            let report = try await stamp(world) { probe, defaults in
                probe.afterPlan = { TitleGroupingUserSetting.setEnabled(false, in: defaults.value) }
            }
            #expect(report.ended == .switchOff)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns14QuelleGeloeschtVorDemStapelEndetStill() async throws {
            let world = try filmWorld()
            let source = world.source
            let report = try await stamp(world) { probe, _ in
                probe.afterPlan = { [container = world.container] in
                    let context = ModelContext(container)
                    for row in (try? context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == source }))) ?? [] {
                        context.delete(row)
                    }
                    try? context.save()
                }
            }
            #expect(report.ended == .source)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns15ResetEpocheWechseltZwischenPlanUndStapel() async throws {
            let world = try filmWorld()
            let quiesce = ActivityQuiesce()
            let report = try await stamp(world, quiesce: quiesce) { probe, _ in
                probe.afterPlan = { quiesce.engage(); quiesce.release() }
            }
            #expect(report.ended == .reset)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns15bResetBeginntVorDemSpeichernKeineHalbeZeile() async throws {
            let world = try filmWorld()
            let quiesce = ActivityQuiesce()
            let saved = NachstempelLog<Int>()
            let report = try await stamp(world, quiesce: quiesce) { probe, _ in
                probe.beforeSave = { quiesce.engage() }
                probe.afterSave = { saved.add($0) }
            }
            quiesce.release()
            #expect(report.ended == .reset)
            #expect(saved.values.isEmpty, "gespeichert wurde nichts")
            #expect(try key(world, progress: "11") == nil, "keine halbe Zeile")
        }

        @Test func ns24ImportBeginntZwischenPlanUndStapel() async throws {
            let world = try filmWorld()
            let source = world.source
            defer { ImportActivityRegistry.shared.end(sourceID: source) }
            let report = try await stamp(world) { probe, _ in
                probe.afterPlan = { ImportActivityRegistry.shared.begin(sourceID: source) }
            }
            #expect(report.ended == .importing)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func ns24bLaeuftEinImportBeimStartKeinZugriff() async throws {
            let world = try filmWorld()
            let source = world.source
            ImportActivityRegistry.shared.begin(sourceID: source)
            defer { ImportActivityRegistry.shared.end(sourceID: source) }
            let reads = DeckReadCounter()
            let report = try await stamp(world) { probe, _ in probe.fetched = { _ in reads.hit() } }
            #expect(report.ended == .importing)
            #expect(reads.value == 0)
        }

        // MARK: - Fremde Zeilen (NS22, NS23)

        @Test func ns22ZeilenFremderQuelleUndOhneQuelleBleibenUnberuehrt() async throws {
            let world = try filmWorld()
            try edit(world) { context in
                context.insert(WatchProgress(streamID: "11", sourceID: UUID(), kind: .vod, positionSeconds: 1))
                context.insert(WatchProgress(streamID: "11", sourceID: nil, kind: .vod, positionSeconds: 2))
                context.insert(FavoriteChannel(channelStreamID: "11", sourceID: UUID(), kind: .vod))
                context.insert(FavoriteChannel(channelStreamID: "11", sourceID: nil, kind: .vod))
            }
            let report = try await stamp(world)
            #expect(report.progressStamped == 1, "nur die der eigenen Quelle")
            #expect(report.favoritesStamped == 0)
            let foreign = try world.progressRows().filter { $0.sourceID != world.source }
            #expect(foreign.count == 2 && foreign.allSatisfy { $0.titleKey == nil })
            #expect(try world.favoriteRows().allSatisfy { $0.titleKey == nil })
        }

        @Test func ns23StalkerQuelleKeinZugriffAufNutzerdaten() async throws {
            let world = try TitleWorld(kind: .stalker)
            try world.channel("11")
            try world.progress("11")
            let reads = DeckReadCounter()
            let report = try await stamp(world) { probe, _ in
                probe.fetched = { if case .source = $0 { return }; reads.hit() }
            }
            #expect(reads.value == 0)
            #expect(report.ended == nil && report.scanned == 0)
            #expect(try key(world, progress: "11") == nil)
        }

        // MARK: - Identitäten (NS20, NS20b, NS21, NS25)

        @Test func ns20VollstaendigesDuplikatMitAndererKennungVerhindertDieErgaenzungBeiderZeilen() async throws {
            let world = try filmWorld()
            try world.progress("11", key: "t:anderes", position: 50)
            let report = try await stamp(world)
            #expect(report.progressStamped == 0)
            #expect(try world.progressRows().filter { $0.streamID == "11" }.contains { Self.isEmpty($0.titleKey) })
        }

        @Test func ns20DuplikatMitGleicherKennungDieLeereWirdGefuellt() async throws {
            let world = try filmWorld()
            try world.progress("11", key: world.key, position: 50)
            let report = try await stamp(world)
            #expect(report.progressStamped == 1)
            #expect(try world.progressRows().filter { $0.streamID == "11" }.allSatisfy { $0.titleKey == world.key })
        }

        @Test func ns20bEineIdentitaetBleibtInEinemStapel() async throws {
            let world = try TitleWorld()
            try world.channel("11")
            for index in 0..<25 { try world.progress("11", position: Double(index)) }
            let saved = NachstempelLog<Int>()
            var limits = small
            limits.stampCap = 100
            let report = try await stamp(world) { probe, _ in
                probe.limits = limits
                probe.afterSave = { saved.add($0) }
            }
            #expect(report.progressStamped == 25)
            #expect(saved.values.filter { $0 > 0 } == [25], "ein Stapel, nie geteilt")
        }

        @Test func ns21AenderungenZwischenPlanUndStapelWerdenFrischGelesen() async throws {
            let world = try TitleWorld()
            for id in ["a", "b", "c"] { try world.channel(id); try world.progress(id) }
            let report = try await stamp(world) { probe, _ in
                probe.afterPlan = { [self, world] in
                    try? edit(world) { context in
                        for row in try context.fetch(FetchDescriptor<WatchProgress>()) {
                            switch row.streamID {
                            case "a": row.titleKey = "t:fremd"
                            case "b": context.delete(row)
                            default: row.positionSeconds = 4_242
                            }
                        }
                    }
                }
            }
            #expect(try key(world, progress: "a") == "t:fremd", "fremd gestempelt bleibt fremd")
            #expect(try key(world, progress: "b") == nil && !(try world.progressIDs().contains("b")), "gelöscht fällt heraus")
            #expect(try key(world, progress: "c") == world.key)
            #expect(try world.progressRows().first { $0.streamID == "c" }?.positionSeconds == 4_242, "Fortschritt bleibt")
            #expect(report.progressStamped == 1)
        }

        @Test func ns25FrischerKontextImStapelDieselbeAktorInstanzSiehtDenStandVonJetzt() async throws {
            let world = try TitleWorld()
            try world.progress("11")
            let actor = TitleStamping(modelContainer: world.container)
            // Lauf 1: ohne Anker kein Beleg; die Zeile wird im Stapel gelesen.
            let first = try await stamp(world, using: actor)
            #expect(first.progressStamped == 0)
            // Der Anker kommt; nach der Planung stempelt ein anderer Aktor die Zeile fremd.
            try world.channel("11")
            let second = try await stamp(world, using: actor) { probe, _ in
                probe.afterPlan = { [self, world] in try? setKey(world, progress: "11", "t:fremd") }
            }
            #expect(second.progressStamped == 0)
            #expect(try key(world, progress: "11") == "t:fremd", "kein Überschreiben aus einem alten Stand")
        }

        // MARK: - Deckel (NS19)

        @Test func ns19StempelDeckelBegrenztDieGestempeltenZeilen() async throws {
            let world = try TitleWorld()
            for index in 0..<25 {
                try world.channel("s\(index)")
                try world.progress("s\(index)", updated: Double(index))
            }
            let report = try await stamp(world) { probe, _ in probe.limits = small }
            #expect(report.progressStamped == 20)
            #expect(report.cappedEarly)
        }

        @Test func ns19UnbelegbareVorBelegbarenVerbrauchenNurLesebudget() async throws {
            let world = try TitleWorld()
            for index in 0..<30 { try world.progress("u\(index)", updated: 100 + Double(index)) }   // neuer, ohne Anker
            for index in 0..<6 {
                try world.channel("b\(index)")
                try world.progress("b\(index)", updated: Double(index))
            }
            let report = try await stamp(world) { probe, _ in probe.limits = small }
            #expect(report.progressStamped == 6, "alle belegbaren, obwohl 30 unbelegbare davor stehen")
            #expect(report.scanned == 36)
        }

        @Test func ns19LeseDeckelHaeltDieGeleseneMengeUndMeldetEs() async throws {
            let world = try TitleWorld()
            for index in 0..<50 {
                try world.channel("s\(index)")
                try world.progress("s\(index)", updated: Double(index))
            }
            var limits = small
            limits.stampCap = 100
            let report = try await stamp(world) { probe, _ in probe.limits = limits }
            #expect(report.scanned == 40, "höchstens scanCap Kennungen gelesen")
            #expect(report.progressStamped == 40)
            #expect(report.cappedEarly)
        }

        // MARK: - Hilfen

        private func run(_ actor: TitleStamping, _ world: TitleWorld) async throws -> TitleStamping.Report {
            try await ActivityQuiesce.$current.withValue(ActivityQuiesce()) {
                try await TitleGroupingReleaseGate.$testOverride.withValue(true) {
                    try await TitleStampingReleaseGate.$testOverride.withValue(true) {
                        try await actor.stamp(sourceID: world.source)
                    }
                }
            }
        }

        private static func isEmpty(_ value: String?) -> Bool { value?.isEmpty ?? true }
    }
}
#endif
