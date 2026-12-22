import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// Deckel, Grenzen und Sichtbarkeitsregeln der Katalog-Suche — aus `CatalogSearcherSeriesTests`
/// ausgelagert (Dateilängen-Grenze). Diese Suite hält die Eigenschaften fest, um die sich
/// PR #213 lange gedreht hat: Keine Trefferart darf eine andere
/// aushungern, verborgene Zeilen dürfen gültige nicht verdrängen, und das Not-Ventil ist eine
/// BEWUSSTE Trunkierung, kein Ergebnis-Mechanismus.
@MainActor
struct CatalogSearcherLimitsTests {
    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func insertChannel(
        _ container: ModelContainer, name: String, kind: ChannelKind,
        sourceID: UUID, group: String? = nil, seriesKey: String? = nil
    ) throws {
        let context = container.mainContext
        context.insert(CachedChannel(
            streamID: UUID().uuidString, name: name, groupTitle: group,
            kind: kind, sourceID: sourceID, seriesKey: seriesKey
        ))
        try context.save()
    }

    private func insertSeries(
        _ container: ModelContainer, title: String, sourceID: UUID,
        group: String? = nil, key: String? = nil, episodeCount: Int = 3
    ) throws {
        let context = container.mainContext
        context.insert(CachedSeries(
            sourceID: sourceID, groupTitle: group, seriesKey: key ?? title.lowercased(),
            displayTitle: title, logoURL: nil, episodeCount: episodeCount
        ))
        try context.save()
    }

