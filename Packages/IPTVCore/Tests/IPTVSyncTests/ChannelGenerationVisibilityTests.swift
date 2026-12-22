import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Sichtbarkeitsregel der Katalog-Generationen (B-612).
///
/// **Warum diese Tests die wichtigsten des Lesefundaments sind:** Der Filter steht in einem
/// `#Predicate`, das SwiftData nach SQL übersetzt — und in SQL ist `x = NULL` niemals wahr, auch
/// wenn `x` NULL ist. Übersetzte `$0.generation == generation` mit einem `nil`-Wert nicht zu
/// `IS NULL`, verschwände der komplette Altbestand **lautlos**: kein Fehler, keine Meldung, nur
/// eine leere Senderliste. Genau diese Übersetzung wird hier festgenagelt, in beide Richtungen.
@Suite struct ChannelGenerationVisibilityTests {
    private let legacy: UUID? = nil

    private struct Fixture {
        let context: ModelContext
        let sourceID: UUID
        let active: UUID
    }

    /// Drei Zeilen derselben Gruppe in drei Generationen — Altbestand, aktive, verwaiste. Die
    /// verwaiste Generation braucht kein Rückgabefeld: Ihr Zweck ist, dass sie NICHT auftaucht.
    private func makeStore(groupTitle: String?) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let active = UUID()
        let abandoned = UUID()
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "alt", name: "Altbestand", groupTitle: groupTitle, kind: .live,
            sourceID: sourceID, generation: nil
        ))
        context.insert(CachedChannel(
            streamID: "neu", name: "Aktiv", groupTitle: groupTitle, kind: .live,
            sourceID: sourceID, generation: active
        ))
        context.insert(CachedChannel(
            streamID: "rest", name: "Waise", groupTitle: groupTitle, kind: .live,
            sourceID: sourceID, generation: abandoned
        ))
        try context.save()
        return Fixture(context: context, sourceID: sourceID, active: active)
    }

    private func names(
        in context: ModelContext, sourceID: UUID, groupTitle: String?, generation: UUID?
    ) throws -> [String] {
        try context.fetch(ChannelFetch.groupPage(
            scope: ChannelFetch.Scope(sourceID: sourceID, kind: .live, activeGeneration: generation),
            groupTitle: groupTitle,
            page: ChannelFetch.Page(limit: 50, offset: 0), sort: .nameAsc,
            ordering: ChannelFetch.Ordering(sourceKind: .m3uURL, usesSortTitle: false, usesChannelNumbers: false)
        )).map(\.name)
    }

    /// Die Kernannahme: Ohne Marker ist genau der Altbestand sichtbar — und **nur** er.
    @Test func ohneMarkerIstGenauDerAltbestandSichtbar() throws {
        let fixture = try makeStore(groupTitle: "Filme")
        let context = fixture.context
        let sourceID = fixture.sourceID
        #expect(try names(in: context, sourceID: sourceID, groupTitle: "Filme", generation: legacy)
            == ["Altbestand"])
    }

    /// Die Gegenrichtung: Mit Marker ist ausschließlich dessen Generation sichtbar. Weder der
    /// Altbestand noch die Waise dürfen durchrutschen — die Zusage ist Sichtbarkeit, nicht Existenz.
    @Test func mitMarkerIstAusschliesslichDieseGenerationSichtbar() throws {
        let fixture = try makeStore(groupTitle: "Filme")
        let context = fixture.context
        let sourceID = fixture.sourceID
        let active = fixture.active
        #expect(try names(in: context, sourceID: sourceID, groupTitle: "Filme", generation: active)
            == ["Aktiv"])
    }

    /// Ein Marker auf eine bereits geräumte Generation liefert leer statt irgendetwas Falschem.
    @Test func markerAufGeraeumteGenerationLiefertLeer() throws {
        let fixture = try makeStore(groupTitle: "Filme")
        let context = fixture.context
        let sourceID = fixture.sourceID
        #expect(try names(in: context, sourceID: sourceID, groupTitle: "Filme", generation: UUID())
            .isEmpty)
    }

    /// Derselbe Beweis für den „Ohne Gruppe"-Eimer — der hat einen eigenen Prädikat-Zweig mit der
    /// Oder-Gruppe, und genau dieser Zweig hat den Typprüfer beim Bau zum Aufgeben gebracht.
    @Test func ohneGruppeEimerFiltertEbenfallsNachGeneration() throws {
        let fixture = try makeStore(groupTitle: nil)
        let context = fixture.context
        let sourceID = fixture.sourceID
        let active = fixture.active
        #expect(try names(in: context, sourceID: sourceID, groupTitle: nil, generation: legacy)
            == ["Altbestand"])
        #expect(try names(in: context, sourceID: sourceID, groupTitle: nil, generation: active)
            == ["Aktiv"])
    }

    /// Der Alt-Titel `""` gehört weiterhin in den `nil`-Eimer — die Legacy-Toleranz aus PR #37 darf
    /// die Generations-Ergänzung nicht verloren haben.
    @Test func leererAltTitelBleibtImOhneGruppeEimer() throws {
        let fixture = try makeStore(groupTitle: "")
        let context = fixture.context
        let sourceID = fixture.sourceID
        let active = fixture.active
        #expect(try names(in: context, sourceID: sourceID, groupTitle: nil, generation: legacy)
            == ["Altbestand"])
        #expect(try names(in: context, sourceID: sourceID, groupTitle: nil, generation: active)
            == ["Aktiv"])
    }
}
