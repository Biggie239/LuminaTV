import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Registrierung und Migrationssicherheit von `DownloadedMedia` in `ModelContainerFactory`
/// (B-624, PR 2). Zwei Nachweise: Der Typ ist rein lokal (Regel 5 — nie über CloudKit), und ein
/// Bestands-Store öffnet nach der additiven Erweiterung weiterhin klaglos mit intakten Altdaten.
@Suite struct DownloadSchemaTests {

    private func assertPersistedFallback(
        in schema: Schema,
        storeURL: URL,
        rowID: UUID,
        attemptID: UUID
    ) throws {
        let reopened = try ModelContainer(
            for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL)
        )
        let context = ModelContext(reopened)
        let alias = try #require(context.fetch(FetchDescriptor<DownloadAttemptAlias>()).first)
        #expect(alias.downloadID == rowID)
        #expect(alias.attemptID == attemptID)
        #expect(alias.resumeStatus == .downloading)
        #expect(alias.resumeKeepsAttempt)
        #expect(alias.cellularSynthesized)
        #expect(alias.cellularStalled)
        #expect(alias.failureReason == .timedOut)
        #expect(alias.awaitsTerminalEvent == false)
        #expect(alias.stagedFileArrived == false)
    }

    /// `localTypes` enthält `DownloadedMedia`, `syncedTypes` NICHT — sonst würde eine Datei, die es
    /// nur auf diesem Gerät gibt, als Zeile über CloudKit auf ein anderes wandern.
    @Test func downloadedMediaIsLocalOnly() {
        let localIdentifiers = Set(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) })
        let syncedIdentifiers = Set(ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) })

        #expect(localIdentifiers.contains(ObjectIdentifier(DownloadedMedia.self)))
        #expect(syncedIdentifiers.contains(ObjectIdentifier(DownloadedMedia.self)) == false)
    }

    /// Die Altversuche gehören zur gerätelokalen Datei, nie in CloudKit.
    @Test func downloadAttemptAliasesAreLocalOnly() {
        let localIdentifiers = Set(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) })
        let syncedIdentifiers = Set(ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) })

        #expect(localIdentifiers.contains(ObjectIdentifier(DownloadAttemptAlias.self)))
        #expect(syncedIdentifiers.contains(ObjectIdentifier(DownloadAttemptAlias.self)) == false)
    }

    /// Simuliert exakt die Migration, die Bestandsinstallationen durchlaufen: Der lokale Store
    /// existiert bereits mit der ALTEN Typliste (ohne `DownloadedMedia`) und trägt eine
    /// Bestandszeile eines Cache-Typs. Danach wird dieselbe Datei mit der NEUEN Liste geöffnet —
    /// additiv, keine Änderung an einem Bestandstyp, also eine Lightweight-Migration.
    @Test func anExistingLocalStoreOpensAfterAddingDownloadedMedia() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "local.store")

        // Die damalige Liste: noch ohne Download-Zeile und ohne die erst später hinzugekommene
        // Alias-Tabelle. Der zweite Migrationstest unten prüft anschließend genau den Zwischenschritt
        // mit `DownloadedMedia`, aber ohne `DownloadAttemptAlias`.
        let oldTypes = ModelContainerFactory.localTypes.filter {
            let identifier = ObjectIdentifier($0)
            return identifier != ObjectIdentifier(DownloadedMedia.self)
                && identifier != ObjectIdentifier(DownloadAttemptAlias.self)
        }
        let oldSchema = Schema(oldTypes)
        do {
            // Eigener Geltungsbereich: Der Store muss geschlossen sein, bevor er unten mit der
            // neuen Liste erneut geöffnet wird.
            let container = try ModelContainer(
                for: oldSchema, configurations: ModelConfiguration(schema: oldSchema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(CachedChannel(streamID: "existing-channel", name: "Bestandskanal"))
            try context.save()
        }

        // Dieselbe Datei, jetzt mit der NEUEN Liste (inklusive `DownloadedMedia`) geöffnet.
        let newSchema = ModelContainerFactory.localSchema
        let container = try ModelContainer(
            for: newSchema, configurations: ModelConfiguration(schema: newSchema, url: storeURL)
        )
        let context = ModelContext(container)

        let channels = try context.fetch(FetchDescriptor<CachedChannel>())
        #expect(channels.map(\.streamID) == ["existing-channel"])

        context.insert(DownloadedMedia(
            streamID: "movie-1", sourceID: UUID(), kind: .vod, displayTitle: "Film"
        ))
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<DownloadedMedia>()) == 1)
    }

    /// Die B-641-Erweiterung fügt nur eine lokale Tabelle hinzu. Die bestehende Download-Zeile
    /// und ihre aktuelle Kennung müssen beim Öffnen desselben Stores unverändert bleiben.
    @Test func anExistingDownloadStoreOpensAfterAddingAttemptAliases() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "downloads.store")
        let attemptID = UUID()

        let oldTypes = ModelContainerFactory.localTypes.filter {
            ObjectIdentifier($0) != ObjectIdentifier(DownloadAttemptAlias.self)
        }
        let oldSchema = Schema(oldTypes)
        let rowID: UUID
        do {
            let container = try ModelContainer(
                for: oldSchema, configurations: ModelConfiguration(schema: oldSchema, url: storeURL)
            )
            let context = ModelContext(container)
            let media = DownloadedMedia(
                streamID: "movie-before-aliases", sourceID: UUID(), kind: .vod,
                displayTitle: "Bestandsfilm"
            )
            media.currentAttemptID = attemptID
            media.status = .preparing
            rowID = media.id
            context.insert(media)
            try context.save()
        }

        let newSchema = ModelContainerFactory.localSchema
        do {
            let container = try ModelContainer(
                for: newSchema,
                configurations: ModelConfiguration(schema: newSchema, url: storeURL)
            )
            let context = ModelContext(container)
            let rows = try context.fetch(FetchDescriptor<DownloadedMedia>())

            #expect(rows.count == 1)
            #expect(rows[0].id == rowID)
            #expect(rows[0].currentAttemptID == attemptID)
            #expect(rows[0].status == .preparing)
            #expect(try context.fetchCount(FetchDescriptor<DownloadAttemptAlias>()) == 0)

            context.insert(DownloadAttemptAlias(
                downloadID: rowID, attemptID: attemptID, resumeStatus: .downloading,
                cellularSynthesized: true, cellularStalled: true,
                failureReason: .timedOut
            ))
            try context.save()
        }

        // Die Fallback-Marke ist Teil der Kaltstart-Zusage, nicht bloß Kontextspeicher.
        try assertPersistedFallback(
            in: newSchema, storeURL: storeURL, rowID: rowID, attemptID: attemptID
        )
    }

    /// **Der Rückbau des Synthese-Merkers ist selbst eine Migration** (B-719 PR 2, ADR 0004).
    ///
    /// Simuliert die Gegenrichtung von `anExistingDownloadStoreOpensAfterAddingSynthesisAffinities`
    /// (bis PR 2 hier): Der Store existiert mit der ALTEN Typliste — **inklusive**
    /// `DownloadSynthesisAffinity` und einer echten, gefüllten Zeile —, wird geschlossen und danach
    /// mit der NEUEN Liste (ohne den Typ) erneut geöffnet. Nur eine leere Tabelle zu entfernen wäre
    /// kein Beleg; erst eine tatsächlich befüllte Tabelle zeigt, dass SwiftData die Spalte beim
    /// Öffnen mit der schlankeren Liste klaglos fallen lässt, statt den Store abzuweisen.
    @Test func anExistingDownloadStoreOpensAfterRemovingSynthesisAffinities() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "downloads.store")

        let oldTypes = ModelContainerFactory.localTypes + [DownloadSynthesisAffinity.self]
        let oldSchema = Schema(oldTypes)
        let rowID: UUID
        do {
            let container = try ModelContainer(
                for: oldSchema, configurations: ModelConfiguration(schema: oldSchema, url: storeURL)
            )
            let context = ModelContext(container)
            let media = DownloadedMedia(
                streamID: "movie-before-removing-affinities", sourceID: UUID(), kind: .vod,
                displayTitle: "Bestandsfilm"
            )
            media.status = .completed
            rowID = media.id
            context.insert(media)
            // Die entscheidende Zeile: Der Bestands-Store trägt einen echten Merker, nicht nur
            // eine leere Tabelle.
            context.insert(DownloadSynthesisAffinity(sourceID: UUID(), lastHelpedAt: .now))
            try context.save()
        }

        let newSchema = ModelContainerFactory.localSchema
        let container = try ModelContainer(
            for: newSchema, configurations: ModelConfiguration(schema: newSchema, url: storeURL)
        )
        let context = ModelContext(container)

        let rows = try context.fetch(FetchDescriptor<DownloadedMedia>())
        #expect(rows.count == 1)
        #expect(rows[0].id == rowID)
        #expect(rows[0].status == .completed)
    }
}

/// **Nachbildung des in PR 2 entfernten `DownloadSynthesisAffinity`**, ausschließlich für den
/// Rückbau-Migrationstest oben.
///
/// Der echte Typ ist mit PR 2 aus der Produktion verschwunden; um die Migration trotzdem an einem
/// wirklich befüllten Bestands-Store zu belegen (statt nur an einer leeren Tabelle), braucht der
/// Test sein eigenes, feldidentisches Double — derselbe Zweck wie die Grabstein-Typen, die
/// `ResetWriteCoverage` für bereits abgelöste Modelle führt.
@Model
final class DownloadSynthesisAffinity {
    /// **Der Index gehört zur Nachbildung**: Ohne ihn legte der
    /// Test einen Alt-Store an, den es so nie gab — und belegte damit die Migration einer ähnlich
    /// aussehenden, aber nicht der tatsächlichen Tabelle. Wortgleich der Index des entfernten
    /// Produktivmodells.
    #Index<DownloadSynthesisAffinity>([\.sourceID])

    var sourceID: UUID = UUID()
    var lastHelpedAt: Date = Date.distantPast

    init(sourceID: UUID, lastHelpedAt: Date) {
        self.sourceID = sourceID
        self.lastHelpedAt = lastHelpedAt
    }
}
