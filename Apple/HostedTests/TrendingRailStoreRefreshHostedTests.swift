import Foundation
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// **B-827 / B-828 (B-902 PR 6: TMDB-Wochenliste)** — der Wochenlisten-Abruf des `TrendingRailStore`: übersteht er keinen App-Reset
/// (B-827), und holt er bei fehlender Liste trotz „heute erfolgreich" nach der Pause nach (B-828).
@Suite @MainActor struct TrendingRailStoreRefreshHostedTests {
    private typealias Fixture = TrendingRailHostedFixture

    private func listenDatei(_ aufbau: Fixture.Aufbau) -> URL {
        aufbau.directory.appending(path: TrendingListFileStore.fileName)
    }

    // MARK: - Unvollständiger Lauf

    /// Der echte Refresh-Pfad (`runRefresh`) mit vorbefülltem Speicher: Meldet TMDB zwei Filmseiten und liefert
    /// Seite 2 leer, ist der Lauf unvollständig — die vorhandene Datei und die angezeigte Liste bleiben, es wird
    /// nichts veröffentlicht, und der Fehlschlag steht im Stempel.
    @Test func anIncompleteRunKeepsTheStoredFileAndPublishesNothing() async throws {
        let suite = try Fixture.freshDefaults()
        let aufbau = try Fixture.aufbau(defaults: suite, unvollstaendig: true)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let vorhanden = Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(vorhanden)
        let dateiVorher = try Data(contentsOf: listenDatei(aufbau))

        aufbau.store.refreshIfNeeded()
        while aufbau.anfragen.stand < 2 || aufbau.store.refreshTask != nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(aufbau.anfragen.stand == 2, "Filmseite 1 und die leere Seite 2; die Serien kommen nicht mehr")
        #expect(aufbau.store.revision == 0, "nichts veröffentlicht")
        #expect(try Data(contentsOf: listenDatei(aufbau)) == dateiVorher, "die Datei ist unverändert")
        #expect(await aufbau.store.cachedList() == vorhanden, "die vorhandene Liste bleibt sichtbar")
        let stempel = try #require(Fixture.makeDefaults(suiteName: suite).dictionary(forKey: TMDBTrendingListLoader.attemptStampKey))
        #expect(stempel["ok"] as? Bool == false, "Fehlschlag verbucht: Pause von sechs Stunden")
    }

    // MARK: - B-827 Reset während des Abrufs

