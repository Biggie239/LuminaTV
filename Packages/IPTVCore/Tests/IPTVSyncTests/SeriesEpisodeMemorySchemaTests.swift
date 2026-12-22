import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Registrierung und Migrationssicherheit von `CachedSeriesEpisodeMemory` in
/// `ModelContainerFactory` (B-726, PR 1). Zwei Nachweise: Der Typ ist rein lokal (Regeln 3/5 —
/// nie über CloudKit), und ein Bestands-Store öffnet nach der additiven Erweiterung weiterhin
/// klaglos mit intaktem Altbestand — der eigentliche Risikopunkt eines neuen Modells.
@Suite struct SeriesEpisodeMemorySchemaTests {

    /// Rein lokal, nie in `syncedTypes` — eine Beobachtung über den Katalogstand EINER Quelle auf
    /// EINEM Gerät wäre auf einem zweiten Gerät eine eingeschleppte Falschannahme (Typ-Doku).
    @Test func seriesEpisodeMemoryIsLocalOnly() {
        let localIdentifiers = Set(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) })
        let syncedIdentifiers = Set(ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) })

        #expect(localIdentifiers.contains(ObjectIdentifier(CachedSeriesEpisodeMemory.self)))
        #expect(
            syncedIdentifiers.contains(ObjectIdentifier(CachedSeriesEpisodeMemory.self)) == false
        )
    }

    /// Die B-726-Erweiterung fügt nur eine leere lokale Tabelle hinzu — für Bestandsinstallationen
    /// also eine Lightweight-Migration. Belegt wird beides: Der Bestand kommt unverändert zurück,
    /// und der neue Typ ist danach benutzbar.
    @Test func anExistingLocalStoreOpensAfterAddingSeriesEpisodeMemory() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "local.store")

        let oldTypes = ModelContainerFactory.localTypes.filter {
            ObjectIdentifier($0) != ObjectIdentifier(CachedSeriesEpisodeMemory.self)
        }
        let oldSchema = Schema(oldTypes)
        do {
            let container = try ModelContainer(
                for: oldSchema, configurations: ModelConfiguration(schema: oldSchema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
            try context.save()
        }

        let newSchema = ModelContainerFactory.localSchema
        let container = try ModelContainer(
            for: newSchema, configurations: ModelConfiguration(schema: newSchema, url: storeURL)
        )
        let context = ModelContext(container)

        let channels = try context.fetch(FetchDescriptor<CachedChannel>())
        #expect(channels.map(\.streamID) == ["existing-channel"])
        // Die neue Tabelle kommt leer an — ein Bestandsgerät hat noch nie eine Erinnerung angelegt.
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>()) == 0)

        context.insert(CachedSeriesEpisodeMemory(
            sourceID: UUID(), episodeIdentity: "digest", seriesKey: "s1", lastSeenAt: .now
        ))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>()) == 1)
    }
}
