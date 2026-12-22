import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-616 — eine Quelle wird gelöscht, während sie gerade aktualisiert wird.
///
/// **Warum hier keine weitere Sperre steht.** Die Löschung verletzt keine Regel: Sie läuft
/// ordentlich unter dem `SourceWriteGate`, reiht sich sauber ein und ist fertig, bevor die nächste
/// Import-Stufe das freigewordene Tor betritt. Genau deshalb konnte die EPG-Stufe danach eine
/// **komplette Generation** für eine bereits gelöschte Quelle schreiben — bei sechsstelligen
/// Beständen mehrere hundert Megabyte.
///
/// **Präzisierung mit B-612 PR 2:** Die Zusage lautet „eine SPÄTERE Stufe schreibt nichts mehr",
/// nicht „am Ende liegt kein einziger Cache-Rest herum". Was eine **abgeschlossene** Stufe vor der
/// Löschung geschrieben hat, bleibt liegen — die Kanalzeilen tun das seit jeher, und seit der
/// Katalog-Umschwenk am Ende der Kanalstufe die Marker setzt, gehört die `CachedSourceMeta`-Zeile
/// zur selben Kategorie. Der lokale Löschweg räumt beides mit (`removeAll`); die rohe Löschung
/// dieses Tests stellt bewusst den **Sync-Löschweg** nach, bei dem ein anderes Gerät nur die
/// `Source`-Zeile entfernt und der lokale Cache als Ganzes verwaist zurückbleibt — eine
/// vorbestehende, von diesem PR unberührte Lücke.
///
/// **Und es heilt nie:** Verwaiste Generationen räumt erst der nächste Import DIESER Quelle, und
/// der kommt für eine gelöschte nicht mehr. Sichtbar ist nichts davon — es ist reiner Plattenplatz
/// auf Dauer.
///
/// Produktentscheid des Users: Die Aktualisierung **hört leise auf**. Kein Fehler, keine Meldung —
/// die Quelle ist ja weg.
@Suite struct SourceDeletionDuringImportTests {
    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(
            id: UUID(), kind: .m3uURL, displayName: "M3U-Quelle",
            credentialRef: UUID(), createdAt: Date()
        )
    }

    private let playlist = """
    #EXTM3U
    #EXTINF:-1 tvg-id="das.de",Das Erste
    http://host/stream/1.ts
    """

    /// Der Kernfall: Die Löschung fällt zwischen Kanal- und EPG-Stufe. Ohne die Lebensdauer-Prüfung
    /// schriebe die EPG-Stufe danach eine vollständige Generation für eine Quelle, die es nicht
    /// mehr gibt.
    ///
    /// Deterministisch ohne Uhr: Die Löschung passiert im Fortschritts-Callback, genau wenn die
    /// Kanal-Stufe abgeschlossen gemeldet wird.
    @Test func aDeletionBetweenTheStagesStopsTheImportQuietly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)

        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(self.playlist.utf8) },
            store: store, cache: cache
        )

        let sourceID = source.id
        // Ohne diese Kontrolle prüfte der Test nichts: Griffe die Löschung im Callback nicht,
        // liefe der Import einfach durch und der Test schlüge aus dem falschen Grund fehl.
        let deleted = DeletionRecorder()
        await #expect(throws: ImportError.self) {
            _ = try await importer.import(source) { event in
                guard case .stageCompleted(.channels, _) = event else { return }
                // Der Nutzer löscht die Quelle in einem anderen Fenster — genau jetzt.
                //
                // Synchron und nicht über den Aktor: Der Callback ist synchron, und ein `Task`
                // hier machte den Test von der Einplanung abhängig — die Löschung könnte erst
                // NACH der Prüfung ankommen. Der Effekt auf den Store ist derselbe.
                let context = ModelContext(container)
                let rows = (try? context.fetch(
                    FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
                )) ?? []
                for row in rows { context.delete(row) }
                try? context.save()
                deleted.mark(rows.count)
            }
        }

        #expect(deleted.removedRows == 1, "die Löschung im Callback hat wirklich gegriffen")
        try erwarteKeinenNachlaufFuerGeloeschteQuelle(container: container, sourceID: sourceID)
    }

    /// Die Nachbedingung als eigener Helfer: Sie ist inzwischen länger als der Test selbst, und
    /// getrennt lässt sich beim Lesen leichter unterscheiden, was der Test HERSTELLT und was er
    /// ZUSICHERT.
    ///
    /// **Schärfer als die frühere Erwartung „gar keine Meta-Zeile".** Die Zeile selbst ist ein
    /// legitimes Überbleibsel der VOR der Löschung abgeschlossenen Kanalstufe (siehe Suite-Doku).
    /// Geprüft wird deshalb, was danach NICHT mehr passiert sein darf: kein EPG-Marker und kein
    /// „erfolgreich aktualisiert"-Zeitstempel.
    ///
    /// Über einen FRISCHEN Kontext: Ein vorher erzeugter Repository-Aktor hält seinen eigenen,
    /// langlebigen Kontext und sähe die Löschung nicht.
    private func erwarteKeinenNachlaufFuerGeloeschteQuelle(
        container: ModelContainer, sourceID: UUID
    ) throws {
        let context = ModelContext(container)
        #expect(
            try context.fetchCount(
                FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
            ) == 0,
            "die Quelle ist wirklich gelöscht"
        )
        #expect(
            try context.fetchCount(
                FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
            ) == 0,
            "kein Programmführer für eine gelöschte Quelle"
        )
        let meta = try context.fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        )
        #expect(
            meta.allSatisfy { $0.activeProgrammeGeneration == nil },
            "die EPG-Stufe hat keinen Marker gesetzt"
        )
        #expect(
            meta.allSatisfy { $0.lastRefreshedAt == CachedSourceMeta.neverRefreshed },
            "der Import hat sich nicht als erfolgreich abgeschlossen verewigt"
        )
    }

    /// Gegenprobe: Existiert die Quelle noch, ändert die Prüfung nichts — der Import läuft
    /// vollständig durch. Ohne diesen Test bliebe offen, ob die Prüfung einfach immer abbricht.
    @Test func anExistingSourceImportsAsBefore() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)

        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in Data(self.playlist.utf8) },
            store: store, cache: cache
        )

        let summary = try await importer.import(source)
        #expect(summary.channelCount == 1)
    }

    /// Ist die Quelle schon vor dem Start weg, beginnt der Import gar nicht erst — statt eine
    /// Playlist zu laden, die niemand mehr braucht.
    @Test func anAlreadyDeletedSourceIsNotImportedAtAll() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        // Bewusst NICHT angelegt.

        let requested = RequestFlag()
        let store = InMemoryCredentialStore()
        try store.save(
            credentialRef: try #require(source.credentialRef),
            secret: Data("https://provider.example/playlist.m3u".utf8)
        )
        let importer = SourceImporter(
            transport: HTTPTransport { _ in
                requested.mark()
                return Data(self.playlist.utf8)
            },
            store: store, cache: cache
        )

        await #expect(throws: ImportError.self) { _ = try await importer.import(source) }
        #expect(requested.wasRequested == false, "es wurde nicht einmal geladen")
    }

    /// **Der Fall, den die erste Fassung offenließ.** Die Löschung läuft
    /// VOLLSTÄNDIG durch, während der Import noch einen Feed lädt. Eine Prüfung vor dem Laden war
    /// da längst positiv beantwortet; erst die Prüfung IM Schreibweg, unter dem Quellen-Tor,
    /// verhindert die verwaisten Zeilen.
    @Test func aProgrammeWriteAfterACompletedDeletionIsRefused() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        // Erst ein normaler Schreibvorgang — damit steht fest, dass es ohne Löschung ginge.
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: "das.de", title: "Vorher",
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 2_000)
            )
        ])

        // Die Löschung läuft komplett durch (Zeile weg, Cache geräumt) …
        let context = ModelContext(container)
        for row in try context.fetch(
            FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
        ) { context.delete(row) }
        try context.save()
        try await cache.removeAll(sourceID: sourceID)

        // … und erst DANACH kommt der verspätete Schreibvorgang des noch laufenden Imports an.
        await #expect(throws: ImportError.self) {
            try await cache.replaceProgrammes(sourceID: sourceID, [
                CachedProgrammeDTO(
                    channelTvgID: "das.de", title: "Zu spät",
                    start: Date(timeIntervalSince1970: 3_000), stop: Date(timeIntervalSince1970: 4_000)
                )
            ])
        }

        let after = ModelContext(container)
        #expect(try after.fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 0)
        #expect(try after.fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 0, "auch keine wiederauferstandene Meta-Zeile")
    }

    /// Dasselbe für die Kanal-Seite — hier war mein Zweifel, ob die Ordnung allein reicht. Tut sie
    /// nicht: Ist die Löschung schon fertig, räumt niemand mehr hinterher.
    @Test func aChannelWriteAfterACompletedDeletionIsRefused() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        for row in try context.fetch(
            FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
        ) { context.delete(row) }
        try context.save()
        try await cache.removeAll(sourceID: sourceID)

        await #expect(throws: ImportError.self) {
            try await cache.replaceChannels(sourceID: sourceID, [
                CachedChannelDTO(streamID: "1", name: "Zu spät", kind: .live)
            ])
        }
        #expect(try ModelContext(container).fetchCount(
            FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 0)
    }

    /// Der „zuletzt aktualisiert"-Vermerk ist der dritte Weg zu einer Meta-Zeile — auch er darf
    /// sie für eine gelöschte Quelle nicht wieder anlegen.
    @Test func markingRefreshedAfterADeletionIsRefused() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()

        await #expect(throws: ImportError.self) {
            try await cache.markRefreshed(sourceID: sourceID)
        }
        #expect(try ModelContext(container).fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 0)
    }

    /// B-634: Die CloudKit-Löschung selbst kennt nur `Source`; der lokale Katalog muss beim
    /// nächsten App-weiten Quellenabgleich vollständig folgen. Die Fixture legt jede von
    /// `removeAll` verantwortete Tabelle an, damit kein Teil-Cache still liegen bleibt.
    @Test func deletingASourceOnAnotherDeviceReclaimsItsEntireLocalCache() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(CachedChannel(name: "Verwaister Sender", sourceID: sourceID))
        context.insert(CachedProgramme(channelTvgID: "orphaned", sourceID: sourceID))
        context.insert(CachedChannelGroup(sourceID: sourceID, groupTitle: "Verwaist"))
        context.insert(CachedSeries(sourceID: sourceID, seriesKey: "orphaned", displayTitle: "Verwaist"))
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: 1))
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now))
        try context.save()

        // CloudKit synchronisiert die Quellen-Zeile, nicht die lokalen Cache-Modelle.
        let deletionContext = ModelContext(container)
        for source in try deletionContext.fetch(
            FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
        ) {
            deletionContext.delete(source)
        }
        try deletionContext.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.removeCachesForDeletedSources()

        let after = ModelContext(container)
        #expect(try after.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedProgramme>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedChannelGroup>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSeries>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSeriesDerivation>()) == 0)
        #expect(try after.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
    }

    /// Der Abgleich ist ausschließlich für verwaiste Daten: Solange die Quelle da ist, bleibt
    /// selbst ein noch nicht vollständig importierter lokaler Bestand unangetastet.
    @Test func cacheCleanupKeepsDataForAnExistingSource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        let context = ModelContext(container)
        context.insert(CachedChannel(name: "Bleibt", sourceID: sourceID))
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now))
        try context.save()

        let cache = ChannelCacheRepository.make(modelContainer: container)
        try await cache.removeCachesForDeletedSources()

        let after = ModelContext(container)
        #expect(try after.fetchCount(
            FetchDescriptor<CachedChannel>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 1)
        #expect(try after.fetchCount(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ) == 1)
    }

    /// Die Meta-Zeile muss VOR dem ersten Staging-Batch gespeichert sein. Sonst könnte eine
    /// CloudKit-Löschung genau in diesem Fenster den App-weiten Aufräumlauf auslösen, ohne dass
    /// dieser eine Quellenkennung zum Einreihen hinter das Schreibtor fände.
    @Test func catalogStagingRegistersItsSourceBeforeWritingTheFirstBatch() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cache = ChannelCacheRepository.make(modelContainer: container)

        try await cache.swapForTest(sourceID: sourceID, scopedKind: .live) { _, context in
            let registeredMetaCount = try context.fetchCount(
                FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
            )
            #expect(registeredMetaCount == 1)
        }
    }

    private final class DeletionRecorder: @unchecked Sendable {
        private(set) var removedRows = 0
        func mark(_ count: Int) { removedRows = count }
    }

    private final class RequestFlag: @unchecked Sendable {
        private(set) var wasRequested = false
        func mark() { wasRequested = true }
    }
}