    @Test func anEpochBumpDuringTheFetchWritesNothingAndPublishesNothing() async throws {
        let gate = Fixture.ScanGate()
        var seams = Fixture.Seams()
        seams.abrufGate = gate
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        aufbau.store.refreshIfNeeded()
        await gate.waitUntilHeld()
        await aufbau.store.cancelInFlightWork()
        gate.open()
        try await Task.sleep(for: .milliseconds(300))

        #expect(!FileManager.default.fileExists(atPath: listenDatei(aufbau).path), "keine Datei")
        #expect(!FileManager.default.fileExists(atPath: aufbau.directory.path), "kein Ordner")
        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.cachedSnapshot == nil)
    }

    @Test func aClosedResetGateDuringTheFetchWritesNothingAndPublishesNothing() async throws {
        let gate = Fixture.ScanGate()
        var seams = Fixture.Seams()
        seams.abrufGate = gate
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let sperre = ActivityQuiesce()

        await ActivityQuiesce.$current.withValue(sperre) {
            aufbau.store.refreshIfNeeded()
            await gate.waitUntilHeld()
            // Der Reset beginnt erst, nachdem der Abruf läuft.
            sperre.engage()
            gate.open()
            try? await Task.sleep(for: .milliseconds(300))
        }

        #expect(!FileManager.default.fileExists(atPath: listenDatei(aufbau).path), "keine Datei")
        #expect(aufbau.store.revision == 0)
        #expect(aufbau.store.cachedSnapshot == nil)
    }

    @Test func closingTheReadGateDuringTheFetchWritesNothingAndPublishesNothing() async throws {
        let gate = Fixture.ScanGate()
        let offen = Fixture.Flag(true)
        var seams = Fixture.Seams()
        seams.abrufGate = gate
        seams.isReadAllowed = { offen.value }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        aufbau.store.refreshIfNeeded()
        await gate.waitUntilHeld()
        offen.value = false
        gate.open()
        try await Task.sleep(for: .milliseconds(300))

        #expect(!FileManager.default.fileExists(atPath: listenDatei(aufbau).path), "keine Datei")
        #expect(aufbau.store.revision == 0)
    }

    @Test func withoutAResetTheSameHeldFetchWritesTheFileAndPublishes() async throws {
        let gate = Fixture.ScanGate()
        var seams = Fixture.Seams()
        seams.abrufGate = gate
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        aufbau.store.refreshIfNeeded()
        await gate.waitUntilHeld()
        gate.open()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)

        #expect(FileManager.default.fileExists(atPath: listenDatei(aufbau).path), "Datei geschrieben")
        #expect(aufbau.store.revision == 1)
        #expect(aufbau.store.cachedSnapshot != nil)
    }

    /// Der Reset bricht auch den Lader-Lauf ab: Der alte Lauf startet nach dem
    /// Freigeben der ersten Anfrage keine weitere und schreibt keinen Erfolgsstempel; ein neuer
    /// Abruf bekommt einen eigenen Lauf (Transportzähler).
    @Test func cancellingInFlightWorkStopsTheOldRunAndAllowsANewOne() async throws {
        let suite = try Fixture.freshDefaults()
        let gate = Fixture.ScanGate()
        let basis = Date()
        let spaeter = Fixture.Flag(false)
        var seams = Fixture.Seams()
        seams.abrufGate = gate
        seams.now = { basis.addingTimeInterval(spaeter.value ? 7 * 3600 : 0) }
        let aufbau = try Fixture.aufbau(defaults: suite, seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        aufbau.store.refreshIfNeeded()
        await gate.waitUntilHeld()
        #expect(aufbau.store.refreshTask != nil)
        await aufbau.store.cancelInFlightWork()
        #expect(aufbau.store.refreshTask == nil, "der Reset bricht den laufenden Abruf ab")
        gate.open()
        try await Task.sleep(for: .milliseconds(300))

        #expect(aufbau.anfragen.stand == 1, "der alte Lauf startet keine weitere Anfrage")
        let stempel = Fixture.makeDefaults(suiteName: suite)
            .dictionary(forKey: TMDBTrendingListLoader.attemptStampKey)
        #expect(stempel?["ok"] as? Bool == false, "kein Erfolgsstempel des alten Laufs")
        #expect(aufbau.store.revision == 0)

        // Budget wieder fällig (+7 h): ein eigener, neuer Lauf mit zwei Anfragen.
        spaeter.value = true
        aufbau.store.refreshIfNeeded()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)
        #expect(aufbau.anfragen.stand == 3, "neuer Lauf: zwei weitere Anfragen")
        #expect(aufbau.store.revision == 1)
    }

    /// `reconcile` zählt die Epoche hoch, ohne den Abruf-Platz freizugeben: Der
    /// Platz gehört dem eigenen Lauf, danach ist ein weiterer Abruf möglich.
    @Test func aReconcileDuringTheFetchDropsTheResultButDoesNotBlockTheNextFetch() async throws {
        let gate = Fixture.ScanGate()
        var seams = Fixture.Seams()
        seams.abrufGate = gate
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let tot = UUID()
        try await aufbau.matchStore.write(
            record: TrendingMatchRecord(movies: [], series: []),
            key: TrendingMatchKey(
                sourceID: tot, vodGeneration: nil, seriesGeneration: nil,
                seriesDerivationVersion: 0, listFetchedAt: Date(timeIntervalSince1970: 0)
            ),
            ticket: await aufbau.matchStore.currentTicket()
        )

        aufbau.store.refreshIfNeeded()
        await gate.waitUntilHeld()
        let epochVorher = aufbau.store.epoch
        await aufbau.store.reconcile(readLiveSources: { _ in [] })
        #expect(aufbau.store.epoch == epochVorher + 1, "Voraussetzung: tote Quelle gefunden")
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        #expect(aufbau.store.revision == 0, "Ergebnis des entwerteten Abrufs verworfen")
        #expect(aufbau.store.refreshTask == nil, "der Platz ist frei")

        // Erfolg heute, aber keine Liste: Wiederherstellungslauf, also ein weiterer Abruf samt Veröffentlichung.
        aufbau.store.refreshIfNeeded()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)
        #expect(aufbau.store.revision == 1)
        #expect(aufbau.anfragen.stand == 4)
    }

    // MARK: - B-828 Erfolg heute, aber keine Liste

    /// Stempel „heute erfolgreich", Datei weg (vom System geleerter Zwischenspeicher): sofort genau ein
    /// Lauf (zwei Aufrufe). Ein zweiter `refreshIfDue` ohne Datei bleibt ohne Netz, denn der
    /// Wiederherstellungslauf ist ein Erfolg und gilt je Tag einmal.
    @Test func aSuccessStampWithoutAListRecoversOnceImmediatelyThenWaitsForThePause() async throws {
        let suite = try Fixture.freshDefaults()
        let start = try #require(Calendar.current.date(
            from: DateComponents(year: 2026, month: 10, day: 14, hour: 6)
        ))
        Fixture.makeDefaults(suiteName: suite).set(
            ["at": start, "ok": true] as [String: Any], forKey: TMDBTrendingListLoader.attemptStampKey
        )
        var seams = Fixture.Seams()
        seams.now = { start.addingTimeInterval(3600) }
        let aufbau = try Fixture.aufbau(defaults: suite, seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }

        await aufbau.store.refreshIfDue()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)
        #expect(aufbau.anfragen.stand == 2, "sofort genau ein Lauf")
        #expect(aufbau.store.revision == 1)

        // Datei wieder weg (und Speicherstand verworfen): der zweite Aufruf erreicht den Transport nicht.
        try FileManager.default.removeItem(at: aufbau.directory)
        let zweiter = try Fixture.aufbau(defaults: suite, seams: seams)
        await zweiter.store.refreshIfDue()
        try await Task.sleep(for: .milliseconds(300))
        #expect(zweiter.anfragen.stand == 0, "Wiederherstellung heute verbraucht: Sperre bis morgen")
    }

    @Test func aSuccessStampWithADisplayableListStaysBlocked() async throws {
        let suite = try Fixture.freshDefaults()
        let start = try #require(Calendar.current.date(
            from: DateComponents(year: 2026, month: 10, day: 14, hour: 6)
        ))
        Fixture.makeDefaults(suiteName: suite).set(
            ["at": start, "ok": true] as [String: Any], forKey: TMDBTrendingListLoader.attemptStampKey
        )
        var seams = Fixture.Seams()
        seams.now = { start.addingTimeInterval(3600) }
        let aufbau = try Fixture.aufbau(defaults: suite, seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        try await aufbau.fileStore.write(Fixture.gueltigeListe(fetchedAt: Date()))

        aufbau.store.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        #expect(aufbau.anfragen.stand == 0, "Liste da: Verhalten wie bisher")
    }
}
