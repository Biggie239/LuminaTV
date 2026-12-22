import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Messlauf: Trägt der erweiterte Index den Generationsfilter bei doppeltem Bestand? (B-612)
///
/// **Warum überhaupt gemessen wird.** Der Filter steht in einem `#Predicate`; ob SQLite ihn aus dem
/// Index bedient oder als Restfilter über die volle Treffermenge laufen lässt, ist der Formulierung
/// nicht anzusehen. Beides liefert dasselbe **Ergebnis** — der Unterschied zeigt sich allein in der
/// Zeit, und zwar erst bei Beständen, wie sie echte Playlists haben. Die Alternativ-Formulierung
/// mit `??` wurde genau deshalb verworfen (Begründung an `ChannelFetch.groupPagePredicate`); diese
/// Datei belegt, dass die gewählte Form hält.
///
/// **Warum 100k + 100k.** Das ist der Dauerzustand während eines Imports, sobald das Staging aus
/// PR 2 steht: alter und neuer Bestand liegen gleichzeitig im Store. Ein Messlauf auf nur einer
/// Generation träfe die Frage nicht — er sagt nichts darüber, ob der Store die zweite überspringt
/// oder durchsucht.
///
/// **Warum der Lauf nicht in der normalen Suite steht.** 200 000 Zeilen anzulegen dauert ein
/// Vielfaches der gesamten übrigen Suite. Er ist ein Beleg, den man bei einer Änderung an Index
/// oder Prädikat wiederholt, kein Regressionstest für jeden Commit.
///
/// **Wie das Ausklinken gemacht ist — und warum der frühere Weg nicht funktionierte (B-704).**
/// Hier stand `.enabled(if: ProcessInfo…environment["IPTV_MEASURE"] != nil)`. Diese Variable
/// erreicht den Testprozess im Simulator auf **keinem** Weg: weder vorangestellt noch über
/// `TEST_RUNNER_…` noch über `SIMCTL_CHILD_…`, und weder bei `test` noch bei
/// `test-without-building` — am 2026-08-10 alle sechs Kombinationen gegengeprüft. Die Folge war
/// nicht „läuft selten", sondern **„lief nie"**: Seit ihrer Einführung meldete die Suite bei jedem
/// Aufruf „skipped", auch bei dem, der sie ausdrücklich anforderte. Der Beleg für die
/// Indexdeckung stand damit auf dem Papier, aber nicht in der Praxis.
///
/// Ausgeklinkt wird jetzt über den Lauf selbst: Das Testskript schließt die Suite mit
/// `-skip-testing` bzw. `--skip` aus. Das ist ein Filter auf der Kommandozeile und kann unterwegs
/// nicht verloren gehen. Dieselbe Lösung trägt seit B-692 `ChannelGroupPerformanceTests`.
///
/// **Die Grenze dieses Ausschlusses, ehrlich benannt.** Er wirkt nur für Läufe über
/// das Testskript. Wer in Xcode Cmd-U drückt oder das ganze Ziel
/// mit `-only-testing:IPTVSyncTests` anfordert, fährt diese vier 200 000-Zeilen-Läufe unter voller
/// Nebenläufigkeit mit — also unter genau der Last, die den B-692-Fehlbefund erzeugt hat.
/// Dichter bekommt man es nur über einen eigenen Testplan — Build-Konfiguration, deren Preis in
/// keinem Verhältnis zur Folge steht: Wer so testet, bekommt einen langsameren Lauf, kein
/// falsches Ergebnis. Bewusst kein Backlog-Punkt, sondern diese Zeile.
///
/// Wiederholen bei jeder Änderung an Index oder Prädikat — bewusst mit `test` und nicht mit
/// `test-without-building`, damit der Aufruf ohne vorheriges `build-for-testing` funktioniert:
///
/// ```
/// xcodebuild test -project IPTVPlayer.xcodeproj -scheme IPTVCore \
///   -destination '…' -only-testing:IPTVSyncTests/CatalogGenerationIndexMeasurementTests
/// ```
///
/// Dieser Aufruf hält den Simulator-Lock des Testskripts **nicht** — nicht parallel zu einem
/// normalen Testlauf starten, sonst messen sich beide gegenseitig.
///
/// **Ergebnis des ersten echten Laufs (B-704).** Alle vier Fälle weit unter dem Sekundenbudget.
/// Die Zahlen stehen im Changelog-Eintrag zu B-704 und nicht hier, weil sie an der Maschine
/// hängen; hier steht nur, **welche** Zahl den Beleg trägt.
///
/// **Korrektur an der ursprünglichen Abnahmeformel unten:** „die tiefe Seite bleibt in derselben
/// Größenordnung wie die erste" trifft die Messung nicht — namenssortiert steigt es um Faktor ~3,
/// datumssortiert um Faktor ~25.
///
/// **Und die tiefe Seite trägt den Beleg auch nicht.** Ihr absoluter Wert wirkt überzeugend, ist
/// aber kein Beweis: Was eine gebrochene Indexdeckung hier tatsächlich kostete, hat niemand
/// gemessen, und ein Wert im dreistelligen Millisekundenbereich wäre unter dem Sekundenbudget
/// weiterhin grün.
///
/// **Den Beleg trägt die ERSTE Seite der Datumssortierung.** Die Treffermenge dieses Falls ist
/// aus der Fixture ablesbar und geschätzt: `rowsPerGeneration` = 100 000, davon die Hälfte in der
/// benannten Gruppe, gefiltert auf die aktive Generation — **50 000 Zeilen**. Käme die Reihenfolge
/// nicht aus dem Index, müsste der Store für die obersten 50 alle 50 000 anfassen, auch mit einem
/// Top-K-Sortierer. Gemessen wurden dafür **0,7–0,8 ms**; das wären rund 70 Millionen Zeilen pro
/// Sekunde durch SwiftData. Diese Rate ist ausgeschlossen — also liegt die Reihenfolge im Index.
/// Genau diese Zahl ist beim Wiederholen zu betrachten.
///
/// **Was die Zusicherungen unten prüfen — und was nicht.** Sie decken die tiefe Seite gegen ein
/// Budget von einer Sekunde. Sie vergleichen **nicht** erste und tiefe Seite, und sie prüfen den
/// eben genannten tragenden Wert **nicht** eigens. Eine gebrochene Indexdeckung bliebe damit
/// grün. Eine engere Zusicherung wäre erst nach einer Messung ehrlich, die voraussetzte, dass
/// jemand die Deckung absichtlich bricht — das ist es nicht wert. Bewusst kein Backlog-Punkt:
/// Der Beleg ist das, was ein Mensch aus den `MESSUNG`-Zeilen liest, und dieser Absatz sagt ihm,
/// auf welche Zeile er sehen muss.
///
/// `.serialized`, damit die vier Läufe sich nicht gegenseitig messen: Swift Testing führt die
/// Tests eines Ziels sonst nebenläufig aus, und jeder von ihnen legt 200 000 Zeilen an.
@Suite(.serialized)
struct CatalogGenerationIndexMeasurementTests {
    /// Je Generation. Bewusst gleich groß: Wird die fremde Generation nicht übersprungen, ist die
    /// durchsuchte Menge doppelt so groß wie die sichtbare — der Effekt ist dann messbar.
    private static let rowsPerGeneration = 100_000
    private static let namedGroup = "Sport"
    /// Regel 7 nennt 1s als Budget für einen Lesevorgang der Oberfläche. Eine einzelne Seite muss
    /// weit darunter liegen; die Grenze hier ist bewusst großzügig, damit der Beleg nicht an der
    /// Tagesform der Maschine hängt, aber eine gebrochene Indexdeckung trotzdem auffällt.
    private static let budget: TimeInterval = 1.0

