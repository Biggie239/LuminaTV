import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Misst die SwiftData-Eigenschaft, auf der das gesamte EPG-Staging aus B-600 steht:
/// **Ist ein `modelContext.delete(model:where:)` Teil der `save()`-Transaktion oder nicht?**
///
/// Diese Frage entscheidet, ob „Marker setzen und alten Bestand räumen in einem `save()`" ein
/// unteilbarer Umschwenk ist oder nur so aussieht. Sie wird hier **gemessen** statt angenommen —
/// die Architekturprüfung hat auf genau dieser Aussage einen Totalverlust-Pfad in meinem ersten
/// Entwurf nachgewiesen, und eine falsche Annahme hätte den Umbau in die falsche Richtung gelenkt.
///
/// Der Test bleibt dauerhaft im Bestand: Ändert Apple dieses Verhalten, bricht er — und dann muss
/// die Umschwenk-Reihenfolge neu bewertet werden.
@Suite struct SwiftDataBulkDeleteSemanticsTests {

    @Test("Ein Bulk-Delete wirkt sofort auf dem Store und wird von rollback() NICHT zurückgenommen")
    func bulkDeleteIsNotPartOfTheSaveTransaction() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        context.insert(CachedProgramme(channelTvgID: "a", title: "Bestand", sourceID: sourceID))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<CachedProgramme>()) == 1)

        try context.delete(model: CachedProgramme.self, where: #Predicate { $0.sourceID == sourceID })
        context.rollback()

        let remaining = try context.fetchCount(FetchDescriptor<CachedProgramme>())
        #expect(remaining == 0, """
        Erwartet: Das Bulk-Delete ist NICHT rollback-bar (remaining == 0). Ist hier 1 zu sehen, \
        verhält SwiftData sich anders als beim Entwurf des B-600-Umschwenks gemessen — dann darf \
        die Reihenfolge „Marker zuerst, Räumen danach" neu bewertet werden.
        """)
    }

    /// Die Umkehrprobe: Eine gewöhnliche Feldänderung IST rollback-bar. Ohne diesen Gegentest wäre
    /// oben nicht auszuschließen, dass `rollback()` in dieser Konfiguration überhaupt nichts tut.
    @Test("Eine normale Feldänderung wird von rollback() sehr wohl zurückgenommen")
    func fieldChangeIsPartOfTheSaveTransaction() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .distantPast))
        try context.save()

        let descriptor = FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        let generation = UUID()
        try #require(context.fetch(descriptor).first).activeProgrammeGeneration = generation
        context.rollback()

        let reloaded = try #require(context.fetch(descriptor).first)
        #expect(reloaded.activeProgrammeGeneration == nil)
    }

    /// Die zweite Eigenschaft, auf die sich das Staging stützt: **Ein langlebiger `ModelContext`
    /// sieht Feldänderungen, die ein ANDERER Kontext gespeichert hat.**
    ///
    /// Vermutet war zunächst das Gegenteil (PR #232): Der über Importe hinweg
    /// gehaltene `ProgrammeStore` könnte einen veralteten Generations-Marker zurückbekommen und
    /// dauerhaft auf eine geräumte Generation filtern — ein leerer Programmführer bis zum Neustart.
    /// **Zweifach gemessen, nicht reproduzierbar:** einmal über den echten Lesepfad
    /// (`EPGStagingTests.longLivedStoreSeesTheNewGenerationAfterAnImport`) und einmal hier direkt auf
    /// einem **datei-gestützten** Store, wo getrennte Kontexte getrennte Caches haben.
    ///
    /// Deshalb steht hier KEIN vorsorglicher Umbau auf frische Kontexte: Ein Fix für ein Verhalten,
    /// das sich nicht zeigt, hätte eigenes Risiko ohne belegten Nutzen. Ändert Apple das Verhalten,
    /// bricht dieser Test — und dann ist der Umbau fällig.
    @Test("Ein langlebiger Kontext sieht Feldänderungen eines anderen Kontexts (datei-gestützt)")
    func longLivedContextSeesForeignFieldChanges() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("swiftdata-semantics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let config = ModelConfiguration(
            schema: ModelContainerFactory.fullSchema,
            url: directory.appendingPathComponent("semantics.store")
        )
        let container = try ModelContainer(for: ModelContainerFactory.fullSchema, configurations: config)
        let sourceID = UUID()

        let setup = ModelContext(container)
        setup.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .distantPast))
        try setup.save()

        let descriptor = FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })

        // Langlebiger Leser registriert den Datensatz — ohne diesen Schritt prüft der Test nichts.
        let reader = ModelContext(container)
        #expect(try #require(reader.fetch(descriptor).first).activeProgrammeGeneration == nil)

        let writer = ModelContext(container)
        let generation = UUID()
        try #require(writer.fetch(descriptor).first).activeProgrammeGeneration = generation
        try writer.save()

        let seen = try #require(reader.fetch(descriptor).first).activeProgrammeGeneration
        #expect(
            seen == generation,
            "veralteter Wert (gesehen: \(seen?.uuidString ?? "nil")) — dann wäre die Vermutung bestätigt"
        )
    }

    // MARK: - Die zweite Hälfte des Rollback-Beweises

    /// **Der Kern des schwersten Fehlers dieses PR.** Der Array-Schreibweg hatte keinen Fehlerpfad:
    /// Scheitert das Speichern des Markers, blieb die Feldänderung als **unbestätigte Änderung** im
    /// Kontext liegen — und der nächste beliebige Speichervorgang (etwa der Zeitstempel nach dem
    /// Import) hätte sie nachträglich doch festgeschrieben. Der bestehende Test oben prüft nur, dass
    /// `rollback()` den Wert **im Objekt** zurücksetzt. Hier fehlt die entscheidende Hälfte: dass ein
    /// **späteres** `save()` danach nichts mehr davon persistiert.
    @Test("Nach rollback() persistiert ein SPÄTERES save() die verworfene Feldänderung nicht")
    func rolledBackFieldChangeIsNotPersistedByALaterSave() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let alterMarker = UUID()

        context.insert(CachedSourceMeta(
            sourceID: sourceID, lastRefreshedAt: .distantPast, activeProgrammeGeneration: alterMarker
        ))
        try context.save()

        let descriptor = FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        try #require(context.fetch(descriptor).first).activeProgrammeGeneration = UUID()
        context.rollback()

        // Irgendein späterer, völlig unbeteiligter Schreibvorgang — im Produktivfall der
        // Aktualisierungs-Zeitstempel nach dem Import.
        try #require(context.fetch(descriptor).first).lastRefreshedAt = Date(timeIntervalSince1970: 5_000)
        try context.save()

        let reloaded = try #require(ModelContext(container).fetch(descriptor).first)
        #expect(
            reloaded.activeProgrammeGeneration == alterMarker,
            "der verworfene Marker darf durch einen späteren save() nicht doch noch festgeschrieben werden"
        )
        #expect(reloaded.lastRefreshedAt == Date(timeIntervalSince1970: 5_000), "der neue Wert schon")
    }

    /// Dieselbe Frage für den anderen Zweig: Legt der Umschwenk die Meta-Zeile **neu** an (Quelle
    /// hatte noch keine), ist die unbestätigte Änderung ein Insert statt einer Feldänderung.
    @Test("Nach rollback() persistiert ein SPÄTERES save() den verworfenen Insert nicht")
    func rolledBackInsertIsNotPersistedByALaterSave() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let andereQuelle = UUID()

        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .distantPast))
        context.rollback()

        // Späterer, unbeteiligter Schreibvorgang auf einer ANDEREN Quelle.
        context.insert(CachedSourceMeta(sourceID: andereQuelle, lastRefreshedAt: .now))
        try context.save()

        let verworfen = try ModelContext(container).fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(verworfen == 0, "die verworfene Zeile darf nicht durch einen späteren save() auftauchen")
    }
}
