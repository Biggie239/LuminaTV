import Foundation
import SwiftData
import IPTVModels

/// Räumt die Alt-Caches früherer Anreicherungen weg (B-822 PR 6; seit B-902 PR 8 vier Tabellen):
/// `CachedEnrichment` (Titel) und `CachedSeasonEnrichment` (Folgentexte) aus Version 1.1 sowie
/// `CachedTitleEnrichment` (Titel) und `CachedSeasonTitleEnrichment` (Folgentexte) der TheTVDB-
/// Versionen 1.2 bis 1.4.
///
/// **Warum es das braucht.** Seit 2.0 liest und schreibt niemand mehr diese vier Tabellen (2.0
/// nutzt `CachedTMDBTitle` und `CachedTMDBSeason`). Die Zeilen wären totes Gewicht im Speicher des
/// Geräts — bei großen Katalogen Zehntausende. Die Typen bleiben im Schema registriert
/// (Schemaänderungen bleiben additiv, ein Modelltyp wird nie entfernt); nur der **Inhalt** geht.
///
/// **Einmalig, idempotent, ohne Merker.** Der Lauf löscht, was da ist, und findet beim zweiten Mal
/// nichts mehr vor — das ist billiger und ehrlicher als ein „schon erledigt"-Wert, der selbst
/// gepflegt werden müsste. Niemand schreibt die Tabellen noch, ein Wiederauffüllen gibt es also nicht.
///
/// **Gedeckelt und in Seiten.** Eine Seite sind `pageSize` Zeilen, gespeichert wird je Seite; zwischen
/// zwei Seiten gibt der Lauf die Ausführung ab. Mehr als `maxPagesPerRun` Seiten räumt ein einzelner
/// Lauf nicht — den Rest erledigt der nächste Start. So blockiert er weder den Start noch hält er
/// einen langen Schreibvorgang offen. Als `@ModelActor` läuft er nie auf dem Hauptthread.
///
/// **Reset-fest.** Jede Seite speichert über `saveUnlessResetting()`: Läuft gerade ein App-Reset,
/// wirft der Lauf (und rollt die Seite zurück), statt in dessen Löschung hineinzuschreiben. Der Reset
/// löscht alle vier Tabellen ohnehin selbst (`AppResetCoverage`).
@ModelActor
public actor LegacyEnrichmentPurge {
    /// Zeilen je Seite — so viele werden geladen, gelöscht und mit einem `save()` festgeschrieben.
    public static let pageSize = 500
    /// Obergrenze der Seiten je Lauf: 40 × 500 = 20 000 Zeilen. Der Rest folgt beim nächsten Start.
    public static let maxPagesPerRun = 40

    /// Was ein Lauf getan hat — für Tests und das Protokoll.
    public struct Outcome: Sendable, Equatable {
        public let deletedRows: Int
        /// `true`, wenn der Deckel gegriffen hat und noch Zeilen stehen könnten.
        public let reachedPageLimit: Bool
    }

    /// Löscht die Zeilen der vier Alt-Tabellen seitenweise.
    ///
    /// **Nachbedingung:** Kehrt der Lauf mit `reachedPageLimit == false` zurück, ist keine Zeile
    /// der vier Tabellen mehr da. Andere Tabellen bleiben unberührt — gelöscht wird nur über die
    /// Typen `CachedEnrichment`, `CachedSeasonEnrichment`, `CachedTitleEnrichment` und
    /// `CachedSeasonTitleEnrichment`; der Deckel gilt gemeinsam für alle vier.
    ///
    /// - Throws: Was `saveUnlessResetting()` wirft (laufender Reset) oder der Speicher. Bereits
    ///   festgeschriebene Seiten bleiben gelöscht; der nächste Lauf macht dort weiter.
    @discardableResult
    public func run(
        pageSize: Int = LegacyEnrichmentPurge.pageSize,
        maxPages: Int = LegacyEnrichmentPurge.maxPagesPerRun
    ) async throws -> Outcome {
        precondition(pageSize > 0 && maxPages > 0, "Seitengröße und Seitendeckel müssen positiv sein")
        var deleted = 0
        var pages = 0

        // Die Reihenfolge der Tabellen ist ohne Bedeutung, nur fest.
        for table in Table.allCases {
            while true {
                if pages >= maxPages { return Outcome(deletedRows: deleted, reachedPageLimit: true) }
                let removed = try purgePage(of: table, limit: pageSize)
                guard removed > 0 else { break }
                deleted += removed
                pages += 1
                await Task.yield()
            }
        }
        return Outcome(deletedRows: deleted, reachedPageLimit: false)
    }

    private enum Table: CaseIterable {
        case seasons
        case titles
        case seasonTitles
        case titleTitles
    }

    private func purgePage(of table: Table, limit: Int) throws -> Int {
        switch table {
        case .seasons: try purgeSeasonPage(limit)
        case .titles: try purgeTitlePage(limit)
        case .seasonTitles: try deleteAndSave(try fetchPage(CachedSeasonTitleEnrichment.self, limit))
        case .titleTitles: try deleteAndSave(try fetchPage(CachedTitleEnrichment.self, limit))
        }
    }

    private func purgeTitlePage(_ limit: Int) throws -> Int {
        var descriptor = FetchDescriptor<CachedEnrichment>()
        descriptor.fetchLimit = limit
        return try deleteAndSave(try modelContext.fetch(descriptor))
    }

    private func purgeSeasonPage(_ limit: Int) throws -> Int {
        var descriptor = FetchDescriptor<CachedSeasonEnrichment>()
        descriptor.fetchLimit = limit
        return try deleteAndSave(try modelContext.fetch(descriptor))
    }

    private func fetchPage<Row: PersistentModel>(_ type: Row.Type, _ limit: Int) throws -> [Row] {
        var descriptor = FetchDescriptor<Row>()
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor)
    }

    private func deleteAndSave<Row: PersistentModel>(_ rows: [Row]) throws -> Int {
        guard !rows.isEmpty else { return 0 }
        for row in rows {
            modelContext.delete(row)
        }
        // Zwischen Entscheidung (Zeilen gelesen) und Schreiben liegt kein `await`.
        try modelContext.saveUnlessResetting()
        return rows.count
    }
}
