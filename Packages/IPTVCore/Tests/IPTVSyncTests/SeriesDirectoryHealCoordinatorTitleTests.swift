import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 P2: `ensureHealed` behält seinen Vertrag (nur Serienableitung); die
/// Titel-Heilung läuft danach getrennt im Hintergrund, koalesziert, mit denselben Import- und
/// Reset-Grenzen. Kein bestehender Verbraucher wartet auf sie.
@Suite struct SeriesDirectoryHealCoordinatorTitleTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func hit() { lock.withLock { value += 1 } }
    }

    private actor Flag {
        private(set) var value = false
        func set() { value = true }
    }

    private func store() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        return (container, sourceID)
    }

    /// Der Titel-Lauf steht still: `ensureHealed` ist trotzdem sofort zurück.
    @Test func ensureHealedWartetNichtAufDenAngehaltenenTitelLauf() async throws {
        let (container, sourceID) = try store()
        let started = TestSignal()
        let release = TestSignal()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in
            await started.open()
            await release.wait()
        })
        let finished = Flag()
        let call = Task {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
            await finished.set()
        }
        await started.wait()
        await waitUntil("ensureHealed endet, während der Titel-Lauf noch angehalten ist") {
            await finished.value
        }
        await release.open()
        await call.value
        await coordinator.cancelInFlightWork()
    }

    /// Zwei Aufrufe, solange der Lauf läuft: genau ein Lauf.
    @Test func titelLaufWirdJeQuelleKoalesziert() async throws {
        let (container, sourceID) = try store()
        let started = TestSignal()
        let release = TestSignal()
        let runs = Counter()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in
            runs.hit()
            await started.open()
            await release.wait()
        })
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await started.wait()
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        #expect(runs.count == 1)
        await release.open()
        await coordinator.cancelInFlightWork()
    }

    /// Das Import-Fenster bricht den laufenden Titel-Lauf ab und wartet ihn ab; im offenen Fenster
    /// startet keiner.
    @Test func importFensterBrichtDenTitelLaufAbUndSperrtNeueStarts() async throws {
        let (container, sourceID) = try store()
        let started = TestSignal()
        let sawCancel = Flag()
        let runs = Counter()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in
            runs.hit()
            await started.open()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
            await sawCancel.set()
        })
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await started.wait()

        await coordinator.beginImport(sourceID: sourceID)
        #expect(await sawCancel.value, "beginImport kehrt erst zurück, wenn der Titel-Lauf beendet ist")

        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        #expect(runs.count == 1, "im offenen Import-Fenster startet kein neuer Lauf")

        await coordinator.endImport(sourceID: sourceID)
    }

    /// Reset: `cancelInFlightWork` bricht den Titel-Lauf ab und wartet ihn ab; nach dem Anhalten
    /// (`ActivityQuiesce`) startet keiner.
    @Test func resetBrichtDenTitelLaufAbUndSperrtNeueStarts() async throws {
        let (container, sourceID) = try store()
        let started = TestSignal()
        let sawCancel = Flag()
        let runs = Counter()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in
            runs.hit()
            await started.open()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
            await sawCancel.set()
        })
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await started.wait()
        await coordinator.cancelInFlightWork()
        #expect(await sawCancel.value)

        let gate = ActivityQuiesce()
        gate.engage()
        await ActivityQuiesce.$current.withValue(gate) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
        }
        #expect(runs.count == 1)
    }
    /// Der Abschluss der Titelkennungs-Reparatur erreicht den Beobachter mit der Quelle; ohne Meldung des Laufs bleibt er still
    /// (Eine Fläche, die ungebündelt las, lädt über diesen einen Weg nach).
    @Test func abschlussDerTitelReparaturErreichtDenBeobachter() async throws {
        let (container, sourceID) = try store()
        let seen = SourceList()
        let silent = SeriesDirectoryHealCoordinator(titleHeal: { _, _, _ in })
        await silent.observeTitleKeyStamps { seen.add($0.sourceID) }
        await silent.ensureHealed(container: container, sourceID: sourceID)
        await silent.cancelInFlightWork()
        #expect(seen.values.isEmpty, "ein Lauf ohne gespeicherten Stempel meldet nichts")

        let stamping = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await stamping.observeTitleKeyStamps { seen.add($0.sourceID) }
        await stamping.ensureHealed(container: container, sourceID: sourceID)
        await waitUntil("der Beobachter bekommt den Abschluss") { seen.values == [sourceID] }
        await stamping.cancelInFlightWork()

        await stamping.observeTitleKeyStamps(nil)
        await stamping.ensureHealed(container: container, sourceID: sourceID)
        await stamping.cancelInFlightWork()
        #expect(seen.values == [sourceID], "ein zurückgenommener Beobachter hört nichts mehr")
    }

    /// Startverlust: Ein Abschluss vor der Anmeldung des Beobachters geht nicht verloren; die Anmeldung bekommt ihn
    /// nachgeliefert, mit einem gültigen Signal. Rot: die Schleife über `stampedSources` in `observeTitleKeyStamps` entfernen.
    @Test func einBeobachterNachDemAbschlussBekommtIhnNachgeliefert() async throws {
        let (container, sourceID) = try store()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await waitUntil("der Abschluss ist gemerkt") { await coordinator.stampedSourcesForTest.contains(sourceID) }
        let seen = SignalList()
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        #expect(seen.values.map(\.sourceID) == [sourceID], "nachgeliefert, einmal")
        #expect(seen.values.first?.isCurrent == true)
        await coordinator.cancelInFlightWork()
    }

    /// Import: Der gespeicherte Teilstempel wird **nicht während** des Imports zugestellt, aber **nach** dessen Ende — auch
    /// wenn der Import scheitert und keinen Katalog ersetzt. Rot: die Zeile in `endImport` entfernen (kein Nachlauf) bzw. den Import-Guard in
    /// `announceTitleKeys` entfernen (Zustellung mitten im Import).
    @Test func einAbschlussWaehrendEinesImportsWirdNachDessenEndeZugestellt() async throws {
        let (container, sourceID) = try store()
        let started = TestSignal()
        let seen = SignalList()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in
            onStamped()
            await started.open()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        })
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await started.wait()
        await coordinator.beginImport(sourceID: sourceID)
        #expect(seen.values.isEmpty, "mitten im Import wird nichts zugestellt")
        await coordinator.endImport(sourceID: sourceID)
        #expect(seen.values.map(\.sourceID) == [sourceID], "nach dem Ende des Imports einmal")
        #expect(seen.values.first?.isCurrent == true)
        await coordinator.cancelInFlightWork()
    }

    /// Reset: Ein Abschluss, der unter einem Reset eintrifft, verfällt — auch nach der Freigabe der Sperre und bei später
    /// Anmeldung. Rot: `stampedSources.removeAll()` in `cancelInFlightWork` entfernen (späte Nachlieferung) bzw. den Sperr-Guard in `announceTitleKeys` (Zustellung unter dem Reset).
    @Test func einAbschlussUnterEinemResetVerfaellt() async throws {
        let (container, sourceID) = try store()
        let quiesce = ActivityQuiesce()
        let started = TestSignal()
        let seen = SignalList()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in
            onStamped()
            await started.open()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        })
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        await ActivityQuiesce.$current.withValue(quiesce) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
            await started.wait()
            quiesce.engage()
            await coordinator.cancelInFlightWork()
            quiesce.release()
        }
        #expect(seen.values.isEmpty, "unter dem Reset wird nichts zugestellt")
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        #expect(seen.values.isEmpty, "auch später wird ein verfallener Abschluss nicht nachgeliefert")
    }

    /// Ein zugestelltes Signal wirkt nur, solange weder Reset noch Import seit seiner Entstehung lagen (die Schreibstelle der App fragt das).
    @Test func einSignalVerfaelltDurchImportUndReset() async throws {
        let (container, sourceID) = try store()
        let quiesce = ActivityQuiesce()
        let seen = SignalList()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        await ActivityQuiesce.$current.withValue(quiesce) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
        }
        await waitUntil("ein Signal liegt vor") { seen.values.count == 1 }
        let signal = try #require(seen.values.first)
        #expect(signal.isCurrent)
        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        #expect(!signal.isCurrent, "während eines Imports")
        ImportActivityRegistry.shared.end(sourceID: sourceID)
        #expect(!signal.isCurrent, "nach einem Import seit der Entstehung")
        await coordinator.cancelInFlightWork()
    }

    private final class SourceList: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [UUID] = []
        var values: [UUID] { lock.withLock { list } }
        func add(_ id: UUID) { lock.withLock { list.append(id) } }
    }

    private final class SignalList: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [TitleKeyStampSignal] = []
        var values: [TitleKeyStampSignal] { lock.withLock { list } }
        func add(_ signal: TitleKeyStampSignal) { lock.withLock { list.append(signal) } }
    }
}
