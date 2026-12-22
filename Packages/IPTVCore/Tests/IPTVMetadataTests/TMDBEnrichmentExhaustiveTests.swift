import Foundation
import Testing
@testable import IPTVMetadata

/// Volllauf zu `TMDBEnrichmentCombinatorialTests` (Plan „Paket-Tests kürzen“, PR 3): führt **jeden** der
/// 7.344 Fälle echt aus und vergleicht ihn mit dem echten Lauf seiner Klasse — Anfrageprotokoll, Ergebnis
/// der Fassade, gespeicherter Stand, Rückrufe und Zeilenstand, ohne absolute Zeiten (K3). Belegt die
/// Voraussetzung des Klassen-Treibers: Der Durchlauf hängt bei gleicher Basis nur von den gelesenen Antworten ab.
///
/// Läuft ab Werk **nicht** mit (das Testskript schließt sie aus), sondern nur, wenn
/// `TEST_ONLY` die Suite ausdrücklich nennt, und in der CI automatisch bei Änderungen an der
/// TMDB-Suchlogik oder den Kombinatorik-Tests.
@Suite struct TMDBEnrichmentExhaustiveTests {
    private typealias Enrichment = TMDBEnrichmentCombinatorialTests

    @Test func everyCaseMatchesItsClass() async throws {
        let partialData = try tmdbFixture("tmdb2-movie-partial")
        let fullData = try tmdbFixture("tmdb2-movie-full")
        let enrichment = Enrichment()

        let (coverage, mismatches) = try await TMDBClassDriver.verifyEveryCase(
            Enrichment.cases, basis: \.basis, answers: \.answers, describe: \.description
        ) { c, reads in
            try await enrichment.run(c, reads: reads, partialData: partialData, fullData: fullData).observation
        }

        // Dieselbe Klassenzahl wie im Treiber: Sonst liefe dort eine andere Einteilung als hier geprüft.
        #expect(coverage == Enrichment.expectedCoverage, "Volllauf: \(coverage)")
        let report = "\(mismatches.count) Abweichungen (erste 20)\n" + mismatches.prefix(20).joined(separator: "\n")
        #expect(mismatches.isEmpty, Comment(rawValue: report))
    }
}
