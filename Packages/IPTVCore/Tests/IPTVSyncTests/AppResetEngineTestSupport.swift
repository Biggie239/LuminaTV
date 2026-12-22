import Foundation
import Synchronization
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

enum TestInterrupt: Error { case after(AppResetStep) }

final class RecordingKeychainCleaner: AppResetKeychainCleaning, Sendable {
    private let box = Mutex((all: 0, local: 0))
    var count: Int { box.withLock { $0.all } }
    var localCount: Int { box.withLock { $0.local } }
    func deleteAllCredentials() {
        box.withLock { $0.all += 1 }
    }
    func remainingCount() -> Int { 0 }
    func deleteLocalCredentials() {
        box.withLock { $0.local += 1 }
    }
    func remainingLocalCount() -> Int { 0 }
}

final class RecordingStoreEraser: AppResetStoreErasing, Sendable {
    private let box = Mutex(0)
    var count: Int { box.withLock { $0 } }
    func erase() { box.withLock { $0 += 1 } }
}

/// Löscht nichts und bleibt unleer — belegt, dass das Nachfegen Dateien mitzählt.
struct StickyFileCleaner: AppResetFileCleaning, Sendable {
    func removeResetFiles() {}
    func remainingCount() -> Int { 1 }
}

/// Löscht nichts und bleibt unleer — belegt, dass das Nachfegen den Schlüsselbund mitzählt.
struct StickyKeychainCleaner: AppResetKeychainCleaning, Sendable {
    func deleteAllCredentials() {}
    func remainingCount() -> Int { 1 }
    func deleteLocalCredentials() {}
    func remainingLocalCount() -> Int { 1 }
}

/// Speichern wirft immer — für Aufgeben bei unlesbarem Fortschrittszettel.
final class UnreadableMarkerStore: AppResetStateStoring, Sendable {
    private let cleared = Mutex(false)
    var didClear: Bool { cleared.withLock { $0 } }

    func load() throws -> AppResetPersistedState {
        if cleared.withLock({ $0 }) { return .idle }
        throw AppResetError.stepFailed(step: .sweep)
    }

    func save(_ state: AppResetPersistedState) throws {
        throw AppResetError.stepFailed(step: .sweep)
    }

    func clear() {
        cleared.withLock { $0 = true }
    }
}

/// Unlesbarer Zettel, der sich auch nicht beseitigen lässt.
final class UnreadableStuckMarkerStore: AppResetStateStoring, Sendable {
    func load() throws -> AppResetPersistedState {
        throw AppResetError.stepFailed(step: .sweep)
    }

    func save(_ state: AppResetPersistedState) throws {
        throw AppResetError.stepFailed(step: .sweep)
    }

    func clear() throws {
        throw AppResetError.markerClearFailed
    }
}

final class FailingClearStore: AppResetStateStoring, Sendable {
    private let inner = MemoryAppResetStateStore()
    func load() -> AppResetPersistedState { inner.load() }
    func save(_ state: AppResetPersistedState) { inner.save(state) }
    func clear() throws {
        throw AppResetError.stepFailed(step: .deleteUserDefaults)
    }
}

/// `clear()` scheitert genau einmal. Der zweite Anlauf muss erneut fegen, sonst
/// überlebt eine Zeile, die nach der ersten Zählung gelandet ist.
final class OnceFailingClearStore: AppResetStateStoring, Sendable {
    private let inner = MemoryAppResetStateStore()
    private let remainingFailures = Mutex(1)

    func load() -> AppResetPersistedState { inner.load() }
    func save(_ state: AppResetPersistedState) { inner.save(state) }
    func clear() throws {
        let shouldFail = remainingFailures.withLock { count in
            if count > 0 {
                count -= 1
                return true
            }
            return false
        }
        if shouldFail { throw AppResetError.stepFailed(step: .deleteUserDefaults) }
        inner.clear()
    }
}

/// Speichern schlägt fehl — für die Zusage, dass ein nicht festgeschriebenes Aufgeben die
/// Sperre NICHT löst.
final class FailingSaveStore: AppResetStateStoring, Sendable {
    private let inner = MemoryAppResetStateStore()
    private let blockSaves = Mutex(false)

    func seed(_ state: AppResetPersistedState) { inner.save(state) }
    func startFailing() { blockSaves.withLock { $0 = true } }

