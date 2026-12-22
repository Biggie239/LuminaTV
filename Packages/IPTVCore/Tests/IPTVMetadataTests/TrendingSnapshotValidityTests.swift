import Foundation
import Testing
@testable import IPTVMetadata

/// `TrendingWeekSnapshot.isValid` ist die **einzige** Antwort auf
/// „ist diese Liste noch gültig?". Vorher beantworteten Dateispeicher und der App-seitige
/// Zwischenspeicher im Arbeitsspeicher dieselbe Frage verschieden — letzterer prüfte nur die
/// Sprache, nie das Alter. Eine lange laufende App zeigte deshalb unbegrenzt dieselbe Wochenliste.
/// Diese Tests nageln die Regel an EINER Stelle fest, damit sie nicht wieder auseinanderläuft.
@Suite struct TrendingSnapshotValidityTests {
    private func makeSnapshot(
        fetchedAt: Date, contentLanguage: String = "de-DE"
    ) -> TrendingWeekSnapshot {
        TrendingWeekSnapshot(
            fetchedAt: fetchedAt, contentLanguage: contentLanguage, movies: [], series: []
        )
    }

    @Test func frischerStandIstGueltig() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(-60))

        #expect(snapshot.isValid(for: "de-DE", now: now))
    }

    @Test func knappUnterSiebenTagenIstNochGueltig() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(-6 * 24 * 60 * 60))

        #expect(snapshot.isValid(for: "de-DE", now: now))
    }

    /// Der eigentliche Fund: Genau dieser Fall wurde vom Zwischenspeicher im Arbeitsspeicher
    /// nicht erkannt, weil er ausschließlich die Sprache verglich.
    @Test func abgelaufenerStandIstUngueltig() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(-8 * 24 * 60 * 60))

        #expect(snapshot.isValid(for: "de-DE", now: now) == false)
    }

    @Test func andereSpracheIstUngueltig() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now, contentLanguage: "de-DE")

        #expect(snapshot.isValid(for: "en-US", now: now) == false)
    }

    /// Übernommen aus PR #478 — jetzt an der zentralen Regel statt nur am Dateispeicher:
    /// eine negative Altersdifferenz darf keinen `maxAge`-Vergleich bestehen.
    @Test func zukuenftigerZeitstempelIstUngueltig() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(60 * 60))

        #expect(snapshot.isValid(for: "de-DE", now: now) == false)
    }

    // MARK: - „Darf gezeigt werden" (B-826, E1)

    @Test func achtTageAlteListeIstNichtFrischAberAnzeigbar() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(-8 * 24 * 60 * 60))

        #expect(snapshot.isValid(for: "de-DE", now: now) == false)
        #expect(snapshot.isDisplayable(for: "de-DE", now: now))
    }

    @Test func neunundzwanzigTageAlteListeIstWederFrischNochAnzeigbar() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(-29 * 24 * 60 * 60))

        #expect(snapshot.isValid(for: "de-DE", now: now) == false)
        #expect(snapshot.isDisplayable(for: "de-DE", now: now) == false)
    }

    @Test func zukunftsStempelUndAndereSpracheSindAuchNichtAnzeigbar() {
        let now = Date()

        #expect(makeSnapshot(fetchedAt: now.addingTimeInterval(60 * 60))
            .isDisplayable(for: "de-DE", now: now) == false)
        #expect(makeSnapshot(fetchedAt: now, contentLanguage: "de-DE")
            .isDisplayable(for: "en-US", now: now) == false)
    }

    @Test func frischeListeIstAuchAnzeigbar() {
        let now = Date()
        let snapshot = makeSnapshot(fetchedAt: now.addingTimeInterval(-60))

        #expect(snapshot.isDisplayable(for: "de-DE", now: now))
    }
}
