import Testing
@testable import IPTVPresentation

@Suite("ImportStageGrid — festes Stufenraster des Imports")
struct ImportStageGridTests {
    typealias Grid = ImportStageGrid

    @Test("Ohne Meldungen stehen alle Stufen der Quellenart wartend da", arguments: [
        (Grid.Layout.xtream, [Grid.Stage.channels, .movies, .series, .guide]),
        (Grid.Layout.m3u, [Grid.Stage.channels, .guide]),
        (Grid.Layout.reportedOnly, [Grid.Stage]())
    ])
    func allStagesPendingAtStart(layout: Grid.Layout, expected: [Grid.Stage]) {
        let rows = Grid.rows(layout: layout, reported: [:], guideSkip: .pending)
        #expect(rows.map(\.stage) == expected)
        #expect(rows.allSatisfy { $0.status == .pending })
    }

    @Test("Reihenfolge bleibt fest, egal in welcher Reihenfolge gemeldet wird")
    func orderIsFixed() {
        // Xtream meldet den Programmführer zuerst.
        let rows = Grid.rows(
            layout: .xtream,
            reported: [.guide: .running(count: nil), .channels: .done(count: 10)],
            guideSkip: .otherReason
        )
        #expect(rows.map(\.stage) == [.channels, .movies, .series, .guide])
        #expect(rows.map(\.status) == [.done(count: 10), .pending, .pending, .running(count: nil)])
    }

    @Test("Unbekannte Quellenart zeigt nur gemeldete Stufen, sortiert")
    func reportedOnlyKeepsReportedStages() {
        let rows = Grid.rows(
            layout: .reportedOnly,
            reported: [.guide: .running(count: nil), .channels: .running(count: 5)],
            guideSkip: .pending
        )
        #expect(rows.map(\.stage) == [.channels, .guide])
    }

    @Test("Eine Meldung außerhalb der Quellenart wird angehängt statt verschwiegen")
    func unexpectedStageIsAppended() {
        let rows = Grid.rows(layout: .m3u, reported: [.movies: .done(count: 3)], guideSkip: .pending)
        #expect(rows.map(\.stage) == [.channels, .guide, .movies])
        #expect(rows.last?.status == .done(count: 3))
    }

    @Test("Übersprungener Programmführer je Wissensstand", arguments: [
        (Grid.GuideSkipKnowledge.pending, Grid.Status.checking),
        (Grid.GuideSkipKnowledge.noAddress, Grid.Status.notApplicable),
        (Grid.GuideSkipKnowledge.otherReason, Grid.Status.skipped)
    ])
    func guideSkipMapping(knowledge: Grid.GuideSkipKnowledge, expected: Grid.Status) {
        let rows = Grid.rows(layout: .m3u, reported: [.guide: .skipped], guideSkip: knowledge)
        #expect(rows.first { $0.stage == .guide }?.status == expected)
    }

    @Test("Ein Teilfehler einer Katalogstufe bleibt immer „übersprungen“", arguments: [
        Grid.GuideSkipKnowledge.pending, .noAddress, .otherReason
    ])
    func catalogSkipIsNeverNotApplicable(knowledge: Grid.GuideSkipKnowledge) {
        let rows = Grid.rows(layout: .xtream, reported: [.movies: .skipped], guideSkip: knowledge)
        #expect(rows.first { $0.stage == .movies }?.status == .skipped)
    }

