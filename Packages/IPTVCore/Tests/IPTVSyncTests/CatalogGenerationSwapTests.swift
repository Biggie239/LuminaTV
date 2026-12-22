import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Der Umschwenk-Kern des Katalogs (B-612 PR 2).
///
/// **Warum die Phasen-Injektion die richtige Prüfnaht ist:** Der Wert dieses Verfahrens liegt
/// darin, was bei einem **Fehlschlag mittendrin** passiert. Ein echter Fehlschlag — volle Platte,
/// Prozessende — lässt sich nicht deterministisch herbeiführen. Die Schreib-Closure erlaubt es
/// dagegen, an genau der interessanten Stelle zu werfen, ohne einen Haltepunkt im Produktivpfad.
///
/// **Was hier NICHT prüfbar ist und deshalb ausdrücklich offenbleibt:** ein scheiterndes
/// Marker-`save()`. Dafür gäbe es keinen injizierbaren Store-Fehler; dieselbe dokumentierte Grenze
/// wie beim EPG-Umschwenk.
@Suite struct CatalogGenerationSwapTests {
    private struct Fixture {
        let container: ModelContainer
        let repo: ChannelCacheRepository
        let sourceID: UUID
    }

    /// Ein vorhandener, sichtbarer Altbestand über alle drei Tabellen — die Zeilen also, die ein
    /// Fehlschlag unangetastet lassen muss.
    private func makeFixture() throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let context = ModelContext(container)
        context.insert(CachedChannel(
            streamID: "alt", name: "Alter Sender", groupTitle: "Sport", kind: .live,
            sourceID: sourceID
        ))
        context.insert(CachedChannelGroup(
            sourceID: sourceID, kind: .live, groupTitle: "Sport", channelCount: 1
        ))
        try context.save()
        return Fixture(
            container: container,
            repo: ChannelCacheRepository.make(modelContainer: container),
            sourceID: sourceID
        )
    }

    private func sichtbareSender(_ fixture: Fixture) async throws -> [String] {
        try await fixture.repo.liveChannels(sourceID: fixture.sourceID, groupTitle: "Sport", limit: 50)
            .map(\.name)
    }

    private func alleSenderImStore(_ fixture: Fixture) throws -> Int {
        try ModelContext(fixture.container).fetchCount(FetchDescriptor<CachedChannel>())
    }

    /// Der Erfolgsfall: Nach dem Umschwenk ist der neue Bestand allein sichtbar, und der alte ist
    /// im Nachlauf auch physisch verschwunden.
    @Test func erfolgreicherUmschwenkMachtDenNeuenBestandAlleinSichtbar() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.swapForTest(sourceID: fixture.sourceID, scopedKind: .live) { staging, context in
            context.insert(CachedChannel(
                streamID: "neu", name: "Neuer Sender", groupTitle: "Sport", kind: .live,
                sourceID: fixture.sourceID, generation: staging
            ))
            context.insert(CachedChannelGroup(
                sourceID: fixture.sourceID, kind: .live, groupTitle: "Sport", channelCount: 1,
                generation: staging
            ))
        }
        #expect(try await sichtbareSender(fixture) == ["Neuer Sender"])
        #expect(try alleSenderImStore(fixture) == 1, "der Nachlauf gibt den Platz des alten Bestands frei")
    }

    /// **Der eigentliche Zweck des Verfahrens.** Bricht das Schreiben mittendrin ab, bleibt der
    /// alte Katalog vollständig sichtbar — kein Teilbestand, keine Lücke. Vorher hätte das
    /// vorgezogene Löschen den alten Bestand bereits vernichtet gehabt.
    @Test func fehlschlagMittendrinLaesstDenAltenBestandVollstaendig() async throws {
        let fixture = try makeFixture()
        struct Abbruch: Error {}
        await #expect(throws: Abbruch.self) {
            try await fixture.repo.swapForTest(sourceID: fixture.sourceID, scopedKind: .live) { staging, context in
                // Erst ein Teilbestand — wie ein Import, der nach ein paar Batches abbricht.
                context.insert(CachedChannel(
                    streamID: "halb", name: "Halber Sender", groupTitle: "Sport", kind: .live,
                    sourceID: fixture.sourceID, generation: staging
                ))
                try context.save()
                throw Abbruch()
            }
        }
        #expect(try await sichtbareSender(fixture) == ["Alter Sender"])
        #expect(
            try alleSenderImStore(fixture) == 1,
            "die halbfertigen Staging-Zeilen sind weggeräumt, nicht nur unsichtbar"
        )
    }

    /// **Ein Abbruch ist im Repository kein Sonderfall — und das soll so bleiben.**
    ///
    /// „Still verwerfen" (Produktentscheid des Users) IST verwerfen: Der Fehlerpfad räumt das
    /// Staging, schwenkt nicht um und reicht den Fehler unverändert weiter. Für einen Abbruch ist
    /// das exakt richtig; die Unterscheidung „still oder als Fehler melden" gehört an die
    /// Oberfläche, nicht hierher.
    ///
    /// **Dieser Test kann nicht rot geprüft werden**, und das ist ehrlich so zu benennen: Er
    /// schreibt vorhandenes Verhalten fest, statt neues zu beweisen. Sein Zweck ist die Zukunft —
    /// wer hier je eine Sonderbehandlung für `CancellationError` einbaut (etwa „mit dem
    /// Geschriebenen umschwenken"), soll darüber stolpern.
    @Test func einAbbruchLaeuftDurchDenselbenFehlerpfad() async throws {
        let fixture = try makeFixture()
        await #expect(throws: CancellationError.self) {
            try await fixture.repo.swapForTest(sourceID: fixture.sourceID, scopedKind: .live) { staging, context in
                context.insert(CachedChannel(
                    streamID: "halb", name: "Halber Sender", groupTitle: "Sport", kind: .live,
                    sourceID: fixture.sourceID, generation: staging
                ))
                try context.save()
                throw CancellationError()
            }
        }
        #expect(try await sichtbareSender(fixture) == ["Alter Sender"])
        #expect(try alleSenderImStore(fixture) == 1, "das Staging ist weg, nicht nur unsichtbar")
        // Und der Marker steht unverändert auf „noch nie umgeschaltet".
        let meta = try ModelContext(fixture.container).fetch(FetchDescriptor<CachedSourceMeta>())
        #expect(meta.allSatisfy { $0.activeChannelGeneration(for: .live) == nil })
    }

    /// **Der Korrektheits-Anker gegen Abbrüche** (B-612 PR 3).
    ///
    /// Sechs Funde nacheinander hatten dieselbe Klasse: „hier fehlt auch noch ein
    /// Abbruchpunkt". „An jede Schleife einen" ist eine Negativliste, die nie fertig wird. Der
    /// Anker am Ende von Phase ② macht die Zusage stattdessen zu einer Eigenschaft der **einzigen**
    /// Stelle, die Marker setzt.
    ///
    /// Der Test bildet genau das ab: Die Schreib-Closure läuft **vollständig durch** — sie prüft
    /// selbst nichts —, und trotzdem wird nichts sichtbar, weil die Aufgabe abgebrochen ist.
    /// Abbruchpunkte weiter innen sind damit reine Reaktionszeit.
    @Test func einAbbruchOhneJedenCheckpointImSchreibenWirdNichtSichtbar() async throws {
        let fixture = try makeFixture()
        let sourceID = fixture.sourceID
        let repo = fixture.repo

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            try await repo.swapForTest(sourceID: sourceID, scopedKind: .live) { staging, context in
                // Bewusst OHNE `checkCancellation` — genau das ist der Punkt.
                box.task?.cancel()
                context.insert(CachedChannel(
                    streamID: "neu", name: "Neuer Sender", groupTitle: "Sport", kind: .live,
                    sourceID: sourceID, generation: staging
                ))
                try context.save()
            }
        }
        await #expect(throws: CancellationError.self) { try await box.task?.value }

        #expect(try await sichtbareSender(fixture) == ["Alter Sender"])
        #expect(try alleSenderImStore(fixture) == 1, "das Staging ist geräumt")
    }

    /// Ein abgebrochener Lauf hinterlässt im schlimmsten Fall (Prozessende vor dem Aufräumen)
    /// unsichtbare Waisen. Der nächste Import derselben Quelle nimmt sie mit — deshalb sammelt
    /// sich nie mehr als eine tote Generation je Art an.
    @Test func naechsterImportRaeumtWaisenEinesAbgestuerztenLaufs() async throws {
        let fixture = try makeFixture()
        // Zustandsnachbau statt echtem Prozessende: Staging-Zeilen liegen da, der Marker wurde nie
        // gesetzt. Genau der Zustand nach einem Absturz mitten in Phase ②.
        let waise = ModelContext(fixture.container)
        for index in 0..<3 {
            waise.insert(CachedChannel(
                streamID: "waise-\(index)", name: "Waise \(index)", groupTitle: "Sport",
                kind: .live, sourceID: fixture.sourceID, generation: UUID()
            ))
        }
        try waise.save()
        #expect(try alleSenderImStore(fixture) == 4)

        try await fixture.repo.swapForTest(sourceID: fixture.sourceID, scopedKind: .live) { staging, context in
            context.insert(CachedChannel(
                streamID: "neu", name: "Neuer Sender", groupTitle: "Sport", kind: .live,
                sourceID: fixture.sourceID, generation: staging
            ))
        }
        #expect(try await sichtbareSender(fixture) == ["Neuer Sender"])
        #expect(try alleSenderImStore(fixture) == 1, "Waisen und Altbestand sind beide weg")
    }

    /// Der ungescopte Umschwenk setzt alle drei Marker. Eine Art ohne Zeilen wird dabei leer — das
    /// ist die Zusage des ungescopten Replace („diese Quelle hat keine Filme mehr") und nicht ein
    /// vergessener Sonderfall.
    @Test func ungescopterUmschwenkSetztAlleDreiMarker() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        context.insert(CachedChannel(
            streamID: "altfilm", name: "Alter Film", groupTitle: "Kino", kind: .vod,
            sourceID: fixture.sourceID
        ))
        try context.save()

        try await fixture.repo.swapForTest(sourceID: fixture.sourceID, scopedKind: nil) { staging, context in
            context.insert(CachedChannel(
                streamID: "neu", name: "Neuer Sender", groupTitle: "Sport", kind: .live,
                sourceID: fixture.sourceID, generation: staging
            ))
        }
        #expect(try await sichtbareSender(fixture) == ["Neuer Sender"])
        #expect(
            try await fixture.repo.channelCount(sourceID: fixture.sourceID, kind: .vod) == 0,
            "eine Art ohne Zeilen wird leer statt ihren alten Bestand zu behalten"
        )
        #expect(try alleSenderImStore(fixture) == 1)
    }

    /// **Verdrahtungs-Beweis auf dem echten Pfad.** Die Tests darüber prüfen den Kern über den
    /// Seam; dieser prüft, dass `replaceChannels` ihn im normalen Ablauf auch wirklich benutzt —
    /// beobachtbar daran, dass die geschriebenen Zeilen eine Generation tragen und der Marker
    /// darauf zeigt. Ohne die Verdrahtung bliebe beides leer, und der Test wäre grün geblieben,
    /// wenn er nur auf Sichtbarkeit prüfte.
    @Test func replaceChannelsBenutztDenUmschwenkTatsaechlich() async throws {
        let fixture = try makeFixture()
        try await fixture.repo.replaceChannels(sourceID: fixture.sourceID, kind: .live, [
            CachedChannelDTO(streamID: "n1", name: "Neuer Sender", groupTitle: "Sport", kind: .live)
        ])

        let context = ModelContext(fixture.container)
        let rows = try context.fetch(FetchDescriptor<CachedChannel>())
        #expect(rows.map(\.name) == ["Neuer Sender"])
        let generation = try #require(rows.first?.generation)
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        #expect(meta.activeChannelGeneration(for: .live) == generation)
        // Die Kategoriezeile hängt an derselben Generation — Zähler und Bestand kippen gemeinsam.
        let groups = try context.fetch(FetchDescriptor<CachedChannelGroup>())
        #expect(groups.map(\.generation) == [generation])
    }

    /// Der kind-gescopte Umschwenk lässt die anderen Arten unangetastet — die Zusage, auf der die
    /// stufenweisen Xtream-Importe beruhen.
    @Test func gescopterUmschwenkLaesstAndereArtenUnberuehrt() async throws {
        let fixture = try makeFixture()
        let context = ModelContext(fixture.container)
        context.insert(CachedChannel(
            streamID: "altfilm", name: "Alter Film", groupTitle: "Kino", kind: .vod,
            sourceID: fixture.sourceID
        ))
        try context.save()

        try await fixture.repo.swapForTest(sourceID: fixture.sourceID, scopedKind: .live) { staging, context in
            context.insert(CachedChannel(
                streamID: "neu", name: "Neuer Sender", groupTitle: "Sport", kind: .live,
                sourceID: fixture.sourceID, generation: staging
            ))
        }
        #expect(try await sichtbareSender(fixture) == ["Neuer Sender"])
        #expect(
            try await fixture.repo.channelCount(sourceID: fixture.sourceID, kind: .vod) == 1,
            "die Filme dieser Quelle gehen einen Live-Umschwenk nichts an"
        )
    }
}
