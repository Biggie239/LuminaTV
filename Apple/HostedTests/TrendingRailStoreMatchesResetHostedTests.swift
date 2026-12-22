import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-826** — der gespeicherte Beliebt-Abgleich unter Nebenläufigkeit: eine Liste, die sich mitten
/// im Scan erneuert, Nachpflege, App-Reset und gelöschte Quelle.
@Suite @MainActor struct TrendingRailStoreMatchesResetHostedTests {
    private typealias Fixture = TrendingRailHostedFixture

    // MARK: - Nebenläufigkeit

    @Test func aListThatChangesDuringTheScanIsMemoizedUnderTheOldKeyButNeverWritten() async throws {
        let scans = Fixture.Zaehler()
        let gate = Fixture.ScanGate()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer, gate: gate))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let alte = Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-5 * 24 * 3600))
        try await aufbau.fileStore.write(alte)
        _ = await aufbau.store.cachedList()

        let warm = Task {
            await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        }
        await gate.waitUntilHeld()
        // Mitten im Scan erneuert sich die Wochenliste.
        aufbau.store.refreshIfNeeded()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)
        #expect(aufbau.store.cachedSnapshot?.fetchedAt != alte.fetchedAt, "Voraussetzung: neue Liste")
        gate.open()
        await warm.value

        #expect(aufbau.store.memoizedMatches(
            in: alte, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ) != nil)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) == nil, "keine Datei gegen die alte Liste")
    }

    @Test func aPendingSeriesRepairKeepsTheMemoButNeverTouchesTheFile() async throws {
        let scans = Fixture.Zaehler()
        let dateiLesungen = Fixture.Zaehler()
        var seams = Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer)
        seams.readStored = { store, sourceID in
            dateiLesungen.erhoehen()
            return await store.stored(sourceID: sourceID)
        }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container, nachpflegeFertig: false)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(aufbau.store.revision == 1)
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        )?.count == 1, "in der Sitzung gilt das Ergebnis")
        #expect(dateiLesungen.stand == 0, "Datei nicht gelesen")
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) == nil, "Datei nicht geschrieben")
    }

    // MARK: - Reset und gelöschte Quelle

    @Test func anAppResetDuringTheScanDiscardsTheResultAndRefusesTheWrite() async throws {
        let scans = Fixture.Zaehler()
        let gate = Fixture.ScanGate()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer, gate: gate))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()

        let warm = Task {
            await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        }
        await gate.waitUntilHeld()
        await aufbau.store.cancelInFlightWork()
        gate.open()
        await warm.value

        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
        ) == nil)
        #expect(!FileManager.default.fileExists(atPath: aufbau.matchStore.directoryURL.path), "kein Ordner, keine Datei")
    }

    @Test func aTicketFromBeforeTheResetIsRefusedByTheFileStore() async throws {
        let aufbau = try Fixture.aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let ticket = await aufbau.matchStore.currentTicket()

        await aufbau.store.cancelInFlightWork()

        await #expect(throws: TrendingMatchTicketRevoked.self) {
            try await aufbau.matchStore.write(
                record: TrendingMatchRecord(movies: [], series: []),
                key: TrendingMatchKey(
                    sourceID: UUID(), vodGeneration: nil, seriesGeneration: nil,
                    seriesDerivationVersion: 0, listFetchedAt: Date(timeIntervalSince1970: 0)
                ),
                ticket: ticket
            )
        }
    }

    @Test func reconcileClearsADeadSourceAndLeavesALivingOneAlone() async throws {
        let scans = Fixture.Zaehler()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let lebt = try Fixture.seed(aufbau.container)
        let tot = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()
        await aufbau.store.warmResolutions(sourceID: lebt.sourceID, catalogGeneration: 0)
        await aufbau.store.warmResolutions(sourceID: tot.sourceID, catalogGeneration: 0)
        #expect(await aufbau.matchStore.sourceIDsOnDisk() == [lebt.sourceID, tot.sourceID])

        // Löschen wie jeder Löschweg: über die `Source`-Tabelle, sonst nichts.
        let context = aufbau.container.mainContext
        let toteID = tot.sourceID
        for source in try context.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == toteID })) {
            context.delete(source)
        }
        try context.save()
        let epochVorher = aufbau.store.epoch
        let ticketVorher = await aufbau.matchStore.currentTicket()

        await aufbau.store.reconcile()

        #expect(await aufbau.matchStore.sourceIDsOnDisk() == [lebt.sourceID])
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: tot.sourceID, catalogGeneration: 0
        ) == nil)
        #expect(aufbau.store.memoizedMatches(
            in: liste, mediaType: .movie, sourceID: lebt.sourceID, catalogGeneration: 0
        ) != nil)
        #expect(aufbau.store.epoch == epochVorher + 1, "Tote gefunden: Epoche hoch")
        let ticketNachher = await aufbau.matchStore.currentTicket()
        #expect(ticketNachher != ticketVorher, "Tickets entwertet")
    }

    @Test func reconcileDoesNothingWhenTheLiveSourcesCannotBeRead() async throws {
        let scans = Fixture.Zaehler()
        let aufbau = try Fixture.aufbau(seams: Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer))
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        _ = await aufbau.store.cachedList()
        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        let epochVorher = aufbau.store.epoch

        await aufbau.store.reconcile { _ in throw CancellationError() }

        #expect(aufbau.store.epoch == epochVorher)
        #expect(await aufbau.matchStore.sourceIDsOnDisk() == [katalog.sourceID])
    }

    // MARK: - Lese-Tor nach dem Warten

    /// Das Lese-Tor fällt, während `resolution` auf den laufenden Abgleich wartet: Nach
    /// der Freigabe gibt es `.miss`, kein Memo, keine `revision`, keine Datei.
    @Test func closingTheReadGateWhileResolutionWaitsYieldsAMissAndPublishesNothing() async throws {
        let scans = Fixture.Zaehler()
        let gate = Fixture.ScanGate()
        let offen = Fixture.Flag(true)
        var seams = Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer, gate: gate)
        seams.isReadAllowed = { offen.value }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        try await aufbau.fileStore.write(Fixture.gueltigeListe())
        _ = await aufbau.store.cachedList()

        let call = Task {
            await aufbau.store.resolution(
                id: 1, mediaType: .movie, sourceID: katalog.sourceID, catalogGeneration: 0
            )
        }
        await gate.waitUntilHeld()
        offen.value = false
        gate.open()

        #expect(await call.value == .miss)
        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.memo.isEmpty)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) == nil)
    }

    /// Das Lese-Tor fällt zwischen Dateilesung und Katalog-Lesung des Wiederherstellungswegs
    /// (zu): Es folgt weder Katalog-Zugriff noch Scan noch Veröffentlichung.
    @Test func closingTheReadGateBetweenFileAndCatalogReadStopsTheRestore() async throws {
        let scans = Fixture.Zaehler()
        let offen = Fixture.Flag(true)
        var seams = Fixture.zaehlenderScan(scans, ergebnis: Fixture.Matches())
        seams.isReadAllowed = { offen.value }
        seams.readStored = { store, sourceID in
            let file = await store.stored(sourceID: sourceID)
            offen.value = false
            return file
        }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        let liste = Fixture.gueltigeListe()
        try await aufbau.fileStore.write(liste)
        try await Fixture.writeFile(aufbau, key: Fixture.key(katalog, liste: liste))
        _ = await aufbau.store.cachedList()

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(scans.stand == 0)
        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.memo.isEmpty)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) != nil, "Datei bleibt erhalten")
    }

    // MARK: - Lese-Tor in der Vorbereitung

    /// Das Lese-Tor fällt, während die Film-Lesung des dauerhaften Stands wartet: Die Serien-Lesung
    /// startet nicht mehr, es gibt weder Scan noch Memo noch `revision` noch Datei.
    @Test func closingTheReadGateDuringTheFilmReadSkipsTheSeriesReadAndEverythingAfter() async throws {
        let scans = Fixture.Zaehler()
        let serienLesungen = Fixture.Zaehler()
        let gate = Fixture.ScanGate()
        let offen = Fixture.Flag(true)
        var seams = Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer)
        seams.isReadAllowed = { offen.value }
        seams.readDurableState = { container, sourceID, kind in
            if kind == .series { serienLesungen.erhoehen() } else { await gate.hold() }
            return try await CatalogDurableStateReader.read(modelContainer: container, sourceID: sourceID, kind: kind)
        }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        try await aufbau.fileStore.write(Fixture.gueltigeListe())
        _ = await aufbau.store.cachedList()

        let warm = Task {
            await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)
        }
        await gate.waitUntilHeld()
        offen.value = false
        gate.open()
        await warm.value

        #expect(serienLesungen.stand == 0)
        #expect(scans.stand == 0)
        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.memo.isEmpty)
        #expect(await aufbau.matchStore.stored(sourceID: katalog.sourceID) == nil)
    }

    /// Das Tor fällt im Fenster des Ticket-Hops (zwischen der ersten Prüfung und der Katalog-Lesung):
    /// Es folgt keine einzige Katalog-Lesung. Die Tor-Antworten sind deterministisch gezählt: die
    /// Sperre in `warmResolutions`, die erste Prüfung im Abgleich, danach zu.
    @Test func theGateClosingInTheTicketWindowStartsNoCatalogRead() async throws {
        let scans = Fixture.Zaehler()
        let lesungen = Fixture.Zaehler()
        let fragen = Fixture.Zaehler()
        let zaehlen = Fixture.Flag(false)
        var seams = Fixture.zaehlenderScan(scans, ergebnis: Fixture.treffer)
        seams.isReadAllowed = {
            guard zaehlen.value else { return true }
            fragen.erhoehen()
            return fragen.stand <= 2
        }
        seams.readDurableState = { container, sourceID, kind in
            lesungen.erhoehen()
            return try await CatalogDurableStateReader.read(modelContainer: container, sourceID: sourceID, kind: kind)
        }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let katalog = try Fixture.seed(aufbau.container)
        try await aufbau.fileStore.write(Fixture.gueltigeListe())
        _ = await aufbau.store.cachedList()
        zaehlen.value = true

        await aufbau.store.warmResolutions(sourceID: katalog.sourceID, catalogGeneration: 0)

        #expect(fragen.stand >= 3, "Voraussetzung: auch die Prüfung nach dem Ticket-Hop fragte")
        #expect(lesungen.stand == 0)
        #expect(scans.stand == 0)
        #expect(aufbau.store.revision == 0)
    }
}