    @Test("Wissensstand zum Programmführer aus Quellenart, Ergebnis und Laufzustand", arguments: [
        // Xtream: jeder übersprungene Programmführer ist ein Teilfehler.
        (Grid.Layout.xtream, Bool?.none, true, Grid.GuideSkipKnowledge.otherReason),
        (Grid.Layout.xtream, Bool?.some(true), false, Grid.GuideSkipKnowledge.otherReason),
        // M3U: Ergebnis entscheidet, vorher „wird geprüft“, ohne Ergebnis nach dem Lauf übersprungen.
        (Grid.Layout.m3u, Bool?.none, true, Grid.GuideSkipKnowledge.pending),
        (Grid.Layout.m3u, Bool?.some(true), false, Grid.GuideSkipKnowledge.noAddress),
        (Grid.Layout.m3u, Bool?.some(false), false, Grid.GuideSkipKnowledge.otherReason),
        (Grid.Layout.m3u, Bool?.none, false, Grid.GuideSkipKnowledge.otherReason),
        (Grid.Layout.reportedOnly, Bool?.none, true, Grid.GuideSkipKnowledge.pending)
    ])
    func guideSkipKnowledge(
        layout: Grid.Layout, summaryNoAddress: Bool?, isRunning: Bool, expected: Grid.GuideSkipKnowledge
    ) {
        #expect(
            Grid.guideSkipKnowledge(layout: layout, summaryNoAddress: summaryNoAddress, isRunning: isRunning)
                == expected
        )
    }

    @Test("Während des Laufs bleiben Zwischenstände stehen")
    func runningKeepsIntermediateStates() {
        let rows = Grid.rows(
            layout: .xtream,
            reported: [.channels: .done(count: 4), .movies: .running(count: 7)],
            guideSkip: .otherReason,
            run: .running
        )
        #expect(rows.map(\.status) == [.done(count: 4), .running(count: 7), .pending, .pending])
    }

    /// Fehlerklasse „Zwischenzustand nach dem Lauf“: Jeder Weg, auf dem eine Stufe nach dem Ende
    /// noch wartend, laufend oder „wird geprüft“ anzeigen könnte, bekommt hier einen Endstand.
    @Test("Nach dem Lauf steht jede Stufe in einem Endstand", arguments: [
        (Grid.RunState.failed, Grid.Reported?.none, Grid.Status.notReached),
        (Grid.RunState.succeeded, Grid.Reported?.none, Grid.Status.notReached),
        (Grid.RunState.failed, Grid.Reported?.some(.running(count: 7)), Grid.Status.interrupted),
        (Grid.RunState.failed, Grid.Reported?.some(.running(count: nil)), Grid.Status.interrupted),
        (Grid.RunState.succeeded, Grid.Reported?.some(.running(count: 7)), Grid.Status.done(count: 7)),
        (Grid.RunState.succeeded, Grid.Reported?.some(.running(count: nil)), Grid.Status.done(count: nil)),
        (Grid.RunState.failed, Grid.Reported?.some(.done(count: 3)), Grid.Status.done(count: 3)),
        (Grid.RunState.failed, Grid.Reported?.some(.skipped), Grid.Status.skipped)
    ])
    func settledAfterRun(run: Grid.RunState, reported: Grid.Reported?, expected: Grid.Status) {
        var map: [Grid.Stage: Grid.Reported] = [:]
        if let reported { map[.movies] = reported }
        let rows = Grid.rows(layout: .xtream, reported: map, guideSkip: .otherReason, run: run)
        #expect(rows.first { $0.stage == .movies }?.status == expected)
    }

    @Test("Kein Endstand ist ein Zwischenzustand", arguments: [Grid.RunState.succeeded, .failed])
    func noIntermediateStatusAfterRun(run: Grid.RunState) {
        let everyReport: [Grid.Reported?] = [nil, .running(count: nil), .running(count: 2), .done(count: 1), .skipped]
        for movies in everyReport {
            for guide in everyReport {
                var map: [Grid.Stage: Grid.Reported] = [:]
                if let movies { map[.movies] = movies }
                if let guide { map[.guide] = guide }
                for knowledge in [Grid.GuideSkipKnowledge.pending, .noAddress, .otherReason] {
                    let rows = Grid.rows(layout: .xtream, reported: map, guideSkip: knowledge, run: run)
                    for row in rows {
                        switch row.status {
                        case .pending, .running, .checking:
                            Issue.record("Zwischenzustand \(row.status) für \(row.stage) nach \(run)")
                        case .done, .skipped, .notApplicable, .notReached, .interrupted:
                            break
                        }
                    }
                }
            }
        }
    }

    @Test("Gesamtzahl zählt nur Katalogstufen, nie Sendungen")
    func catalogCountExcludesGuide() {
        let rows = Grid.rows(
            layout: .xtream,
            reported: [
                .channels: .done(count: 1_450),
                .movies: .running(count: 4_000),
                .series: .skipped,
                .guide: .done(count: 250_000)
            ],
            guideSkip: .otherReason
        )
        #expect(Grid.catalogCount(rows) == 5_450)
    }

    @Test("Gesamtzahl ist nil, solange kein Titel gemeldet wurde")
    func catalogCountNilWithoutTitles() {
        let empty = Grid.rows(layout: .m3u, reported: [:], guideSkip: .pending)
        #expect(Grid.catalogCount(empty) == nil)
        let onlyGuide = Grid.rows(layout: .m3u, reported: [.guide: .done(count: 900)], guideSkip: .pending)
        #expect(Grid.catalogCount(onlyGuide) == nil)
        let runningWithoutCount = Grid.rows(
            layout: .m3u, reported: [.channels: .running(count: nil)], guideSkip: .pending
        )
        #expect(Grid.catalogCount(runningWithoutCount) == nil)
    }

    @Test("Spaltenwahl hängt nur an der breitesten Kapsel und der verfügbaren Breite", arguments: [
        (150.0, 342.0, 8.0, 2, 2),   // 2 × 150 + 8 = 308 passt
        (168.0, 342.0, 8.0, 2, 1),   // 2 × 168 + 8 = 344 passt nicht
        (167.0, 342.0, 8.0, 2, 2),   // genau an der Grenze: 342
        (400.0, 342.0, 8.0, 1, 1),
        (10.0, 342.0, 8.0, 0, 1)
    ])
    func fittingColumns(widest: Double, available: Double, spacing: Double, wanted: Int, expected: Int) {
        #expect(Grid.fittingColumns(widest: widest, available: available, spacing: spacing, wanted: wanted) == expected)
    }

    @Test("Spaltenzahl: eine Stufe einspaltig, sonst zwei Spalten", arguments: [
        (0, 1), (1, 1), (2, 2), (3, 2), (4, 2)
    ])
    func columnCount(rows: Int, expected: Int) {
        #expect(Grid.columnCount(for: rows) == expected)
    }
}
