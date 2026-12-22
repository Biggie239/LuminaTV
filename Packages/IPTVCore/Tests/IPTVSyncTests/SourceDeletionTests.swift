import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

private enum TestSaveError: Error {
    case failed
}

/// Die Loeschsequenz einer Quelle samt allem, was ihr gehoert (`SyncedSourceDeletion`) —
/// Vollstaendigkeit, Paginierung, Abgrenzung gegen fremde Zeilen und die Reihenfolge bei einem
/// Abbruch. Eigene Suite, weil diese Zusagen zusammengehoeren und `SourceRepositoryTests` sonst
/// zwei unabhaengige Verantwortungen in einer Datei koppelte.
@Suite struct SourceDeletionTests {
    @Test func deleteRemovesOnlyHiddenGroupsOwnedBySource() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hiddenGroups = HiddenGroupRepository.make(modelContainer: container)
        let sourceA = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let sourceB = try await sources.add(kind: .m3uURL, displayName: "B", credentialRef: UUID())

        try await hiddenGroups.hide(sourceID: sourceA, kind: .live, groupTitle: "Shopping")
        try await hiddenGroups.hide(sourceID: sourceB, kind: .vod, groupTitle: "Action")

        try await sources.delete(id: sourceA)

        #expect(try await hiddenGroups.hiddenKeys(sourceIDs: [sourceA]).isEmpty)
        #expect(
            try await hiddenGroups.hiddenKeys(sourceIDs: [sourceB])
                == [HiddenGroupKey(sourceID: sourceB, kind: .vod, groupTitle: "Action")]
        )
    }

    @Test func deleteRemovesHiddenGroupsAcrossMoreThanOnePage() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hiddenGroups = HiddenGroupRepository.make(modelContainer: container)
        let sourceA = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let sourceB = try await sources.add(kind: .m3uURL, displayName: "B", credentialRef: UUID())
        let extraRows = 3
        let pageAndABit = SourceRepository.sourceChildDeletionPageSize + extraRows

        for index in 0..<pageAndABit {
            try await hiddenGroups.hide(
                sourceID: sourceA, kind: .live, groupTitle: "Gruppe \(index)"
            )
        }
        try await hiddenGroups.hide(sourceID: sourceB, kind: .vod, groupTitle: "Action")
        try await hiddenGroups.hide(sourceID: sourceA, kind: .live, groupTitle: nil)

        try await sources.delete(id: sourceA)

        #expect(try await hiddenGroups.hiddenKeys(sourceIDs: [sourceA]).isEmpty)
        #expect(
            try await hiddenGroups.hiddenKeys(sourceIDs: [sourceB])
                == [HiddenGroupKey(sourceID: sourceB, kind: .vod, groupTitle: "Action")]
        )
    }

    @Test func deleteRemovesExactlyOnePageOfHiddenGroups() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hiddenGroups = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        for index in 0..<SourceRepository.sourceChildDeletionPageSize {
            try await hiddenGroups.hide(
                sourceID: sourceID, kind: .live, groupTitle: "Gruppe \(index)"
            )
        }

        try await sources.delete(id: sourceID)

        #expect(try await hiddenGroups.hiddenKeys(sourceIDs: [sourceID]).isEmpty)
        #expect(try await sources.count() == 0)
    }

    @Test func failedHiddenGroupCleanupLeavesTheSource() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "A", credentialRef: UUID())
        context.insert(source)
        let sourceID = source.id
        let pageSize = SourceRepository.sourceChildDeletionPageSize
        for index in 0..<(pageSize + 3) {
            context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Gruppe \(index)"))
        }
        try context.save()

        var saves = 0
        #expect(throws: TestSaveError.failed) {
            try SyncedSourceDeletion.delete(
                source,
                in: context,
                pageSize: pageSize,
                save: {
                    saves += 1
                    if saves >= 2 { throw TestSaveError.failed }
                    try context.save()
                }
            )
        }

        // Die eigentliche Zusage dieses Tests ist die REIHENFOLGE: Die Quelle muss den Abbruch
        // überleben, damit ein zweiter Löschversuch den Rest räumen kann. Stünde
        // `context.delete(source)` vor der Schleife, hätte die erste Seite die Quellen-Löschung
        // schon committet und die erste Zusicherung unten schlüge fehl.
        // Die letzte Seite hängt noch als ungespeicherte Löschung im Kontext.
        // Persistiert — und damit der Zustand nach einem Absturz — ist nur die erste Seite.
        var persistedSources = FetchDescriptor<Source>()
        persistedSources.includePendingChanges = false
        var persistedGroups = FetchDescriptor<HiddenGroup>()
        persistedGroups.includePendingChanges = false
        #expect(try context.fetch(persistedSources).contains { $0.id == sourceID })
        #expect(try context.fetchCount(persistedGroups) == 3)
    }

    /// Die Schleife darf sich nicht drehen, wenn das Speichern nichts bewirkt. Sie laeuft
    /// synchron im Aktor — ein Stillstand hier haette keinen Abbruch und keine Meldung.
    /// Nachgestellt mit einem `save`, das behauptet zu speichern und nichts tut.
    @Test func aSaveThatNeverPersistsIsReportedInsteadOfSpinning() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "A", credentialRef: UUID())
        context.insert(source)
        let sourceID = source.id
        let pageSize = SourceRepository.sourceChildDeletionPageSize
        let gesamt = pageSize + 3
        for index in 0..<gesamt {
            context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Gruppe \(index)"))
        }
        try context.save()

        // Gemeldet wird, was die Seite noch sieht — nicht der Gesamtbestand.
        #expect(throws: SyncedSourceDeletionError.keinFortschritt(verbleibend: pageSize)) {
            try SyncedSourceDeletion.delete(source, in: context, pageSize: pageSize, save: {})
        }
        #expect(gesamt == pageSize + 3)
    }

    /// Der gruene Beleg fuer MEHRERE vollstaendige Durchgaenge. Der vorhandene Mehrseiten-Test
    /// bricht absichtlich ab, und der Einseiten-Test laesst die Schleife nur einmal produktiv
    /// laufen — zwei volle Seiten plus Rest lief bis hierher nirgends bis zum Ende durch.
    @Test func deleteRunsThroughSeveralFullPages() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hiddenGroups = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let anzahl = SourceRepository.sourceChildDeletionPageSize * 2 + 1

        for index in 0..<anzahl {
            try await hiddenGroups.hide(sourceID: sourceID, kind: .live, groupTitle: "Gruppe \(index)")
        }

        try await sources.delete(id: sourceID)

        #expect(try await hiddenGroups.hiddenKeys(sourceIDs: [sourceID]).isEmpty)
        #expect(try await sources.count() == 0)
    }

    @Test func deleteRemovesDuplicateHiddenGroupsOfTheSameKey() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let hiddenGroups = HiddenGroupRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        try await hiddenGroups.hide(sourceID: sourceID, kind: .live, groupTitle: "Shopping")
        try await hiddenGroups.insertForTest(sourceID: sourceID, kind: .live, groupTitle: "Shopping")

        try await sources.delete(id: sourceID)

        #expect(try await hiddenGroups.hiddenKeys(sourceIDs: [sourceID]).isEmpty)
    }

    /// B-834: Favoriten-Kategorien gehen mit ihrer Quelle, fremde bleiben — samt Duplikat.
    @Test func deleteRemovesFavoriteGroupsOfThatSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favoriteGroups = FavoriteGroupRepository.make(modelContainer: container)
        let geloescht = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let bleibt = try await sources.add(kind: .m3uURL, displayName: "B", credentialRef: UUID())

        try await favoriteGroups.favorite(sourceID: geloescht, kind: .live, groupTitle: "Sport")
        try await favoriteGroups.insertForTest(sourceID: geloescht, kind: .live, groupTitle: "Sport")
        try await favoriteGroups.favorite(sourceID: bleibt, kind: .vod, groupTitle: "Action")

        try await sources.delete(id: geloescht)

        #expect(try await favoriteGroups.favoriteKeys(sourceIDs: [geloescht]).isEmpty)
        #expect(
            try await favoriteGroups.favoriteKeys(sourceIDs: [bleibt])
                == [FavoriteGroupKey(sourceID: bleibt, kind: .vod, groupTitle: "Action")]
        )
    }

    // MARK: - B-731: Favoriten und Fortschritte gehen mit der Quelle

    /// Die Kernzusage: Was der geloeschten Quelle gehoert, verschwindet — was einer ANDEREN
    /// Quelle gehoert, bleibt. Ohne die zweite Haelfte wuerde ein zu weites Praedikat nicht
    /// auffallen, und der Test bewiese nur, dass ueberhaupt geloescht wird.
    @Test func deleteRemovesFavoritesAndProgressOfThatSourceOnly() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let progress = WatchProgressRepository.make(modelContainer: container)
        let geloescht = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let bleibt = try await sources.add(kind: .m3uURL, displayName: "B", credentialRef: UUID())

        try await favorites.insertForTest(
            FavoriteChannel(channelStreamID: "1", sourceID: geloescht, kind: .live)
        )
        try await favorites.insertForTest(
            FavoriteChannel(channelStreamID: "2", sourceID: bleibt, kind: .vod)
        )
        try await progress.insertForTest(
            WatchProgress(streamID: "10", sourceID: geloescht, kind: .vod, positionSeconds: 30)
        )
        try await progress.insertForTest(
            WatchProgress(streamID: "20", sourceID: bleibt, kind: .vod, positionSeconds: 40)
        )

        try await sources.delete(id: geloescht)

        let context = ModelContext(container)
        let favoritenDanach = try context.fetch(FetchDescriptor<FavoriteChannel>())
        let fortschritteDanach = try context.fetch(FetchDescriptor<WatchProgress>())
        #expect(favoritenDanach.map(\.channelStreamID) == ["2"])
        #expect(fortschritteDanach.map(\.streamID) == ["20"])
    }

    /// Ueber mehr als eine Seite hinweg — sonst belegt der Test nur den ersten Durchgang.
    @Test func deleteRemovesFavoritesAndProgressAcrossSeveralPages() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let progress = WatchProgressRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())
        let anzahl = SourceRepository.sourceChildDeletionPageSize * 2 + 1

        for index in 0..<anzahl {
            try await favorites.insertForTest(
                FavoriteChannel(channelStreamID: "f\(index)", sourceID: sourceID, kind: .vod)
            )
            try await progress.insertForTest(
                WatchProgress(streamID: "w\(index)", sourceID: sourceID, kind: .vod, positionSeconds: 5)
            )
        }

        try await sources.delete(id: sourceID)

        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<WatchProgress>()) == 0)
        #expect(try await sources.count() == 0)
    }

    /// Zeilen OHNE Quelle gehen niemanden etwas an. Sie sind nicht zuzuordnen, und ein Praedikat,
    /// das `nil` mitnaehme, loeschte bei jeder Quellenloeschung fremde Daten mit.
    @Test func deleteLeavesRowsWithoutASourceAlone() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sources = SourceRepository.make(modelContainer: container)
        let favorites = FavoriteRepository.make(modelContainer: container)
        let progress = WatchProgressRepository.make(modelContainer: container)
        let sourceID = try await sources.add(kind: .xtream, displayName: "A", credentialRef: UUID())

        try await favorites.insertForTest(FavoriteChannel(channelStreamID: "ohne", sourceID: nil))
        try await favorites.insertForTest(
            FavoriteChannel(channelStreamID: "mit", sourceID: sourceID, kind: .vod)
        )
        // Dieselbe Zusage gilt fuer die Fortschritte — sie steht in der Doku fuer BEIDE Typen,
        // also muss sie auch fuer beide belegt sein.
        try await progress.insertForTest(WatchProgress(streamID: "ohne", sourceID: nil))
        try await progress.insertForTest(
            WatchProgress(streamID: "mit", sourceID: sourceID, kind: .vod, positionSeconds: 7)
        )

        try await sources.delete(id: sourceID)

        let context = ModelContext(container)
        let danach = try context.fetch(FetchDescriptor<FavoriteChannel>())
        let fortschritteDanach = try context.fetch(FetchDescriptor<WatchProgress>())
        #expect(danach.map(\.channelStreamID) == ["ohne"])
        #expect(fortschritteDanach.map(\.streamID) == ["ohne"])
    }

    /// Die Reihenfolgen-Zusage fuer die LETZTE der drei Schleifen. Der aeltere Abbruch-Test
    /// (`failedHiddenGroupCleanupLeavesTheSource`) laesst den `save()` in der ERSTEN Schleife
    /// scheitern und beweist damit nur, dass die Quellenloeschung hinter den Ausblende-Regeln
    /// steht. Wanderte `context.delete(source)` zwischen die Schleifen — oder haengte jemand
    /// einen vierten Kindtyp DAHINTER —, bliebe die Suite gruen, und in Produktion entstuenden
    /// genau die verwaisten Zeilen, die B-731 beseitigt.
    @Test func failedProgressCleanupLeavesTheSource() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "A", credentialRef: UUID())
        context.insert(source)
        let sourceID = source.id
        let pageSize = SourceRepository.sourceChildDeletionPageSize
        context.insert(FavoriteChannel(channelStreamID: "f", sourceID: sourceID, kind: .vod))
        for index in 0..<(pageSize + 3) {
            context.insert(
                WatchProgress(streamID: "w\(index)", sourceID: sourceID, kind: .vod, positionSeconds: 5)
            )
        }
        try context.save()

        // Speichervorgang 1 raeumt die Favoritenseite, 2 die erste Fortschrittsseite, 3 scheitert
        // mitten in der letzten Schleife — dem spaetesten Punkt VOR der Quellenloeschung.
        var saves = 0
        #expect(throws: TestSaveError.failed) {
            try SyncedSourceDeletion.delete(
                source,
                in: context,
                pageSize: pageSize,
                save: {
                    saves += 1
                    if saves >= 3 { throw TestSaveError.failed }
                    try context.save()
                }
            )
        }

        var persistedSources = FetchDescriptor<Source>()
        persistedSources.includePendingChanges = false
        var persistedProgress = FetchDescriptor<WatchProgress>()
        persistedProgress.includePendingChanges = false
        #expect(try context.fetch(persistedSources).contains { $0.id == sourceID })
        #expect(try context.fetchCount(persistedProgress) == 3)
    }
}