    @Test func serienVerzeichnisDeckeltDieTreffer() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        for index in 0..<8 {
            try insertSeries(container, title: "Treffer \(index)", sourceID: sourceID, key: "key-\(index)")
        }

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID], limitPerKind: 5
        )

        #expect(results.m3uSeries.count == 5)
    }

    /// Zeilen unsichtbarer Quellen dürfen das Scan-Budget
    /// nicht aufbrauchen. Die Sortierung nach Namen trägt sie sonst vor die gültigen Treffer —
    /// dieselbe Regel „Sichtbarkeit VOR Deckel", nach der sich der Rest der Suche richtet.
    @Test func fremdeQuellenVerbrauchenDasScanBudgetNicht() async throws {
        let container = try makeContainer()
        let foreignSourceID = UUID()
        let visibleSourceID = UUID()
        // Weit mehr fremde Treffer, als das Budget (limitPerKind * 200) zulässt — und über die
        // Namenssortierung ALLE vor dem gültigen Treffer.
        for index in 0..<250 {
            try insertChannel(
                container, name: String(format: "Treffer A%04d", index), kind: .live,
                sourceID: foreignSourceID
            )
        }
        try insertChannel(container, name: "Treffer Z sichtbar", kind: .live, sourceID: visibleSourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [visibleSourceID], limitPerKind: 1
        )

        #expect(results.live.map(\.name) == ["Treffer Z sichtbar"])
    }

    /// **Der Test, der die Fehlerkette beendet**: Eine Trefferart
    /// darf die anderen nicht aushungern. Jede Art hat ihren EIGENEN Deckel — viele Sender vor
    /// einem Film in der Namenssortierung dürfen den Film also nicht verdrängen.
    ///
    /// Das war mit der gemeinsamen Scan-Schleife und ihrem geteilten Budget nicht zu halten und
    /// ist der Grund für den strukturellen Umbau auf je eine Abfrage pro (Quelle × Art).
    @Test func eineTrefferartHungertDieAnderenNichtAus() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        // 300 sichtbare Live-Treffer, alphabetisch ALLE vor dem Film und der Serie.
        for index in 0..<300 {
            try insertChannel(
                container, name: String(format: "Treffer A%04d", index), kind: .live, sourceID: sourceID
            )
        }
        try insertChannel(container, name: "Treffer Y Film", kind: .vod, sourceID: sourceID)
        try insertChannel(
            container, name: "Treffer Z Waise", kind: .series, sourceID: sourceID, seriesKey: nil
        )

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID], limitPerKind: 1
        )

        #expect(results.live.count == 1)
        #expect(results.movies.map(\.name) == ["Treffer Y Film"], "Filme dürfen nicht verhungern")
        #expect(results.series.map(\.name) == ["Treffer Z Waise"], "Serien dürfen nicht verhungern")
    }

    /// Abfrage und Zusammenführung MÜSSEN dieselbe Ordnung
    /// verwenden. Die Teilabfragen schneiden bereits bei `limit` ab — sortierte die
    /// Zusammenführung danach nach einer anderen Regel, wäre das Ergebnis nicht mehr die
    /// vorderste Auswahl des angezeigten Bestands, und ein Eintrag verschwände dauerhaft.
    ///
    /// **Der Befund nahm an, die Abfrage sortiere zeichenweise** („Show 1", „Show 10", „Show 2").
    /// Dieser Test hat das GEMESSEN und widerlegt: SwiftData sortiert `SortDescriptor(\.name)`
    /// natürlich, liefert bei `limit: 2` also „Show 1", „Show 2". Die Zusammenführung verwendet
    /// deshalb `localizedStandardCompare` — dieselbe Ordnung. Ein zeichenweiser `<`-Vergleich wäre
    /// hier die abweichende Regel und würde den beschriebenen Verlust erst erzeugen.
    ///
    /// Der Test bleibt als Wächter über diese Kopplung: Fällt er, haben Abfrage und
    /// Zusammenführung wieder unterschiedliche Ordnungen.
    @Test func abfrageUndZusammenfuehrungTeilenDieselbeOrdnung() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        try insertChannel(container, name: "Show 1", kind: .live, sourceID: sourceID)
        try insertChannel(container, name: "Show 10", kind: .live, sourceID: sourceID)
        try insertChannel(container, name: "Show 2", kind: .live, sourceID: sourceID)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "show", visibleSourceIDs: [sourceID], limitPerKind: 2
        )

        #expect(results.live.map(\.name) == ["Show 1", "Show 2"], "SwiftData sortiert natürlich — gemessen, nicht angenommen")
    }

    /// Kanal- und Verzeichnis-Serien speisen EINE Reihe — der Deckel gilt
    /// beiden gemeinsam, sonst zeigt die Reihe doppelt so viele Einträge wie versprochen. Die
    /// Auswahl folgt dabei den Namen, nicht der Herkunft.
    @Test func beideSerienStroemeTeilenSichEinenDeckel() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        // Je vier Verzeichnis-Serien und vier Waisen-Zeilen, alphabetisch verschränkt.
        for index in 0..<4 {
            try insertSeries(
                container, title: "Treffer B\(index)", sourceID: sourceID, key: "serie-\(index)"
            )
            try insertChannel(
                container, name: "Treffer A\(index)", kind: .series, sourceID: sourceID, seriesKey: nil
            )
        }

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID], limitPerKind: 5
        )

        // Zusammen genau der Deckel — nicht zweimal fünf.
        #expect(results.series.count + results.m3uSeries.count == 5)
        // Und die Auswahl folgt den Namen: „Treffer A0…A3" vor „Treffer B0".
        #expect(results.series.count == 4)
        #expect(results.m3uSeries.map(\.displayTitle) == ["Treffer B0"])
    }

    /// Waisen-Zeile bleibt auch unter einer Flut gruppierbarer Episoden erreichbar — die
    /// gruppierbaren gehören ins Verzeichnis und dürfen ihr nicht den Platz nehmen.
    @Test func waiseBleibtUnterEpisodenflutErreichbar() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        for index in 0..<300 {
            try insertChannel(
                container, name: String(format: "Treffer A%04d S01 E01", index), kind: .series,
                sourceID: sourceID, seriesKey: "serie-\(index)"
            )
        }
        try insertChannel(
            container, name: "Treffer Z Waise", kind: .series, sourceID: sourceID, seriesKey: nil
        )

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], m3uSourceIDs: [sourceID], limitPerKind: 1
        )

        #expect(results.series.map(\.name) == ["Treffer Z Waise"])
    }

    /// Mehrere sichtbare Quellen: Treffer werden quellenübergreifend zusammengeführt, nach Namen
    /// sortiert und auf den Deckel je Art gekappt; eine unsichtbare dritte Quelle taucht nie auf.
    @Test func mehrereQuellenWerdenZusammengefuehrt() async throws {
        let container = try makeContainer()
        let first = UUID()
        let second = UUID()
        let invisible = UUID()
        try insertChannel(container, name: "Treffer B", kind: .live, sourceID: first)
        try insertChannel(container, name: "Treffer A", kind: .live, sourceID: second)
        try insertChannel(container, name: "Treffer C", kind: .live, sourceID: invisible)

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [first, second], limitPerKind: 10
        )

        #expect(results.live.map(\.name) == ["Treffer A", "Treffer B"])
    }

    /// Das Not-Ventil ist bewusst eine TRUNKIERUNG und kein Ergebnis-Mechanismus — mit einer
    /// Testnaht festgehalten, damit niemand es versehentlich „repariert".
    @Test func notVentilTrunkiertBewusst() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        for index in 0..<50 {
            try insertChannel(
                container, name: String(format: "Treffer A%04d", index), kind: .live,
                sourceID: sourceID, group: "Versteckt"
            )
        }
        try insertChannel(container, name: "Treffer Z sichtbar", kind: .live, sourceID: sourceID)
        let context = container.mainContext
        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Versteckt"))
        try context.save()

        let searcher = CatalogSearcher.make(modelContainer: container)
        // Not-Ventil künstlich unter die Zahl der versteckten Zeilen gesetzt: Der Treffer dahinter
        // fehlt dann bewusst. Mit dem echten Wert (weit über jedem realistischen Treffersatz)
        // passiert das nie — siehe `ausgeblendeteKategorienVerbrauchenDasScanBudgetNicht`.
        let truncated = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], limitPerKind: 5, rawScanCap: 10
        )

        #expect(truncated.live.isEmpty)
    }

    /// Die beiden Grenzen haben verschiedene Aufgaben und dürfen sich NICHT gegenseitig ersetzen
    /// (die Fassungen davor kippten zwischen beiden Fehlern hin und
    /// her). Dieser Test hält beide Richtungen in EINEM Szenario fest: viele ausgeblendete Zeilen
    /// vor dem gültigen Treffer. Das Ergebnis-Budget darf sie nicht mitzählen (sonst geht der
    /// gültige Treffer verloren), das Not-Ventil zählt sie sehr wohl (sonst ist die Arbeit
    /// unbegrenzt) — und weil es weit über dem Testumfang liegt, kommt der Treffer trotzdem an.
    @Test func beideGrenzenWirkenNebeneinander() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        // 250 ausgeblendete Zeilen, über die Namenssortierung alle VOR dem gültigen Treffer.
        for index in 0..<250 {
            try insertChannel(
                container, name: String(format: "Treffer A%04d", index), kind: .live,
                sourceID: sourceID, group: "Versteckt"
            )
        }
        try insertChannel(container, name: "Treffer Z sichtbar", kind: .live, sourceID: sourceID)
        let context = container.mainContext
        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Versteckt"))
        try context.save()

        let searcher = CatalogSearcher.make(modelContainer: container)
        // Ergebnis-Budget rechnerisch bei 1 * 200 — die 250 ausgeblendeten Zeilen liegen darüber
        // und würden den Treffer verdrängen, wenn sie mitgezählt würden.
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], limitPerKind: 1
        )

        #expect(results.live.map(\.name) == ["Treffer Z sichtbar"])
    }

    /// Gegenprobe zum Budget: Ausgeblendete Kategorien der EIGENEN Quelle dürfen es ebenso wenig
    /// aufbrauchen — sie werden vor dem Zählen gefiltert.
    @Test func ausgeblendeteKategorienVerbrauchenDasScanBudgetNicht() async throws {
        let container = try makeContainer()
        let sourceID = UUID()
        for index in 0..<250 {
            try insertChannel(
                container, name: String(format: "Treffer A%04d", index), kind: .live,
                sourceID: sourceID, group: "Versteckt"
            )
        }
        try insertChannel(container, name: "Treffer Z sichtbar", kind: .live, sourceID: sourceID)
        let context = container.mainContext
        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Versteckt"))
        try context.save()

        let searcher = CatalogSearcher.make(modelContainer: container)
        let results = try await searcher.search(
            query: "treffer", visibleSourceIDs: [sourceID], limitPerKind: 1
        )

        #expect(results.live.map(\.name) == ["Treffer Z sichtbar"])
    }
}
