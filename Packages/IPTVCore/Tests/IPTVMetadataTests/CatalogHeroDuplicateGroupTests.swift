import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVMetadata

/// B-782 — **Das vollständige Eingabe-Alphabet für „eine Stream-Adresse, mehrere Kategorien"**.
///
/// **Warum diese Datei so aussieht.** An genau diesem Mechanismus sind dreimal
/// hintereinander Fehler entstanden, jeder als Folge der vorigen Korrektur: erst die getrennten
/// Konsistenzklammern, dann die Materialisierung ohne Gruppe, dann die Dublettenreduktion vor dem
/// Nutzerfilter. Einzelfälle nachzureichen hat den Kreis jedes Mal nur weitergedreht. Deshalb steht
/// hier nicht der jeweils gemeldete Fall, sondern die AUFZÄHLUNG aller Eingaben, die dieser
/// Mechanismus kennt — sichtbar/ausgeblendet × eine/zwei/drei Gruppen × Datum/Position.
///
/// Die Tests laufen über beide Schichten zusammen (`RecentAdditionsScanner` → `CatalogHeroSelection`),
/// weil der Fehler jedes Mal an der Naht saß und keine Schicht ihn allein zeigen konnte.
///
/// **Die Regel, die sie gemeinsam festschreiben:** Der Scan liefert konkrete Zeilen in Rangfolge und
/// entscheidet nichts über Sichtbarkeit. Die Auswahl blendet zuerst die Kategorien des Nutzers aus
/// und behält danach die beste **verbleibende** Fassung je Adresse. Ein Titel bekommt einen Platz;
/// welchen Fassung das ist, entscheidet nie die Datenbankreihenfolge.
@Suite("Katalog-Kopf · eine Adresse in mehreren Kategorien")
@MainActor
struct CatalogHeroDuplicateGroupTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Eine Fassung desselben Titels — Kategorie, Alter und Playlist-Position gebündelt, weil ihr
    /// Zusammenspiel entscheidet, welche Zeile gewinnt.
    private struct Fassung {
        let name: String
        let group: String
        let daysAgo: Double
        let importOrder: Int

        init(_ name: String, group: String, daysAgo: Double, importOrder: Int = 0) {
            self.name = name
            self.group = group
            self.daysAgo = daysAgo
            self.importOrder = importOrder
        }
    }

    /// Legt eine M3U-Quelle an, in der ALLE Fassungen dieselbe Stream-Adresse tragen — in der
    /// übergebenen Reihenfolge eingefügt, damit ein Test die Datenbankreihenfolge gezielt gegen die
    /// erwartete Rangfolge stellen kann.
    private func quelle(_ fassungen: [Fassung]) throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        let context = container.mainContext
        let source = Source(kind: .m3uURL, displayName: "Test")
        source.id = sourceID
        context.insert(source)
        for fassung in fassungen {
            let channel = CachedChannel(
                streamID: "doppelt", name: fassung.name, groupTitle: fassung.group,
                kind: .vod, sourceID: sourceID
            )
            channel.firstSeenAt = now.addingTimeInterval(-fassung.daysAgo * 24 * 3600)
            channel.importOrder = fassung.importOrder
            context.insert(channel)
        }
        try context.save()
        return (container, sourceID)
    }

    /// Scan und Auswahl in einem Durchgang — so, wie der Kopf sie später aufruft.
    private func kandidaten(
        _ fassungen: [Fassung], ausgeblendet: Set<String> = []
    ) async throws -> [CatalogHeroCandidate] {
        let (container, sourceID) = try quelle(fassungen)
        let scanner = RecentAdditionsScanner.make(modelContainer: container)
        let recent = try await scanner.recentAdditions(kind: .vod, sourceID: sourceID, now: now)
        return CatalogHeroSelection.rank(
            trending: [], recent: recent,
            isGroupHidden: { ausgeblendet.contains($0 ?? "") }, now: now
        )
    }

    // MARK: - Eine Kategorie

    @Test("① Eine sichtbare Kategorie: der Titel steht im Kopf")
    func eineSichtbareKategorie() async throws {
        let kandidaten = try await kandidaten([Fassung("Film", group: "Action", daysAgo: 2)])

        #expect(kandidaten.map(\.groupTitle) == ["Action"])
    }

    @Test("② Eine ausgeblendete Kategorie: der Titel faellt")
    func eineAusgeblendeteKategorie() async throws {
        let kandidaten = try await kandidaten(
            [Fassung("Film", group: "Erwachsene", daysAgo: 2)], ausgeblendet: ["Erwachsene"]
        )

        #expect(kandidaten.isEmpty)
    }

    // MARK: - Zwei Kategorien

    @Test("③ Beide sichtbar: ein Platz, und zwar die bestgerankte Fassung")
    func beideSichtbar() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (alt)", group: "Klassiker", daysAgo: 20),
            Fassung("Film (neu)", group: "Action", daysAgo: 2)
        ])

        #expect(kandidaten.count == 1)
        #expect(kandidaten.first?.groupTitle == "Action")
        #expect(kandidaten.first?.title == "Film (neu)")
    }

    @Test("④ Gewinner sichtbar, Zweitfassung ausgeblendet: der Gewinner bleibt")
    func gewinnerSichtbarZweitfassungAusgeblendet() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (versteckt)", group: "Erwachsene", daysAgo: 20, importOrder: 9),
            Fassung("Film (sichtbar)", group: "Action", daysAgo: 2)
        ], ausgeblendet: ["Erwachsene"])

        #expect(kandidaten.count == 1)
        #expect(kandidaten.first?.groupTitle == "Action")
        #expect(kandidaten.first?.title == "Film (sichtbar)")
        #expect(kandidaten.first?.pot == .recent)
    }

    /// Eine ausgeblendete Kategorie darf einer sichtbaren keinen Inhalt
    /// wegnehmen: Der Nutzer hat eine Kategorie versteckt, nicht diesen Film. Vorher gewann die
    /// ausgeblendete Zeile die Dublettenreduktion im Scan und riss die sichtbare mit.
    @Test("⑤ Gewinner ausgeblendet, Zweitfassung sichtbar: die sichtbare rueckt nach")
    func gewinnerAusgeblendetZweitfassungSichtbar() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (versteckt)", group: "Erwachsene", daysAgo: 2),
            Fassung("Film (sichtbar)", group: "Action", daysAgo: 20, importOrder: 9)
        ], ausgeblendet: ["Erwachsene"])

        #expect(kandidaten.count == 1)
        #expect(kandidaten.first?.groupTitle == "Action")
        #expect(kandidaten.first?.title == "Film (sichtbar)")
    }

    @Test("⑥ Beide ausgeblendet: der Titel faellt wirklich")
    func beideAusgeblendet() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (a)", group: "Erwachsene", daysAgo: 2),
            Fassung("Film (b)", group: "Trash", daysAgo: 20)
        ], ausgeblendet: ["Erwachsene", "Trash"])

        #expect(kandidaten.isEmpty)
    }

    // MARK: - Drei Kategorien

    /// Die Reduktion greift auf die beste **verbleibende** Fassung, nicht auf die beste überhaupt —
    /// und der Titel belegt trotzdem nur einen Platz.
    @Test("⑦ Drei Kategorien, zwei ausgeblendet: die beste verbleibende gewinnt")
    func dreiKategorienZweiAusgeblendet() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (versteckt A)", group: "Erwachsene", daysAgo: 1),
            Fassung("Film (versteckt B)", group: "Trash", daysAgo: 3),
            Fassung("Film (sichtbar)", group: "Action", daysAgo: 10, importOrder: 5)
        ], ausgeblendet: ["Erwachsene", "Trash"])

        #expect(kandidaten.count == 1)
        #expect(kandidaten.first?.groupTitle == "Action")
        #expect(kandidaten.first?.title == "Film (sichtbar)")
    }

    /// Zwei sichtbare unter drei: die jüngere der beiden sichtbaren gewinnt, die ausgeblendete
    /// dazwischen ändert daran nichts.
    @Test("⑧ Drei Kategorien, eine ausgeblendet: die juengere sichtbare gewinnt")
    func dreiKategorienEineAusgeblendet() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (versteckt)", group: "Erwachsene", daysAgo: 1),
            Fassung("Film (alt)", group: "Klassiker", daysAgo: 30),
            Fassung("Film (neu)", group: "Action", daysAgo: 3)
        ], ausgeblendet: ["Erwachsene"])

        #expect(kandidaten.count == 1)
        #expect(kandidaten.first?.groupTitle == "Action")
        #expect(kandidaten.first?.title == "Film (neu)")
    }

    // MARK: - Gleichstand

    /// Bei gleichem Datum trägt die Playlist-Position, und bei M3U steht „vorn" für „neu". Auch das
    /// darf nicht die Datenbank entscheiden — die Verliererzeile wird deshalb zuerst eingefügt.
    @Test("⑨ Gleiches Datum: die Playlist-Position entscheidet, nicht die Datenbank")
    func gleichesDatumPositionEntscheidet() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (hinten)", group: "Hinten", daysAgo: 3, importOrder: 77),
            Fassung("Film (vorn)", group: "Vorn", daysAgo: 3, importOrder: 1)
        ])

        #expect(kandidaten.map(\.groupTitle) == ["Vorn"])
    }

    /// Gleichstand UND die Gewinnerposition ausgeblendet — die Kombination der beiden vorigen Fälle.
    @Test("⑩ Gleiches Datum und Gewinnerposition ausgeblendet: die naechste sichtbare gewinnt")
    func gleichesDatumGewinnerAusgeblendet() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (vorn)", group: "Erwachsene", daysAgo: 3, importOrder: 1),
            Fassung("Film (hinten)", group: "Action", daysAgo: 3, importOrder: 77)
        ], ausgeblendet: ["Erwachsene"])

        #expect(kandidaten.map(\.groupTitle) == ["Action"])
    }

    // MARK: - Anbieterseitige Ausblendung

    /// Die Ausblendung des ANBIETERS (`##`) ist eine andere Sache als die des Nutzers: Sie greift
    /// schon im Scan, der Kandidat entsteht gar nicht erst. Hier steht sie, damit die beiden
    /// Mechanismen nicht eines Tages verwechselt werden.
    @Test("⑪ Vom Anbieter ausgeblendete Kategorie faellt schon im Scan")
    func anbieterAusblendungFaelltImScan() async throws {
        let kandidaten = try await kandidaten([
            Fassung("Film (intern)", group: "## INTERN", daysAgo: 1),
            Fassung("Film (sichtbar)", group: "Action", daysAgo: 20)
        ])

        #expect(kandidaten.count == 1)
        #expect(kandidaten.first?.groupTitle == "Action")
    }
}
