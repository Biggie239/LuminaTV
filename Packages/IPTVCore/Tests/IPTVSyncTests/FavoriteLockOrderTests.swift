import Foundation
import SwiftData
import Synchronization
import Testing
import IPTVModels
@testable import IPTVSync

/// Test-Hilfsüberladungen für bestehende ungesperrte `IPTVSyncTests`: im Produktionscode bleibt
/// `lockBox` ein Pflichtparameter ohne Vorgabewert, damit kein Aufrufer still ungeschützt schreibt.
extension FavoriteRepository {
    @discardableResult
    func toggle(channelStreamID: String, sourceID: UUID, kind: ChannelKind) async throws -> Bool {
        try await toggle(
            channelStreamID: channelStreamID, sourceID: sourceID, kind: kind,
            lockBox: ContentLockSnapshotBox(.off)
        )
    }

    @discardableResult
    func setFavorite(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind, favorite: Bool,
        accept: @Sendable () -> Bool = { true }
    ) async throws -> SetOutcome {
        try await setFavorite(
            channelStreamID: channelStreamID, sourceID: sourceID, kind: kind, favorite: favorite,
            lockBox: ContentLockSnapshotBox(.off), accept: accept
        )
    }

    @discardableResult
    func toggleSeries(sourceID: UUID, groupTitle: String?, seriesKey: String) async throws -> Bool {
        try await toggleSeries(
            sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey,
            lockBox: ContentLockSnapshotBox(.off)
        )
    }

    @discardableResult
    func setSeriesFavorite(
        sourceID: UUID, groupTitle: String?, seriesKey: String, favorite: Bool,
        accept: @Sendable () -> Bool = { true }
    ) async throws -> SetOutcome {
        try await setSeriesFavorite(
            sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey, favorite: favorite,
            lockBox: ContentLockSnapshotBox(.off), accept: accept
        )
    }
}

final class FavoriteLockLatch: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    func wait(timeout: TimeInterval = 5) -> Bool {
        semaphore.wait(timeout: .now() + timeout) == .success
    }
}

/// B-933 PR 1: Sperrprüfung, Sperrordnung, Reset-Gründe und Besuchs-Annahme für Einzel-Favoriten.
@Suite struct FavoriteLockOrderTests {
    struct Fixture {
        let container: ModelContainer
        let sourceID: UUID
    }

    struct SeedChannel {
        let streamID: String
        let kind: ChannelKind
        let groupTitle: String?
    }

    func makeFixture(
        channels: [SeedChannel] = [SeedChannel(streamID: "42", kind: .vod, groupTitle: "Ab 18")]
    ) async throws -> Fixture {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = try await SourceRepository.make(modelContainer: container)
            .add(kind: .m3uURL, displayName: "Testquelle")
        let context = ModelContext(container)
        for entry in channels {
            context.insert(CachedChannel(
                streamID: entry.streamID, name: "Testtitel",
                groupTitle: entry.groupTitle, kind: entry.kind, sourceID: sourceID
            ))
        }
        try context.save()
        return Fixture(container: container, sourceID: sourceID)
    }

    func enforcedSnapshot(
        lockedGroups: Set<HiddenGroupKey> = [],
        lockedChannels: Set<LockedChannelKey> = []
    ) throws -> ContentLockSnapshot {
        let list = try #require(ContentLockList(lockedGroups: lockedGroups, lockedChannels: lockedChannels))
        return .enforced(list)
    }

    func favoriteCount(in container: ModelContainer) throws -> Int {
        try ModelContext(container).fetchCount(FetchDescriptor<FavoriteChannel>())
    }
}

