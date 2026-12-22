import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908: Die Import-Ausgänge des nachgelieferten Abschlusses der Titelkennungs-Reparatur — Erfolg, Fehler und Abbruch (für
/// Koordinator und Registry dieselbe Folge: Fenster auf, Fenster zu, dazu die Reservierung der App), Reset während des Imports und überlappende
/// (überholte) Importe. Das Signal bindet seine Gültigkeit an das Importfenster, nie an die Reservierung.
@Suite struct HealImportOutcomeTests {
    private func store() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        return (container, sourceID)
    }

    /// Import-Ausgänge: Erfolg, Fehler und Abbruch sehen der Koordinator und die Registry gleich — Fenster auf (`beginImport`),
    /// Fenster zu (`endImport`), dazu die Reservierung der App (`reserve`/`release`), die **nicht** zum Fenster gehört. Der nachgelieferte
    /// Abschluss muss gültig bleiben, auch wenn die App ihre Reservierung erst **nach** der Zustellung freigibt (`releaseAfterDelivery`)
    /// oder schon vorher. Rot: `isCurrent` gegen die allgemeine Epoche (`beginScan`/`mayCommit`) statt gegen die Fenster-Epoche prüfen.
    @Test(arguments: [true, false])
    func einNachgelieferterAbschlussUeberlebtDieFreigabeDerReservierung(releaseAfterDelivery: Bool) async throws {
        let (container, sourceID) = try store()
        let started = TestSignal()
        let seen = SignalList()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in
            onStamped()
            await started.open()
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        })
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        let reservation = try #require(ImportActivityRegistry.shared.reserve(sourceID: sourceID, owner: UUID()))
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await started.wait()
        await coordinator.beginImport(sourceID: sourceID)
        if !releaseAfterDelivery { ImportActivityRegistry.shared.release(reservation) }
        await coordinator.endImport(sourceID: sourceID)
        #expect(seen.values.map(\.sourceID) == [sourceID], "nach dem Fenster einmal")
        if releaseAfterDelivery { ImportActivityRegistry.shared.release(reservation) }
        #expect(seen.values.first?.isCurrent == true, "die Reservierung der App ist kein Importfenster")
        await coordinator.cancelInFlightWork()
    }

    /// Eine Reservierung zwischen Zustellung und Wirkung, aus der kein Importfenster wird, verwirft den Abschluss nicht; ein tatsächliches
    /// Fenster dazwischen verwirft ihn weiter. Rot: dieselbe Änderung wie oben.
    @Test func eineReservierungOhneFensterVerwirftDenAbschlussNichtEinFensterSchon() async throws {
        let (container, sourceID) = try store()
        let seen = SignalList()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { _, _, onStamped in onStamped() })
        await coordinator.observeTitleKeyStamps { seen.add($0) }
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        await waitUntil("ein Signal liegt vor") { seen.values.count == 1 }
        let signal = try #require(seen.values.first)
        let reservation = try #require(ImportActivityRegistry.shared.reserve(sourceID: sourceID, owner: UUID()))
        #expect(signal.isCurrent, "reserviert, nie geöffnet")
        ImportActivityRegistry.shared.release(reservation)
        #expect(signal.isCurrent, "freigegeben ohne Fenster")
        ImportActivityRegistry.shared.begin(sourceID: sourceID)
        ImportActivityRegistry.shared.end(sourceID: sourceID)
        #expect(!signal.isCurrent, "ein tatsächliches Fenster dazwischen")
        await coordinator.cancelInFlightWork()
    }

    /// Reset während eines Imports: Der Abschluss verfällt, auch nach `endImport` und Freigabe der Reservierung. Rot: `removeAll` oder den
    /// Sperr-Guard entfernen.
    @Test func einResetWaehrendEinesImportsLiefertNichts() async throws {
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
            await coordinator.beginImport(sourceID: sourceID)
            quiesce.engage()
            await coordinator.cancelInFlightWork()
            await coordinator.endImport(sourceID: sourceID)
            quiesce.release()
        }
        #expect(seen.values.isEmpty, "weder unter dem Reset noch nach dem Import")
    }

    /// Überholter Import (zwei Fenster derselben Quelle überlappen): Das erste Ende stellt nichts zu, erst das letzte, einmal und gültig.
    /// Rot: den Import-Guard in `announceTitleKeys` entfernen.
    @Test func einUeberlappenderImportLiefertErstNachDemLetztenFenster() async throws {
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
        await coordinator.beginImport(sourceID: sourceID)
        await coordinator.endImport(sourceID: sourceID)
        #expect(seen.values.isEmpty, "das zweite Fenster läuft noch")
        await coordinator.endImport(sourceID: sourceID)
        #expect(seen.values.map(\.sourceID) == [sourceID])
        #expect(seen.values.first?.isCurrent == true)
        await coordinator.cancelInFlightWork()
    }

    private final class SignalList: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [TitleKeyStampSignal] = []
        var values: [TitleKeyStampSignal] { lock.withLock { list } }
        func add(_ signal: TitleKeyStampSignal) { lock.withLock { list.append(signal) } }
    }
}