    func load() -> AppResetPersistedState { inner.load() }
    func save(_ state: AppResetPersistedState) throws {
        if blockSaves.withLock({ $0 }) { throw AppResetError.stepFailed(step: .sweep) }
        inner.save(state)
    }
    func clear() { inner.clear() }
}

/// Das allererste Marker-Speichern (Anlegen des laufenden Zettels) scheitert immer — Grundlage
/// für die Zusage, dass `run()` dafür `AppResetError.markerWriteFailed` wirft und nicht
/// `.stepFailed(.deleteSynced)` (B-738): Ohne den Marker ist kein Löschschritt gelaufen.
final class MarkerWriteFailingStore: AppResetStateStoring, Sendable {
    private let error: any Error
    init(error: any Error) { self.error = error }
    func load() -> AppResetPersistedState { .idle }
    func save(_ state: AppResetPersistedState) throws { throw error }
    func clear() {}
}

struct FailingFileCleaner: AppResetFileCleaning, Sendable {
    func removeResetFiles() throws {
        throw AppResetError.stepFailed(step: .deleteFiles)
    }

    func remainingCount() -> Int { 0 }
}

final class RecordingParticipant: AppResetQuiesceParticipating, Sendable {
    private let box = Mutex(0)
    var count: Int { box.withLock { $0 } }
    func cancelInFlightWork() async {
        box.withLock { $0 += 1 }
    }
}