extension FavoriteLockOrderTests {
    @Test func toggleUnterEnforcedErlaubtFreienUndLehntGesperrtenAb() async throws {
        let fixture = try await makeFixture(channels: [
            SeedChannel(streamID: "frei", kind: .vod, groupTitle: "Action"),
            SeedChannel(streamID: "gesperrt", kind: .vod, groupTitle: "Ab 18"),
            SeedChannel(streamID: "live-einzel", kind: .live, groupTitle: "Nachrichten")
        ])
        let box = ContentLockSnapshotBox(try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .vod, groupTitle: "Ab 18")],
            lockedChannels: [LockedChannelKey(sourceID: fixture.sourceID, kind: .live, streamID: "live-einzel")]
        ))
        let repo = FavoriteRepository.make(modelContainer: fixture.container)

        #expect(try await repo.toggle(channelStreamID: "frei", sourceID: fixture.sourceID, kind: .vod, lockBox: box) == true)
        #expect(try await repo.toggle(channelStreamID: "gesperrt", sourceID: fixture.sourceID, kind: .vod, lockBox: box) == false)
        #expect(try await repo.toggle(channelStreamID: "live-einzel", sourceID: fixture.sourceID, kind: .live, lockBox: box) == false)
        #expect(try favoriteCount(in: fixture.container) == 1)
    }

    @Test func toggleEntferntBestehendenGesperrtenFavoritenNicht() async throws {
        let fixture = try await makeFixture()
        let repo = FavoriteRepository.make(modelContainer: fixture.container)
        #expect(try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: ContentLockSnapshotBox(.off)) == true)

        let lockedBox = ContentLockSnapshotBox(try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .vod, groupTitle: "Ab 18")]
        ))
        let result = try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: lockedBox)
        #expect(result == true)
        #expect(try favoriteCount(in: fixture.container) == 1)
    }

    @Test func toggleBeiLockEverythingUndOffenerPinSitzung() async throws {
        let fixture = try await makeFixture()
        let repo = FavoriteRepository.make(modelContainer: fixture.container)

        let locked = try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: ContentLockSnapshotBox(.lockEverything))
        #expect(locked == false)
        #expect(try favoriteCount(in: fixture.container) == 0)

        let unlockedBox = ContentLockSnapshotBox(.unlocked)
        #expect(try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: unlockedBox) == true)
        #expect(try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: unlockedBox) == false)
        #expect(try favoriteCount(in: fixture.container) == 0)
    }

    @Test func toggleLehntAbWennSperrwechselZwischenUrteilUndSpeichernEintritt() async throws {
        let fixture = try await makeFixture()
        let box = ContentLockSnapshotBox(.off)
        let reachedBeforeWrite = FavoriteLockLatch()
        let lockPublished = FavoriteLockLatch()
        let writerWaitedCleanly = Mutex(false)
        let lockedSnapshot = try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .vod, groupTitle: "Ab 18")]
        )

        let writeTask = Task.detached {
            let repo = FavoriteRepository.make(modelContainer: fixture.container)
            let probe = FavoriteRepository.SingleFavoriteProbe(beforeOrderedWrite: {
                reachedBeforeWrite.open()
                writerWaitedCleanly.withLock { $0 = lockPublished.wait() }
            })
            return try await FavoriteRepository.SingleFavoriteProbe.$current.withValue(probe) {
                try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: box)
            }
        }

        defer { lockPublished.open() }
        #expect(reachedBeforeWrite.wait())
        await MainActor.run { box.store(lockedSnapshot) }
        lockPublished.open()

        #expect(try await writeTask.value == false)
        #expect(writerWaitedCleanly.withLock { $0 })
        #expect(try favoriteCount(in: fixture.container) == 0)
    }

    #if DEBUG
    @Test func sperrwechselWartetAufLaufendenSchreibabschnitt() async throws {
        let fixture = try await makeFixture()
        let box = ContentLockSnapshotBox(.off)
        let enteredSection = FavoriteLockLatch()
        let waitEntered = FavoriteLockLatch()
        let releaseSection = FavoriteLockLatch()
        let writerWaitedCleanly = Mutex(false)
        let lockedSnapshot = try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .vod, groupTitle: "Ab 18")]
        )
        let events = Mutex<[String]>([])

        box.installTrace { step in
            switch step {
            case .registered: events.withLock { $0.append("registered") }
            case .changePending: events.withLock { $0.append("changePending") }
            case .waitEntered:
                events.withLock { $0.append("waitEntered") }
                waitEntered.open()
            case .unregistered: events.withLock { $0.append("unregistered") }
            case .published: events.withLock { $0.append("published") }
            }
        }

        let writeTask = Task.detached {
            let repo = FavoriteRepository.make(modelContainer: fixture.container)
            let probe = FavoriteRepository.SingleFavoriteProbe(insideOrderedWrite: {
                enteredSection.open()
                writerWaitedCleanly.withLock { $0 = releaseSection.wait() }
            })
            return try await FavoriteRepository.SingleFavoriteProbe.$current.withValue(probe) {
                try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: box)
            }
        }

        defer { releaseSection.open() }
        #expect(enteredSection.wait())
        let storeTask = Task { @MainActor in box.store(lockedSnapshot) }
        #expect(waitEntered.wait())
        releaseSection.open()

        #expect(try await writeTask.value == true)
        await storeTask.value
        #expect(writerWaitedCleanly.withLock { $0 })
        #expect(try favoriteCount(in: fixture.container) == 1)
        #expect(events.withLock { $0 } == ["registered", "changePending", "waitEntered", "unregistered", "published"])
    }
    #endif

    @Test func setFavoriteUndSetSeriesFavoritePruefenAcceptImAbschnitt() async throws {
        let fixture = try await makeFixture(channels: [SeedChannel(streamID: "42", kind: .vod, groupTitle: "Action")])
        let box = ContentLockSnapshotBox(.off)
        let repo = FavoriteRepository.make(modelContainer: fixture.container)

        let streamStillValid = Mutex(true)
        let streamProbe = FavoriteRepository.SingleFavoriteProbe(beforeOrderedWrite: {
            streamStillValid.withLock { $0 = false }
        })
        let streamOutcome = try await FavoriteRepository.SingleFavoriteProbe.$current.withValue(streamProbe) {
            try await repo.setFavorite(
                channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, favorite: true,
                lockBox: box, accept: { streamStillValid.withLock { $0 } }
            )
        }
        #expect(streamOutcome == .declined)

        let seriesStillValid = Mutex(true)
        let seriesProbe = FavoriteRepository.SingleFavoriteProbe(beforeOrderedWrite: {
            seriesStillValid.withLock { $0 = false }
        })
        let seriesOutcome = try await FavoriteRepository.SingleFavoriteProbe.$current.withValue(seriesProbe) {
            try await repo.setSeriesFavorite(
                sourceID: fixture.sourceID, groupTitle: "Action", seriesKey: "dark", favorite: true,
                lockBox: box, accept: { seriesStillValid.withLock { $0 } }
            )
        }
        #expect(seriesOutcome == .declined)
        #expect(try favoriteCount(in: fixture.container) == 0)
    }

    @Test func m3uLeereUndFehlendeGruppeFolgenDerselbenSperre() async throws {
        let fixture = try await makeFixture(channels: [])
        let box = ContentLockSnapshotBox(try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .series, groupTitle: nil)]
        ))
        let repo = FavoriteRepository.make(modelContainer: fixture.container)

        #expect(try await repo.toggleSeries(sourceID: fixture.sourceID, groupTitle: "", seriesKey: "dark", lockBox: box) == false)
        #expect(try await repo.setSeriesFavorite(
            sourceID: fixture.sourceID, groupTitle: "", seriesKey: "dark", favorite: true, lockBox: box
        ) == .declined)
        #expect(try await repo.toggleSeries(sourceID: fixture.sourceID, groupTitle: "Frei", seriesKey: "dark", lockBox: box) == true)
        #expect(try favoriteCount(in: fixture.container) == 1)
    }

    @Test func resetIncompleteGrundBleibtBeiHinzufuegenUndEntfernenErhalten() async throws {
        let fixture = try await makeFixture(channels: [SeedChannel(streamID: "42", kind: .vod, groupTitle: "Action")])
        let repo = FavoriteRepository.make(modelContainer: fixture.container)
        let box = ContentLockSnapshotBox(.off)
        let incomplete = ActivityQuiesce()
        incomplete.engage(.resetIncomplete)

        await ActivityQuiesce.$current.withValue(incomplete) {
            await #expect(throws: ActivityQuiesced(reason: .resetIncomplete)) {
                _ = try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: box)
            }
            await #expect(throws: ActivityQuiesced(reason: .resetIncomplete)) {
                _ = try await repo.setFavorite(
                    channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, favorite: true, lockBox: box
                )
            }
        }

        // Bestehende Zeile anlegen, dann Entfernen unter .resetIncomplete prüfen.
        #expect(try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: box) == true)
        await ActivityQuiesce.$current.withValue(incomplete) {
            await #expect(throws: ActivityQuiesced(reason: .resetIncomplete)) {
                _ = try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: box)
            }
        }
        #expect(try favoriteCount(in: fixture.container) == 1)
    }

    @Test func resetZwischenUrteilUndAnmeldungWirftActivityQuiesced() async throws {
        let fixture = try await makeFixture(channels: [SeedChannel(streamID: "42", kind: .vod, groupTitle: "Action")])
        let repo = FavoriteRepository.make(modelContainer: fixture.container)
        let gate = ActivityQuiesce()
        let probe = FavoriteRepository.SingleFavoriteProbe(beforeOrderedWrite: {
            gate.engage(.resetInProgress)
        })

        await ActivityQuiesce.$current.withValue(gate) {
            await FavoriteRepository.SingleFavoriteProbe.$current.withValue(probe) {
                await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
                    _ = try await repo.toggle(
                        channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod,
                        lockBox: ContentLockSnapshotBox(.off)
                    )
                }
            }
        }
        #expect(try favoriteCount(in: fixture.container) == 0)
    }

    @Test func abgebrochenerResetWaehrendKatalogsprungLehntAlleVierWegeUeberEpocheAb() async throws {
        let fixture = try await makeFixture(channels: [SeedChannel(streamID: "42", kind: .vod, groupTitle: "Action")])
        let repo = FavoriteRepository.make(modelContainer: fixture.container)
        let vodBox = ContentLockSnapshotBox(try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .vod, groupTitle: "Ab 18")]
        ))
        let seriesBox = ContentLockSnapshotBox(try enforcedSnapshot(
            lockedGroups: [HiddenGroupKey(sourceID: fixture.sourceID, kind: .series, groupTitle: "Ab 18")]
        ))
        let gate = ActivityQuiesce()
        let probe = FavoriteRepository.SingleFavoriteProbe(beforeCatalogBracket: {
            gate.engage(.resetInProgress)
            gate.release()
        })

        await ActivityQuiesce.$current.withValue(gate) {
            await FavoriteRepository.SingleFavoriteProbe.$current.withValue(probe) {
                await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
                    _ = try await repo.toggle(channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, lockBox: vodBox)
                }
                await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
                    _ = try await repo.setFavorite(
                        channelStreamID: "42", sourceID: fixture.sourceID, kind: .vod, favorite: true, lockBox: vodBox
                    )
                }
                await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
                    _ = try await repo.toggleSeries(
                        sourceID: fixture.sourceID, groupTitle: "Action", seriesKey: "dark", lockBox: seriesBox
                    )
                }
                await #expect(throws: ActivityQuiesced(reason: .resetInProgress)) {
                    _ = try await repo.setSeriesFavorite(
                        sourceID: fixture.sourceID, groupTitle: "Action", seriesKey: "dark", favorite: true, lockBox: seriesBox
                    )
                }
            }
        }
        #expect(try favoriteCount(in: fixture.container) == 0)
    }
}
