#if DEBUG
import Testing
import Foundation
import SwiftData
@testable import IPTVModels
@testable import IPTVSync

/// B-908 (Katalogklammer als Sofortversuch): Das Nachstempeln wartet nie auf ein Katalogtor. Ein fremder Halter beendet den
/// Lauf mit `.busy`; ein Katalogschreiber zwischen Beleg und Klammer (auch unter gleicher Generation) macht daraus `.catalog`,
/// ein Schreiber schon beim Beleg ebenso. Alle Namen und Kennungen sind erfunden.
extension WatchProgressTitleStamp {
    @Suite("Nachstempeln: Sofortversuch der Katalogklammer (B-908)") struct NachstempelnKatalogklammer: NachstempelBed {
        /// Ein Katalogschreiber der Quelle, der das Tor hält, bis `release` aufgeht (zählt die Revision wie jeder Schreiber).
        private static func startHolder(
            source: UUID, release: TestSignal, entered: DispatchSemaphore
        ) -> Task<Void, Error> {
            Task {
                try await SourceWriteGate.withExclusiveAccess(sourceID: source) {
                    entered.signal()
                    await release.wait()
                }
            }
        }

        @Test func einFremderHalterNachDemBelegEndetDenLaufMitBusyOhneZuWarten() async throws {
            for favorite in [false, true] {
                let world = try TitleWorld()
                try world.channel("a")
                if favorite { try world.favorite("a") } else { try world.progress("a") }
                let (release, entered, source) = (TestSignal(), DispatchSemaphore(value: 0), world.source)
                let started = NachstempelLog<Task<Void, Error>>()
                let run = Task {
                    try await self.stamp(world) { probe, _ in
                        // Der Halter kommt nach der Revisionslesung (Beginn des Stapels) und vor der Klammer.
                        probe.afterAnchor = {
                            guard started.values.isEmpty else { return }
                            started.add(Self.startHolder(source: source, release: release, entered: entered))
                            _ = entered.wait(timeout: .now() + 2)
                        }
                    }
                }
                // Gedeckelt in Zeit. Wartete der Lauf auf das Tor (alter Erwerb), gewinnt der Zeitgeber: Wartestand
                // erfassen, Lauf abbrechen und Halter freigeben, **bevor** die Gruppe auf ihre Kinder wartet.
                var waiting = -1
                var timedOut = false
                let outcome = await withTaskGroup(of: (zeit: Bool, bericht: TitleStamping.Report?).self) { group in
                    group.addTask { (false, try? await run.value) }
                    group.addTask { try? await Task.sleep(for: .seconds(8)); return (true, nil) }
                    let first = await group.next() ?? (true, nil)
                    waiting = await SourceWriteGate.shared.state(sourceID: source).waiting
                    if first.zeit { timedOut = true; run.cancel() }
                    await release.open()
                    group.cancelAll()
                    return first
                }
                let report = outcome.bericht
                #expect(!timedOut, "der Lauf kam zurück, ohne auf das Tor zu warten (favorit: \(favorite))")
                try await started.values.first?.value
                #expect(report?.ended == .busy, "favorit: \(favorite)")
                #expect(waiting == 0, "der Lauf hat sich nicht ins Tor eingereiht (favorit: \(favorite))")
                let stored = favorite ? try key(world, favorite: "a") : try key(world, progress: "a")
                #expect(stored == nil)
            }
        }

        @Test func einKatalogschreiberUnterGleicherGenerationZwischenBelegUndKlammerGiltAlsCatalog() async throws {
            for favorite in [false, true] {
                let world = try TitleWorld()
                try world.channel("a")
                if favorite { try world.favorite("a") } else { try world.progress("a") }
                let source = world.source
                let report = try await stamp(world) { probe, _ in
                    // Wie die Serien-Heilung: schreibt Katalogzeilen um, Generation und Kennungs-Stempel bleiben gleich.
                    probe.afterAnchor = {
                        CatalogRevision.shared.bump(sourceID: source)
                        CatalogRevision.shared.bump(sourceID: source)
                    }
                }
                #expect(report.ended == .catalog, "favorit: \(favorite)")
                let stored = favorite ? try key(world, favorite: "a") : try key(world, progress: "a")
                #expect(stored == nil)
            }
        }

        @Test func einKatalogschreiberDerSchonBeimBelegImTorIstEndetDenLaufAlsCatalog() async throws {
            let world = try filmWorld()
            let source = world.source
            let report = try await stamp(world) { probe, _ in
                probe.batchStarted = { CatalogRevision.shared.bump(sourceID: source) }  // ungerade: ein Schreiber ist im Tor
            }
            CatalogRevision.shared.bump(sourceID: source)  // die Quelle ist frisch je Test; Parität zurück
            #expect(report.ended == .catalog)
            #expect(try key(world, progress: "11") == nil)
        }

        @Test func einRuhigerKatalogStempeltUndZaehltDieRevisionNicht() async throws {
            let world = try filmWorld()
            let start = CatalogRevision.shared.value(sourceID: world.source)
            let report = try await stamp(world)
            #expect(report.progressStamped == 1 && report.ended == nil)
            #expect(try key(world, progress: "11") == world.key)
            #expect(CatalogRevision.shared.value(sourceID: world.source) == start, "der Stempler zählt nicht")
        }
    }
}
#endif
