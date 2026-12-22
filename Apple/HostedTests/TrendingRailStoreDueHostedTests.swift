import Foundation
import Testing
import IPTVMetadata
@testable import IPTVPlayer_iOS

/// **B-826, E1 (B-902 PR 6: TMDB-Wochenliste)** — eine abgelaufene, aber anzeigbare Wochenliste bleibt sichtbar, bis ein neuer Abruf
/// gelingt; die einzige Drossel bleibt der Lader.
@Suite @MainActor struct TrendingRailStoreDueHostedTests {
    private typealias Fixture = TrendingRailHostedFixture

    @Test func aFreshListMakesNoFetchDue() async throws {
        let aufbau = try Fixture.aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        try await aufbau.fileStore.write(Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-24 * 3600)))

        await aufbau.store.refreshIfDue()
        try await Task.sleep(for: .milliseconds(300))

        #expect(aufbau.anfragen.stand == 0, "frische Liste: kein Transportaufruf")
        #expect(aufbau.store.revision == 0)
    }

    /// Acht Tage alte Liste und Netzfehler: ein Lauf, die Liste bleibt sichtbar, der zweite Aufruf
    /// binnen sechs Stunden erreicht den Transport nicht (Stempel des Laders = einzige Bremse).
    @Test func aDueListSurvivesAFailedFetchAndTheStampHoldsTheSecondCall() async throws {
        let aufbau = try Fixture.aufbau(netzFehler: true)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let liste = Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(liste)

        await aufbau.store.refreshIfDue()
        try await Task.sleep(for: .milliseconds(300))
        let nachErstem = aufbau.anfragen.stand
        await aufbau.store.refreshIfDue()
        try await Task.sleep(for: .milliseconds(300))

        #expect(nachErstem == 1, "genau ein Versuch")
        #expect(aufbau.anfragen.stand == nachErstem, "zweiter Aufruf: Stempel, kein Netz")
        #expect(aufbau.store.revision == 0)
        #expect(await aufbau.store.cachedList() == liste, "die abgelaufene Liste bleibt sichtbar")
    }

    @Test func aDueListIsReplacedByASuccessfulFetch() async throws {
        let aufbau = try Fixture.aufbau()
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        try await aufbau.fileStore.write(Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600)))

        await aufbau.store.refreshIfDue()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)

        #expect(aufbau.store.revision == 1)
        let gelesen = await aufbau.fileStore.read(contentLanguage: MetadataContentLanguage.german.rawValue)
        #expect(gelesen?.movies.map(\.id) == [7], "neue Datei geschrieben")
        #expect(await aufbau.store.cachedList() == gelesen)
    }

    /// Bei geschlossenem Lese-Tor liest der Store auch eine fällige Liste nicht und ruft nichts ab; die
    /// Datei bleibt liegen. Die Gegenprobe (offen) belegt, dass derselbe Aufbau sonst abruft.
    @Test func withAClosedGateADueListIsNeitherReadNorFetched() async throws {
        let offen = Fixture.Flag(false)
        var seams = Fixture.Seams()
        seams.isReadAllowed = { offen.value }
        let aufbau = try Fixture.aufbau(seams: seams)
        defer { try? FileManager.default.removeItem(at: aufbau.directory) }
        let liste = Fixture.gueltigeListe(fetchedAt: Date().addingTimeInterval(-8 * 24 * 3600))
        try await aufbau.fileStore.write(liste)

        await aufbau.store.refreshIfDue()
        try await Task.sleep(for: .milliseconds(300))
        #expect(aufbau.anfragen.stand == 0, "zu: kein Transportaufruf")
        #expect(await aufbau.store.cachedList() == nil, "zu: nichts gezeigt")
        #expect(aufbau.store.cachedSnapshot == nil, "zu: nichts gelesen")

        offen.value = true
        await aufbau.store.refreshIfDue()
        try await Fixture.warteAufAbruf(aufbau.store, revision: 0)
        #expect(aufbau.anfragen.stand > 0, "Gegenprobe: offen ruft ab")
    }
}