struct ResetTestEnvironment {
    let container: ModelContainer
    let stateStore: MemoryAppResetStateStore
    let quiesce: ActivityQuiesce
    let downloadsRoot: URL
    let posterRoot: URL
    let markerURL: URL
    let fileCleaner: DirectoryTreeReset
    let defaults: UserDefaults
    let domainName: String
    let keychain: RecordingKeychainCleaner
    let participant: RecordingParticipant
    let runLock: AppResetRunLock
    let sourceID: UUID

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        stateStore = MemoryAppResetStateStore()
        quiesce = ActivityQuiesce()
        runLock = AppResetRunLock()
        let root = FileManager.default.temporaryDirectory
            .appending(path: "app-reset-\(UUID().uuidString)", directoryHint: .isDirectory)
        downloadsRoot = root.appending(path: "Downloads", directoryHint: .isDirectory)
        posterRoot = root.appending(path: "PosterImages", directoryHint: .isDirectory)
        markerURL = root.appending(path: "marker")
        fileCleaner = try DirectoryTreeReset(
            roots: [downloadsRoot, posterRoot], protectedURL: markerURL
        )
        domainName = "de.lokalwerk.iptv.reset-engine-\(UUID().uuidString)"
        guard let suite = UserDefaults(suiteName: domainName) else {
            throw CocoaError(.fileNoSuchFile)
        }
        defaults = suite
        keychain = RecordingKeychainCleaner()
        participant = RecordingParticipant()
        sourceID = UUID()
    }

    func makeEngine(
        interruptAfter: AppResetStep? = nil,
        files: (any AppResetFileCleaning)? = nil,
        keychain overrideKeychain: (any AppResetKeychainCleaning)? = nil,
        afterStep: (@Sendable (AppResetStep) async throws -> Void)? = nil,
        afterAbandonAcquire: (@Sendable () async -> Void)? = nil,
        afterSweepDeletes: (@Sendable () throws -> Void)? = nil,
        storeEraser: (any AppResetStoreErasing)? = nil,
        cursorStore: (any ResetSignalCursorStoring)? = nil,
        presenceZone: (any AppResetPresenceZoneCleaning)? = nil,
        parentalControl: (any AppResetParentalControlCleaning)? = nil,
        epgRecovery: (any AppResetEPGRecovering)? = nil
    ) -> AppResetEngine {
        AppResetEngine(
            stateStore: stateStore,
            container: container,
            files: files ?? fileCleaner,
            keychain: overrideKeychain ?? keychain,
            userDefaults: PersistentDomainReset(defaults: defaults, domainName: domainName),
            participants: [participant],
            pageSize: 2,
            runLock: runLock,
            cursorStore: cursorStore,
            storeEraser: storeEraser,
            presenceZone: presenceZone,
            parentalControl: parentalControl,
            epgRecovery: epgRecovery,
            afterStep: afterStep ?? { step in
                if step == interruptAfter { throw TestInterrupt.after(step) }
            },
            afterAbandonAcquire: afterAbandonAcquire ?? {},
            afterSweepDeletes: afterSweepDeletes ?? {}
        )
    }

    func runReset(
        interruptAfter: AppResetStep? = nil,
        files: (any AppResetFileCleaning)? = nil,
        quiesce override: ActivityQuiesce? = nil,
        afterStep: (@Sendable (AppResetStep) async throws -> Void)? = nil,
        afterSweepDeletes: (@Sendable () throws -> Void)? = nil
    ) async throws {
        let gate = override ?? quiesce
        try await ActivityQuiesce.$current.withValue(gate) {
            try await makeEngine(
                interruptAfter: interruptAfter,
                files: files,
                afterStep: afterStep,
                afterSweepDeletes: afterSweepDeletes
            ).run()
        }
    }

    func seed() throws {
        let context = ModelContext(container)
        let source = Source(kind: .xtream, displayName: "Testanbieter B", credentialRef: UUID())
        source.id = sourceID
        context.insert(source)
        context.insert(Profile(name: "Alt"))
        context.insert(FavoriteChannel(channelStreamID: "1", sourceID: sourceID))
        context.insert(WatchProgress(streamID: "1", sourceID: sourceID))
        context.insert(ChannelOverride(channelStreamID: "1", customName: "Name"))
        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Sport"))
        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "News"))
        context.insert(HiddenGroup(sourceID: sourceID, kind: .live, groupTitle: "Doku"))
        context.insert(FavoriteGroup(sourceID: sourceID, kind: .live, groupTitle: "Sport"))
        context.insert(CachedChannel(name: "Kanal", sourceID: sourceID))
        context.insert(CachedProgramme(channelTvgID: "epg", title: "Jetzt", sourceID: sourceID))
        context.insert(CachedEnrichment(tmdbID: 1, mediaTypeRawValue: "movie", searchKey: "film"))
        context.insert(CachedSeasonEnrichment(tmdbID: 1, seasonNumber: 1, contentLanguageRawValue: "de"))
        context.insert(CachedTitleEnrichment(tvdbID: 1, mediaTypeRawValue: "movie", searchKey: "film"))
        context.insert(CachedSeasonTitleEnrichment(tvdbID: 1, seasonNumber: 1, contentLanguageRawValue: "de"))
        context.insert(CachedSeriesEpisodeList(sourceID: sourceID, seriesID: "1"))
        context.insert(CachedChannelGroup(sourceID: sourceID, groupTitle: "Filme"))
        context.insert(CachedSourceMeta(sourceID: sourceID, lastRefreshedAt: .now))
        context.insert(CacheOwnershipMigrationState())
        context.insert(CachedSeries(sourceID: sourceID, seriesKey: "s1", displayTitle: "Serie"))
        context.insert(CachedSeriesDerivation(sourceID: sourceID, version: 1))
        context.insert(CachedEPGChannelName(
            displayName: "ARD", channelTvgID: "ard", sourceID: sourceID, generation: UUID()
        ))
        context.insert(CachedEPGChannelIcon(channelTvgID: "ard", iconURL: "https://l.example/a.png", sourceID: sourceID, generation: UUID()))
        context.insert(OfflineDownload(
            streamID: "dl", sourceID: sourceID, kind: .vod, displayTitle: "Film"
        ))
        let downloadID = UUID()
        context.insert(DownloadAttempt(downloadID: downloadID, status: .queued))
        context.insert(DownloadStorageMigrationState(version: 1))
        context.insert(DownloadAttemptAlias(downloadID: downloadID, attemptID: UUID()))
        context.insert(CachedSeriesEpisodeMemory(
            sourceID: sourceID, episodeIdentity: "digest", seriesKey: "s1", lastSeenAt: .now
        ))
        context.insert(DownloadedMedia(
            streamID: "alt", sourceID: sourceID, kind: .vod, displayTitle: "Alt"
        ))
        // B-907 PR 5b (Grenzliste 21): Der App-Reset löscht auch die gespeicherten Zeitmarken (nur lokal).
        context.insert(CachedEpisodeSegments(sourceID: sourceID, streamID: "ep-1", imdbID: "tt0123456", season: 1, episode: 1))
        try context.save()

        try FileManager.default.createDirectory(at: downloadsRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: posterRoot, withIntermediateDirectories: true)
        try Data("datei".utf8).write(to: downloadsRoot.appending(path: "clip.bin"))
        try Data("bild".utf8).write(to: posterRoot.appending(path: "poster.bin"))
        defaults.set("dark", forKey: "appearanceMode")
        defaults.set(true, forKey: "hasCompletedOnboarding")
    }

    var fileExists: Bool {
        FileManager.default.fileExists(atPath: downloadsRoot.path(percentEncoded: false))
            || FileManager.default.fileExists(atPath: posterRoot.path(percentEncoded: false))
    }

    func syncedCount() throws -> Int {
        let context = ModelContext(container)
        return try context.fetchCount(FetchDescriptor<Source>())
            + context.fetchCount(FetchDescriptor<Profile>())
            + context.fetchCount(FetchDescriptor<FavoriteChannel>())
            + context.fetchCount(FetchDescriptor<WatchProgress>())
            + context.fetchCount(FetchDescriptor<ChannelOverride>())
            + context.fetchCount(FetchDescriptor<HiddenGroup>())
            + context.fetchCount(FetchDescriptor<FavoriteGroup>())
    }

    func resetSignalCount() throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<ResetSignal>())
    }

    func localCount() throws -> Int {
        let context = ModelContext(container)
        return try context.fetchCount(FetchDescriptor<CachedChannel>())
            + context.fetchCount(FetchDescriptor<CachedProgramme>())
            + context.fetchCount(FetchDescriptor<OfflineDownload>())
    }

    func expectEmptyStores() throws {
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<Source>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<Profile>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<FavoriteChannel>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<WatchProgress>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<ChannelOverride>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<HiddenGroup>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<FavoriteGroup>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannel>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedProgramme>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedEnrichment>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeasonEnrichment>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedTitleEnrichment>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeasonTitleEnrichment>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedChannelGroup>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSourceMeta>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CacheOwnershipMigrationState>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeries>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesDerivation>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedEPGChannelName>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedEPGChannelIcon>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<OfflineDownload>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DownloadAttempt>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DownloadStorageMigrationState>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DownloadAttemptAlias>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeMemory>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<DownloadedMedia>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<CachedEpisodeSegments>()) == 0)
    }

    func expectState(afterCompleting step: AppResetStep) throws {
        let persisted = stateStore.load()
        #expect(persisted.isRunning)
        #expect(persisted.lastCompletedStep == step)
        #expect(!quiesce.mayStart())

        switch step {
        case .deleteSynced:
            #expect(try syncedCount() == 0)
            #expect(try localCount() > 0)
            #expect(participant.count == 1)
        case .deleteLocal:
            #expect(try localCount() == 0)
            #expect(fileExists)
        case .deleteFiles:
            #expect(!fileExists)
            #expect(keychain.count == 0)
        case .deleteKeychain:
            #expect(keychain.count == 1)
            #expect(defaults.object(forKey: "appearanceMode") as? String == "dark")
        case .deleteUserDefaults:
            #expect(defaults.object(forKey: "appearanceMode") == nil)
            #expect(keychain.count == 1)
        case .sweep:
            #expect(try syncedCount() == 0)
            #expect(try localCount() == 0)
            #expect(defaults.object(forKey: "appearanceMode") == nil)
        case .disableCloudSync, .deleteLocalKeychain,
             .deleteUserDefaultsKeepingSyncDisabled, .eraseLocalStores,
             .broadcast, .deleteCatalogCaches, .deleteCatalogFiles,
             .deleteOrphanedKeychain, .deleteSourceScopedDefaults, .deletePresenceZone,
             .deleteParentalControl:
            // B-743: Diese Schritte gehören nicht zum eigenen Voll-Lauf, den diese Hilfe Schritt
            // für Schritt nachstellt. Sie haben ihre eigenen Suiten; hier eine Erwartung zu
            // erfinden hieße, etwas zu prüfen, das dieser Ablauf gar nicht ausführt.
            Issue.record("Unerwarteter Schritt im eigenen Voll-Lauf: \(step)")
        }
    }
}
