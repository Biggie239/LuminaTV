import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Generations-Sichtbarkeit der Suchabfrage (B-612).
///
/// **Eigene Datei statt Anbau an `ChannelGenerationVisibilityTests`:** Der Waisen-Zweig der Suche
/// ist der Prädikat-Zweig mit den meisten Bedingungen im ganzen Paket — Quelle, Art, Generation,
/// fehlender `seriesKey` und eine Oder-Gruppe über zwei Textspalten. Er ist damit die Stelle, an
/// der ein künftiger Anbau als Erstes am Typprüfer scheitert, und verdient eine sichtbare Marke.
@Suite struct SearchGenerationVisibilityTests {
    private struct Fixture {
        let context: ModelContext
        let sourceID: UUID
        let active: UUID
    }

    /// Je Generation eine Waise (ohne `seriesKey`) und eine gruppierte Episode (mit `seriesKey`) —
    /// so prüft dieselbe Vorlage beide Zweige der Abfrage.
    private func makeStore() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let active = UUID()
        let context = ModelContext(container)
        for (suffix, generation) in [("alt", UUID?.none), ("neu", active)] {
            context.insert(CachedChannel(
                streamID: "waise-\(suffix)", name: "Tatort Waise \(suffix)", kind: .series,
                sourceID: sourceID, generation: generation
            ))
            context.insert(CachedChannel(
                streamID: "folge-\(suffix)", name: "Tatort Folge \(suffix)", kind: .series,
                sourceID: sourceID, seriesKey: "tatort", generation: generation
            ))
        }
        try context.save()
        return Fixture(context: context, sourceID: sourceID, active: active)
    }

    private func names(
        in fixture: Fixture, generation: UUID?, orphanSeriesOnly: Bool
    ) throws -> [String] {
        try fixture.context.fetch(ChannelFetch.searchCandidates(
            scope: ChannelFetch.Scope(
                sourceID: fixture.sourceID, kind: .series, activeGeneration: generation
            ),
            trimmed: "Tatort", orphanSeriesOnly: orphanSeriesOnly, usesSortTitle: false
        )).map(\.name)
    }

    /// Ohne Marker bleibt genau der Altbestand sichtbar — die Zusage der Verhaltensneutralität für
    /// alle Nutzer, die noch nie einen Import mit Umschwenk erlebt haben.
    @Test func ohneMarkerFindetDieSucheNurDenAltbestand() throws {
        let fixture = try makeStore()
        #expect(try names(in: fixture, generation: nil, orphanSeriesOnly: false)
            == ["Tatort Folge alt", "Tatort Waise alt"])
    }

    /// Mit Marker verschwindet der Altbestand aus den Treffern. Ohne diesen Filter zeigte die Suche
    /// während eines Imports jede Sendung doppelt.
    @Test func mitMarkerFindetDieSucheNurDieAktiveGeneration() throws {
        let fixture = try makeStore()
        #expect(try names(in: fixture, generation: fixture.active, orphanSeriesOnly: false)
            == ["Tatort Folge neu", "Tatort Waise neu"])
    }

    /// Der Waisen-Zweig (B-585) filtert zusätzlich nach Generation, ohne seine eigene Zusage zu
    /// verlieren: gruppierte Episoden bleiben draußen, Waisen der falschen Generation ebenso.
    @Test func waisenZweigFiltertGenerationUndBehaeltSeineEigeneRegel() throws {
        let fixture = try makeStore()
        #expect(try names(in: fixture, generation: fixture.active, orphanSeriesOnly: true)
            == ["Tatort Waise neu"])
        #expect(try names(in: fixture, generation: nil, orphanSeriesOnly: true)
            == ["Tatort Waise alt"])
    }
}