    private struct Fixture {
        let context: ModelContext
        let sourceID: UUID
        let active: UUID
    }

    /// Ein Messfall — benannt statt als Tupel, damit die Zuordnung an der Aufrufstelle sichtbar
    /// bleibt (und weil drei Felder die Tupel-Grenze des Linters reißen).
    private struct Fall {
        let name: String
        let groupTitle: String?
        let generation: UUID?
    }

    /// Hälfte der Zeilen in eine benannte Gruppe, Hälfte in den „Ohne Gruppe"-Eimer — der Eimer ist
    /// der eigentlich fragliche Fall, weil sein Zweig eine Oder-Gruppe trägt.
    private func makeLargeStore(numbered: Bool = false) throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        let active = UUID()
        for (offset, generation) in [(0, UUID?.none), (1, active)] {
            for index in 0..<Self.rowsPerGeneration {
                context.insert(CachedChannel(
                    streamID: "s-\(offset)-\(index)",
                    name: String(format: "Sender %06d", index),
                    groupTitle: index.isMultiple(of: 2) ? Self.namedGroup : nil,
                    kind: .live, sourceID: sourceID,
                    // B-640: Jede Zeile trägt ein eigenes Einstelldatum — sonst wäre die
                    // Datumssortierung ein einziger Gleichstand und die Messung sagte nichts über
                    // die Deckung des datumsgestützten Index.
                    providerAddedAt: Date(timeIntervalSince1970: TimeInterval(index) * 60),
                    // B-893 PR 3: Auf Wunsch tragen vier von fünf Zeilen eine (wiederkehrende)
                    // Sendernummer, jede fünfte keine — wie eine echte, teilweise nummerierte Liste.
                    channelNumber: numbered && !index.isMultiple(of: 5) ? (index * 7_919) % 2_000 + 1 : nil,
                    importOrder: index, generation: generation
                ))
                if index.isMultiple(of: 5_000) { try context.save() }
            }
        }
        try context.save()
        return Fixture(context: context, sourceID: sourceID, active: active)
    }

    private func measurePage(
        _ fixture: Fixture, groupTitle: String?, generation: UUID?, offset: Int = 0,
        sort: CatalogSortOrder = .nameAsc, sourceKind: SourceKind = .m3uURL,
        usesSortTitle: Bool = false, usesChannelNumbers: Bool = false
    ) throws -> (seconds: TimeInterval, rows: Int) {
        let descriptor = ChannelFetch.groupPage(
            scope: ChannelFetch.Scope(
                sourceID: fixture.sourceID, kind: .live, activeGeneration: generation
            ),
            groupTitle: groupTitle,
            page: ChannelFetch.Page(limit: 50, offset: offset), sort: sort,
            ordering: ChannelFetch.Ordering(
                sourceKind: sourceKind, usesSortTitle: usesSortTitle,
                usesChannelNumbers: usesChannelNumbers
            )
        )
        let start = ContinuousClock.now
        let rows = try fixture.context.fetch(descriptor)
        return (start.duration(to: .now).seconds, rows.count)
    }

    /// Alle vier Kombinationen in einem Test: Der teure Teil ist der Aufbau des Bestands, nicht die
    /// Messung. Vier getrennte Tests bauten ihn viermal.
    @Test func seitenabfrageBleibtBeiDoppeltemBestandImBudget() throws {
        let fixture = try makeLargeStore()
        let faelle: [Fall] = [
            Fall(name: "benannte Gruppe, Altbestand", groupTitle: Self.namedGroup, generation: nil),
            Fall(
                name: "benannte Gruppe, aktive Generation", groupTitle: Self.namedGroup,
                generation: fixture.active
            ),
            Fall(name: "Ohne Gruppe, Altbestand", groupTitle: nil, generation: nil),
            Fall(name: "Ohne Gruppe, aktive Generation", groupTitle: nil, generation: fixture.active)
        ]
        for fall in faelle {
            let ergebnis = try measurePage(
                fixture, groupTitle: fall.groupTitle, generation: fall.generation
            )
            // Die Zahl selbst ist das Ergebnis dieses Laufs, nicht das bestandene `#expect` —
            // eine Grenze sagt nur „nicht schlimmer als", die Messung sagt, woran man ist.
            print("MESSUNG \(fall.name): \(String(format: "%.4f", ergebnis.seconds))s")
            // Eine volle Seite gehört zum Beleg: Käme sie kurz zurück, wäre die Messung ein
            // Messfehler und keine Aussage über den Index.
            #expect(ergebnis.rows == 50, "\(fall.name): unerwartete Seitengröße")
            #expect(
                ergebnis.seconds < Self.budget,
                "\(fall.name): \(String(format: "%.3f", ergebnis.seconds))s über Budget"
            )
        }
    }

    /// Misst die erste Seite gegen eine Seite tief im Katalog.
    ///
    /// **Zwei Annahmen standen hier, die der erste echte Lauf (B-704) nicht stützt.** Erstens:
    /// „Eine erste Seite kann auch ohne Index schnell sein, weil SQLite abbricht, sobald 50 Treffer
    /// beisammen sind." Das gilt für einen Filter ohne Reihenfolge — **mit** `ORDER BY` gibt es
    /// keinen frühen Abbruch: Wer die obersten 50 einer sortierten Menge will und die Reihenfolge
    /// nicht aus dem Index bekommt, muss die ganze Treffermenge anfassen. Genau deshalb ist die
    /// erste Seite hier der aussagekräftige Wert und nicht der schwache.
    /// Zweitens: „Bleibt die tiefe Seite in derselben Größenordnung, liegt die Reihenfolge im
    /// Index." Gemessen sind es Faktor ~3 namenssortiert und ~25 datumssortiert; ein Anstieg
    /// gehört dazu, weil auch ein Index die übersprungenen Zeilen durchläuft.
    ///
    /// Die tiefe Seite bleibt trotzdem sinnvoll: Sie deckt den Fall ab, dass die Reihenfolge zwar
    /// stimmt, das Blättern aber teuer wird. Der **Beleg** für die Indexdeckung steht am
    /// Dateikopf und hängt an der ersten Seite der Datumssortierung — dort auch, was diese
    /// Zusicherungen decken und was nicht.
    ///
    /// Der „Ohne Gruppe"-Eimer ist der fragliche Fall: Sein Zweig trägt die Oder-Gruppe, und genau
    /// an ihr wäre die verworfene `??`-Formulierung gescheitert.
    @Test func tieferOffsetBelegtDassDieSortierungAusDemIndexKommt() throws {
        let fixture = try makeLargeStore()
        for (name, groupTitle) in [("benannte Gruppe", Self.namedGroup), ("Ohne Gruppe", nil)] {
            let erste = try measurePage(
                fixture, groupTitle: groupTitle, generation: fixture.active, offset: 0
            )
            let tief = try measurePage(
                fixture, groupTitle: groupTitle, generation: fixture.active, offset: 40_000
            )
            print("""
                MESSUNG \(name) Offset-Vergleich: \
                erste=\(String(format: "%.4f", erste.seconds))s \
                tief=\(String(format: "%.4f", tief.seconds))s
                """)
            #expect(erste.rows == 50 && tief.rows == 50, "\(name): unerwartete Seitengröße")
            #expect(
                tief.seconds < Self.budget,
                "\(name): tiefe Seite \(String(format: "%.3f", tief.seconds))s über Budget"
            )
        }
    }

    /// **B-724: derselbe Beleg für die Sortierung nach dem sichtbaren Kurztitel.**
    ///
    /// Der Umbau hat einen siebten Index angelegt statt den `name`-Index umzuwidmen, damit die
    /// Rückfall-Sortierung gedeckt bleibt, solange eine Quelle ihren Stempel noch nicht trägt.
    /// Diese Messung prüft die Behauptung an der teuren Stelle: Wäre der neue Index nicht da,
    /// sortierte SQLite je Seite die volle Gruppe — bei tiefem Offset über einem sechsstelligen
    /// Bestand wäre das nicht zu übersehen.
    @Test func tieferOffsetBelegtDieIndexdeckungDerKurztitelSortierung() throws {
        let fixture = try makeLargeStore()
        let erste = try measurePage(
            fixture, groupTitle: Self.namedGroup, generation: fixture.active, offset: 0,
            usesSortTitle: true
        )
        let tief = try measurePage(
            fixture, groupTitle: Self.namedGroup, generation: fixture.active, offset: 40_000,
            usesSortTitle: true
        )
        print("""
            MESSUNG Kurztitel-Sortierung: \
            erste=\(String(format: "%.4f", erste.seconds))s \
            tief=\(String(format: "%.4f", tief.seconds))s
            """)
        #expect(erste.rows == 50 && tief.rows == 50, "unerwartete Seitengröße")
        #expect(
            tief.seconds < Self.budget,
            "tiefe Seite \(String(format: "%.3f", tief.seconds))s über Budget"
        )
    }

    /// **B-893 PR 3: Kosten der Nummern-Sortierung.** Sie ist bewusst nicht indexgedeckt (kein
    /// neuer Index; schon die alphabetische Sortierung nach `sortTitle` läuft hinter dem
    /// Gleichheitspräfix des Index mit einem temporären B-Baum). Gemessen wird deshalb der
    /// Preis: eine Gruppe mit 50.000 Sendern, erste und tiefe Seite, nummeriert gegen
    /// alphabetisch. Die Zahlen stehen im Lauf-Protokoll (`MESSUNG …`).
    @Test func nummerierteSortierungGegenAlphabetischeInGrosserGruppe() throws {
        let fixture = try makeLargeStore(numbered: true)
        for (label, numbers) in [("alphabetisch", false), ("nummeriert", true)] {
            let erste = try measurePage(
                fixture, groupTitle: Self.namedGroup, generation: fixture.active, offset: 0,
                usesSortTitle: true, usesChannelNumbers: numbers
            )
            let tief = try measurePage(
                fixture, groupTitle: Self.namedGroup, generation: fixture.active, offset: 40_000,
                usesSortTitle: true, usesChannelNumbers: numbers
            )
            print("""
                MESSUNG Nummern-Sortierung \(label): \
                erste=\(String(format: "%.4f", erste.seconds))s \
                tief=\(String(format: "%.4f", tief.seconds))s
                """)
            #expect(erste.rows == 50 && tief.rows == 50, "\(label): unerwartete Seitengröße")
            #expect(
                tief.seconds < Self.budget,
                "\(label): tiefe Seite \(String(format: "%.3f", tief.seconds))s über Budget"
            )
        }
    }

    private func measureLivePage(
        _ fixture: Fixture, groupTitle: String?, order: LiveChannelSortOrder, offset: Int,
        usesChannelNumbers: Bool
    ) throws -> (seconds: TimeInterval, rows: Int) {
        let descriptor = ChannelFetch.liveGroupPage(
            scope: ChannelFetch.Scope(
                sourceID: fixture.sourceID, kind: .live, activeGeneration: fixture.active
            ),
            groupTitle: groupTitle, page: ChannelFetch.Page(limit: 50, offset: offset), order: order,
            ordering: ChannelFetch.Ordering(
                sourceKind: .m3uURL, usesSortTitle: true, usesChannelNumbers: usesChannelNumbers
            )
        )
        let start = ContinuousClock.now
        let rows = try fixture.context.fetch(descriptor)
        return (start.duration(to: .now).seconds, rows.count)
    }

    /// **B-903: Kosten der drei Live-Ordnungen in einer großen Gruppe** (50.000 Sender je benannter
    /// Gruppe und im „Ohne Gruppe"-Eimer), erste und tiefe Seite, Anbieter-Reihenfolge mit und ohne
    /// Nummern, A–Z, Z–A. Die Zahlen stehen im Lauf-Protokoll (`MESSUNG …`). Der Abfrageplan
    /// (`EXPLAIN QUERY PLAN`) wird hier **nicht** belegt: Diese Datei hat dafür keine Hilfen, und
    /// SwiftData legt das erzeugte SQL nicht offen. Belegt ist allein die Laufzeit — eine ungedeckte
    /// Sortierung zeigte sich an der ersten Seite (alle 50.000 Zeilen müssten angefasst werden).
    @Test func liveOrdnungenInGrosserGruppe() throws {
        let fixture = try makeLargeStore(numbered: true)
        struct LiveFall {
            let label: String
            let order: LiveChannelSortOrder
            let numbers: Bool
        }
        let faelle = [
            LiveFall(label: "Anbieter-Reihenfolge", order: .playlist, numbers: false),
            LiveFall(label: "Anbieter-Reihenfolge mit Nummern", order: .playlist, numbers: true),
            LiveFall(label: "A-Z", order: .nameAsc, numbers: false),
            LiveFall(label: "Z-A", order: .nameDesc, numbers: false)
        ]
        for (gruppeName, groupTitle) in [("benannte Gruppe", Self.namedGroup), ("Ohne Gruppe", nil)] {
            for fall in faelle {
                let (label, order, numbers) = (fall.label, fall.order, fall.numbers)
                let erste = try measureLivePage(
                    fixture, groupTitle: groupTitle, order: order, offset: 0, usesChannelNumbers: numbers
                )
                let tief = try measureLivePage(
                    fixture, groupTitle: groupTitle, order: order, offset: 40_000, usesChannelNumbers: numbers
                )
                print("""
                    MESSUNG Live \(label) \(gruppeName): \
                    erste=\(String(format: "%.4f", erste.seconds))s \
                    tief=\(String(format: "%.4f", tief.seconds))s
                    """)
                #expect(erste.rows == 50 && tief.rows == 50, "\(label) \(gruppeName): unerwartete Seitengröße")
                #expect(
                    tief.seconds < Self.budget,
                    "\(label) \(gruppeName): tiefe Seite \(String(format: "%.3f", tief.seconds))s über Budget"
                )
            }
        }
    }

    /// **B-640: derselbe Beleg für die datumsgestützte Sortierung.** Sie hat einen eigenen Index
    /// mit zwei Sortierspalten (`providerAddedAt`, `importOrder`); ob SQLite beide daraus bedient
    /// oder je Seite die volle Treffermenge sortiert, ist der Formulierung wieder nicht anzusehen.
    /// Gemessen wird deshalb dasselbe wie oben: erste Seite gegen tiefen Offset.
    @Test func tieferOffsetBelegtDieIndexdeckungDerDatumssortierung() throws {
        let fixture = try makeLargeStore()
        for sort in [CatalogSortOrder.recentlyAdded, .oldestAdded] {
            let erste = try measurePage(
                fixture, groupTitle: Self.namedGroup, generation: fixture.active, offset: 0, sort: sort
            )
            let tief = try measurePage(
                fixture, groupTitle: Self.namedGroup, generation: fixture.active,
                offset: 40_000, sort: sort
            )
            print("""
                MESSUNG Datumssortierung \(sort.rawValue): \
                erste=\(String(format: "%.4f", erste.seconds))s \
                tief=\(String(format: "%.4f", tief.seconds))s
                """)
            #expect(erste.rows == 50 && tief.rows == 50, "\(sort.rawValue): unerwartete Seitengröße")
            #expect(
                tief.seconds < Self.budget,
                "\(sort.rawValue): tiefe Seite \(String(format: "%.3f", tief.seconds))s über Budget"
            )
        }
    }

    /// Die Kategorieliste liest die kleine Aggregat-Tabelle, hat aber seit B-612 eine Abfrage je
    /// Quelle statt einer über alle — hier belegt, dass das auch neben einem doppelten Kanalbestand
    /// nicht ins Gewicht fällt.
    @Test func kategorielisteBleibtBeiDoppeltemBestandImBudget() async throws {
        let fixture = try makeLargeStore()
        let meta = CachedSourceMeta(sourceID: fixture.sourceID, lastRefreshedAt: Date())
        meta.setActiveChannelGeneration(fixture.active, for: .live)
        fixture.context.insert(meta)
        fixture.context.insert(CachedChannelGroup(
            sourceID: fixture.sourceID, kind: .live, groupTitle: Self.namedGroup,
            channelCount: Self.rowsPerGeneration / 2, generation: fixture.active
        ))
        try fixture.context.save()

        let repo = ChannelCacheRepository.make(modelContainer: fixture.context.container)
        let start = ContinuousClock.now
        let summaries = try await repo.liveGroups(sourceIDs: [fixture.sourceID], locks: .off)
        let seconds = start.duration(to: .now).seconds
        print("MESSUNG Kategorieliste: \(String(format: "%.4f", seconds))s")
        #expect(summaries.count == 1)
        #expect(seconds < Self.budget, "\(String(format: "%.3f", seconds))s über Budget")
    }
}

private extension Duration {
    /// `Duration` in Sekunden — `components` liefert Sekunden und Attosekunden getrennt.
    var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
