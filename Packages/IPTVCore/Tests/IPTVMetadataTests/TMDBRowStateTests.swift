import Foundation
import Testing
import IPTVModels
@testable import IPTVMetadata

/// Der Zeilenvergleich der Volllauf-Suiten (`TMDBRowState`) ist typisiert: Die drei Fälle, in denen
/// der frühere Textvergleich verschiedene Zeilen gleichsetzte, sind jetzt verschieden; verschiedene absolute
/// Zeiten mit demselben relativen Zustand bleiben gleich.
@Suite struct TMDBRowStateTests {
    private static let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func row(
        plotDeu: String? = "Plot", plotEng: String? = "Plot", richPayload: Data? = nil, fetchedAt: Date = base
    ) -> CachedTMDBTitle {
        let row = CachedTMDBTitle(tmdbID: 603, mediaTypeRawValue: "movie", fetchedAt: fetchedAt)
        row.plotDeu = plotDeu
        row.plotEng = plotEng
        row.richPayload = richPayload
        return row
    }

    /// Zustand einer Zeile, die seit dem Stand vor dem Lauf unverändert ist.
    private func unchanged(_ row: CachedTMDBTitle) -> TMDBRowState {
        let snapshot = TMDBRowSnapshot(row)
        return TMDBRowState(snapshot, before: snapshot)
    }

    @Test func missingValueDiffersFromPlaceholderText() {
        #expect(unchanged(row(plotDeu: nil)) != unchanged(row(plotDeu: "-")))
    }

    @Test func separatorInsideAValueDoesNotShiftColumns() {
        #expect(unchanged(row(plotDeu: "a|b", plotEng: "c")) != unchanged(row(plotDeu: "a", plotEng: "b|c")))
    }

    @Test func unreadablePayloadsOfEqualLengthDiffer() {
        let first = Data("kein JSON A".utf8)
        let second = Data("kein JSON B".utf8)
        #expect(first.count == second.count)
        #expect(unchanged(row(richPayload: first)) != unchanged(row(richPayload: second)))
    }

    @Test func absoluteTimesOnlyCountRelativeToBefore() {
        let early = unchanged(row(fetchedAt: Self.base))
        let late = unchanged(row(fetchedAt: Self.base.addingTimeInterval(3_600)))
        #expect(early == late)
        // Neu geschrieben gegenüber vorher ist dagegen ein anderer Zustand.
        let rewritten = TMDBRowState(
            TMDBRowSnapshot(row(fetchedAt: Self.base.addingTimeInterval(1))), before: TMDBRowSnapshot(row())
        )
        #expect(rewritten != early)
    }
}
