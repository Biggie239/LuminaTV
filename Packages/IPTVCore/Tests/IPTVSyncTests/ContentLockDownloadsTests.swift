import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 8: Downloads folgen der Sperre (inklusive Nutzerentscheid 5).
@MainActor
struct ContentLockDownloadsTests {
    private let source = UUID()

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func channel(_ container: ModelContainer, id: String, kind: ChannelKind, group: String?, name: String? = nil) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name ?? id, groupTitle: group, kind: kind, sourceID: source
        ))
    }

    private func group(_ container: ModelContainer, kind: ChannelKind, title: String?) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: kind, groupTitle: title, channelCount: 10
        ))
    }

    private func key(_ kind: ChannelKind, _ title: String?) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func download(
        id: String, kind: ChannelKind = .vod, groupTitle: String? = nil, seriesTitle: String? = nil
    ) -> DownloadSnapshot {
        DownloadSnapshot(
            id: UUID(), streamID: id, sourceID: source, kind: kind, displayTitle: "Titel \(id)",
            episodeSeriesTitle: seriesTitle, containerExtension: nil, normalizedStreamKey: nil,
            currentAttemptID: nil, retainedAttemptIDs: [], relativeFilePath: nil, byteCount: 0,
            expectedByteCount: nil, allowsCellular: false, cellularStalled: false,
            cellularSynthesized: false, status: .completed, failureReason: nil, createdAt: Date(),
            providerArtworkURL: nil, groupTitle: groupTitle
        )
    }

    private func enforced(locked: Set<HiddenGroupKey> = [], recognized: Bool = true) -> ContentLockSnapshot {
        .enforced(ContentLockList(locksRecognizedAdult: recognized, lockedGroups: locked)!)
    }

    private func allowed(
        _ container: ModelContainer, _ downloads: [DownloadSnapshot], _ snapshot: ContentLockSnapshot
    ) async throws -> Set<UUID> {
        try container.mainContext.save()
        return await ContentLockResolver.make(modelContainer: container)
            .allowedDownloadIDs(downloads, snapshot: snapshot)
    }

    // MARK: - Downloads

    @Test func everythingStaysVisibleWithoutAnEnforcingLock() async throws {
        let container = try makeContainer()
        let rows = [download(id: "1", groupTitle: "Privat"), download(id: "2")]
        let all = Set(rows.map(\.id))
        #expect(try await allowed(container, rows, .off) == all)
        #expect(try await allowed(container, rows, .unlocked) == all)
        #expect(try await allowed(container, rows, .lockEverything).isEmpty)
    }

    @Test func downloadFollowsItsCatalogRowAndItsStoredGroup() async throws {
        let container = try makeContainer()
        channel(container, id: "1", kind: .vod, group: "Privat")
        channel(container, id: "2", kind: .vod, group: "Kino")
        group(container, kind: .vod, title: "Privat")
        group(container, kind: .vod, title: "Kino")
        // 3: keine Katalogzeile mehr, aber der beim Einreihen festgehaltene Gruppentitel sperrt.
        let withRow = [download(id: "1"), download(id: "2")]
        let storedOnly = download(id: "3", groupTitle: "Privat")
        let snapshot = enforced(locked: [key(.vod, "Privat")])
        let result = try await allowed(container, withRow + [storedOnly], snapshot)
        #expect(result == [withRow[1].id])
    }

    @Test func oldDownloadWithoutMappingStaysVisible() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "Privat")
        // Nutzerentscheid 5: weder Katalogzeile noch Gruppentitel — sichtbar, trotz greifender Sperre.
        let old = download(id: "404")
        #expect(try await allowed(container, [old], enforced(locked: [key(.vod, "Privat")])) == [old.id])
        #expect(try await allowed(container, [old], enforced()) == [old.id])
    }

    @Test func xtreamEpisodeFollowsItsSeriesCategory() async throws {
        let container = try makeContainer()
        channel(container, id: "900", kind: .series, group: "Privat", name: "Geheimserie")
        group(container, kind: .series, title: "Privat")
        let episode = download(id: "5001", kind: .series, seriesTitle: "Geheimserie")
        #expect(try await allowed(container, [episode], enforced(locked: [key(.series, "Privat")])).isEmpty)
        #expect(try await allowed(container, [episode], enforced()) == [episode.id])
    }

    @Test func recognizedAdultCategoryHidesDownloadsUnlessReleased() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "XXX Movies")
        let row = download(id: "1", groupTitle: "XXX Movies")
        #expect(try await allowed(container, [row], enforced()).isEmpty)
        #expect(try await allowed(container, [row], enforced(recognized: false)) == [row.id])
    }

    @Test func downloadTargetMatchesThePlaybackTarget() {
        let row = download(id: "1", kind: .series, groupTitle: "G", seriesTitle: "S")
        #expect(ContentLockTarget.download(row) == .playable(
            sourceID: source, kind: .series, streamID: "1", groupTitle: "G", seriesTitle: "S",
            allowsMissingRow: true, parentSeriesStreamID: nil, isXtreamEpisode: true
        ))
        // Beim Abspielen entsteht dasselbe Ziel aus `PlayableItem(download:)`.
        let item = PlayableItem(download: row)
        #expect(item.groupTitle == "G" && item.seriesTitle == "S" && item.localDownloadID == row.id)
    }

    // MARK: - Sichtbarkeit unter der Lese-Epoche

    @Test func listShowsEverythingWithoutVerdictsWhenNothingEnforces() {
        let rows = [download(id: "1"), download(id: "2")]
        for snapshot in [ContentLockSnapshot.off, .unlocked] {
            let epoch = ContentLockEpoch(scope: ContentLockScope(snapshot: snapshot), catalog: 0)
            #expect(DownloadLockVisibility.visible(rows, epoch: epoch, verdicts: nil) == rows)
            #expect(!DownloadLockVisibility.isAwaitingVerdict(epoch: epoch, verdicts: nil))
        }
    }

    @Test func listShowsNothingUntilAVerdictOfTheSameEpochExists() {
        let rows = [download(id: "1"), download(id: "2")]
        let epoch = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 3)
        #expect(DownloadLockVisibility.visible(rows, epoch: epoch, verdicts: nil).isEmpty)
        #expect(DownloadLockVisibility.isAwaitingVerdict(epoch: epoch, verdicts: nil))
        let fresh = DownloadLockVerdicts(epoch: epoch, allowedIDs: [rows[0].id])
        #expect(DownloadLockVisibility.visible(rows, epoch: epoch, verdicts: fresh) == [rows[0]])
        #expect(!DownloadLockVisibility.isAwaitingVerdict(epoch: epoch, verdicts: fresh))
    }

    @Test func verdictsOfAnotherEpochAreNeverShown() {
        let rows = [download(id: "1")]
        let old = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 1)
        let afterImport = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 2)
        let verdicts = DownloadLockVerdicts(epoch: old, allowedIDs: Set(rows.map(\.id)))
        #expect(DownloadLockVisibility.visible(rows, epoch: afterImport, verdicts: verdicts).isEmpty)
        #expect(DownloadLockVisibility.isAwaitingVerdict(epoch: afterImport, verdicts: verdicts))
        // Wieder offen: Alles zeigt, auch mit altem Urteil.
        let open = ContentLockEpoch(scope: .off, catalog: 0)
        #expect(DownloadLockVisibility.visible(rows, epoch: open, verdicts: verdicts) == rows)
    }

    @Test func rowAddedAfterTheVerdictStaysHiddenUnderLock() {
        let known = download(id: "1")
        let epoch = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 0)
        let verdicts = DownloadLockVerdicts(epoch: epoch, allowedIDs: [known.id])
        let fresh = download(id: "2")
        #expect(DownloadLockVisibility.visible([known, fresh], epoch: epoch, verdicts: verdicts) == [known])
    }

    // MARK: - Gesperrte Inhalte anzeigen (B-919)

    private func ids(_ rows: DownloadSnapshot...) -> Set<UUID> { Set(rows.map(\.id)) }

    @Test func enforcedVerdictsNameTheHiddenRowsAndOfferTheFooter() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "XXX Movies")
        group(container, kind: .vod, title: "Kino")
        let adult = download(id: "1", groupTitle: "XXX Movies")
        let normal = download(id: "2", groupTitle: "Kino")
        try container.mainContext.save()
        let epoch = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 0)
        let verdicts = try #require(await ContentLockResolver.make(modelContainer: container)
            .downloadLockVerdicts([adult, normal], epoch: epoch))
        #expect(verdicts.allowedIDs == [normal.id])
        #expect(verdicts.lockedIDs == [adult.id])
        #expect(DownloadLockVisibility.hasHiddenLocked(currentIDs: ids(adult, normal), epoch: epoch, verdicts: verdicts))
        #expect(DownloadLockVisibility.markedLockedIDs(currentIDs: ids(adult, normal), epoch: epoch, verdicts: verdicts).isEmpty)
        // Ist der verborgene Download inzwischen entfernt, bietet das alte Urteil keine PIN-Aktion mehr an.
        #expect(!DownloadLockVisibility.hasHiddenLocked(currentIDs: ids(normal), epoch: epoch, verdicts: verdicts))
        // Urteil einer anderen Epoche bietet nichts an.
        let afterImport = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 1)
        #expect(!DownloadLockVisibility.hasHiddenLocked(currentIDs: ids(adult, normal), epoch: afterImport, verdicts: verdicts))
    }

    @Test func nothingLockedOffersNoFooter() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "Kino")
        let normal = download(id: "2", groupTitle: "Kino")
        try container.mainContext.save()
        let epoch = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 0)
        let verdicts = await ContentLockResolver.make(modelContainer: container)
            .downloadLockVerdicts([normal], epoch: epoch)
        #expect(!DownloadLockVisibility.hasHiddenLocked(currentIDs: ids(normal), epoch: epoch, verdicts: verdicts))
    }

    @Test func openSessionShowsEverythingAndMarksTheLockedRows() async throws {
        let container = try makeContainer()
        group(container, kind: .vod, title: "XXX Movies")
        group(container, kind: .vod, title: "Kino")
        let adult = download(id: "1", groupTitle: "XXX Movies")
        let normal = download(id: "2", groupTitle: "Kino")
        try container.mainContext.save()
        let list = try #require(ContentLockList(locksRecognizedAdult: true, lockedGroups: []))
        let open = ContentLockEpoch(scope: ContentLockScope(snapshot: .unlocked, marking: list), catalog: 0)
        let verdicts = await ContentLockResolver.make(modelContainer: container)
            .downloadLockVerdicts([adult, normal], epoch: open)
        #expect(DownloadLockVisibility.visible([adult, normal], epoch: open, verdicts: verdicts) == [adult, normal])
        #expect(DownloadLockVisibility.markedLockedIDs(currentIDs: ids(adult, normal), epoch: open, verdicts: verdicts) == [adult.id])
        #expect(DownloadLockVisibility.markedLockedIDs(currentIDs: ids(normal), epoch: open, verdicts: verdicts).isEmpty)
        #expect(!DownloadLockVisibility.hasHiddenLocked(currentIDs: ids(adult, normal), epoch: open, verdicts: verdicts))
        // Nach „Wieder sperren" markiert das alte Urteil nichts mehr — die Zeile ist dann verborgen.
        let relocked = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 0)
        #expect(DownloadLockVisibility.markedLockedIDs(currentIDs: ids(adult, normal), epoch: relocked, verdicts: verdicts).isEmpty)
        #expect(DownloadLockVisibility.visible([adult, normal], epoch: relocked, verdicts: verdicts).isEmpty)
    }

    @Test func withoutParentalControlThereIsNoVerdictAtAll() async throws {
        let container = try makeContainer()
        let rows = [download(id: "1")]
        for scope in [ContentLockScope.off, ContentLockScope(snapshot: .unlocked)] {
            let epoch = ContentLockEpoch(scope: scope, catalog: 0)
            #expect(await ContentLockResolver.make(modelContainer: container)
                .downloadLockVerdicts(rows, epoch: epoch) == nil)
        }
    }

    @Test func relockStaysOfferedForASessionOpenedHereUntilItCloses() {
        var offer = DownloadRelockOffer()
        // Sitzung anderswo geöffnet, ohne Antippen hier: kein eigener Rückweg.
        offer.sessionChanged(isOpen: true)
        #expect(!offer.offersRelock)
        offer.sessionChanged(isOpen: false)
        // Von hier entsperrt: bleibt, bis die Sitzung schließt.
        offer.unlockRequested()
        offer.sessionChanged(isOpen: true)
        #expect(offer.offersRelock)
        offer.sessionChanged(isOpen: true)
        #expect(offer.offersRelock)
        offer.sessionChanged(isOpen: false)
        #expect(!offer.offersRelock)
        // Nach dem Sperren nicht von selbst wieder da.
        offer.sessionChanged(isOpen: true)
        #expect(!offer.offersRelock)
    }

    // MARK: - Additives lokales Feld

    @Test func offlineDownloadGroupTitleIsOptionalAndLocalOnly() throws {
        let row = OfflineDownload(streamID: "1", sourceID: source, kind: .vod, displayTitle: "T")
        #expect(row.groupTitle == nil)
        let withGroup = OfflineDownload(
            streamID: "1", sourceID: source, kind: .vod, displayTitle: "T", groupTitle: "Kino"
        )
        #expect(withGroup.groupTitle == "Kino")
        let syncedNames = ModelContainerFactory.syncedTypes.map { String(describing: $0) }
        #expect(!syncedNames.contains("OfflineDownload"))
        let localNames = ModelContainerFactory.localTypes.map { String(describing: $0) }
        #expect(localNames.contains("OfflineDownload"))
    }
}

// MARK: - Plakat-Nachladen unter der Lese-Epoche (B-954)

extension ContentLockDownloadsTests {
    @Test func artworkHealingFollowsEveryEpochState() throws {
        let adult = download(id: "1", groupTitle: "XXX Movies")
        let normal = download(id: "2", groupTitle: "Kino")
        let fresh = download(id: "3", groupTitle: "Neu")
        let rows = [adult, normal]

        // 1. Jugendschutz aus / offene Sitzung (mit und ohne Markierungsliste): alle erlaubt, kein Urteil nötig.
        let list = try #require(ContentLockList(locksRecognizedAdult: true, lockedGroups: []))
        let openScopes: [ContentLockScope] = [
            .off,
            ContentLockScope(snapshot: .unlocked),
            ContentLockScope(snapshot: .unlocked, marking: list)
        ]
        for scope in openScopes {
            let epoch = ContentLockEpoch(scope: scope, catalog: 0)
            #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: epoch, verdicts: nil) == rows)
            #expect(DownloadLockVisibility.permitsArtworkHealing(downloadID: adult.id, epoch: epoch, verdicts: nil))
            #expect(DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: epoch, verdicts: nil))
        }

        // 2. Alles gesperrt (z. B. Schlüsselbund unlesbar): nie erlaubt.
        let lockAll = ContentLockEpoch(scope: ContentLockScope(snapshot: .lockEverything), catalog: 0)
        #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: lockAll, verdicts: nil).isEmpty)
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: lockAll, verdicts: nil))
        let emptyVerdicts = DownloadLockVerdicts(epoch: lockAll, allowedIDs: [], lockedIDs: ids(adult, normal))
        #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: lockAll, verdicts: emptyVerdicts).isEmpty)
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: lockAll, verdicts: emptyVerdicts))

        // 3. Greifende Sperre ohne Urteil: fail-closed, nichts nachladen.
        let enforcedEpoch = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 1)
        #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: enforcedEpoch, verdicts: nil).isEmpty)
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: enforcedEpoch, verdicts: nil))
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: adult.id, epoch: enforcedEpoch, verdicts: nil))

        // 4. Greifende Sperre mit gültigem Urteil derselben Epoche: nur erlaubte Zeilen, weder gesperrte noch neue.
        let verdicts = DownloadLockVerdicts(epoch: enforcedEpoch, allowedIDs: [normal.id], lockedIDs: [adult.id])
        #expect(
            DownloadLockVisibility.artworkHealingCandidates([adult, normal, fresh], epoch: enforcedEpoch, verdicts: verdicts)
                == [normal]
        )
        #expect(DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: enforcedEpoch, verdicts: verdicts))
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: adult.id, epoch: enforcedEpoch, verdicts: verdicts))
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: fresh.id, epoch: enforcedEpoch, verdicts: verdicts))

        // 5. Epochenwechsel (Katalog-Zähler oder Sperrliste): älteres Urteil verliert sofort seine Geltung.
        let afterImport = ContentLockEpoch(scope: ContentLockScope(snapshot: enforced()), catalog: 2)
        #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: afterImport, verdicts: verdicts).isEmpty)
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: afterImport, verdicts: verdicts))

        let stricterList = enforced(locked: [key(.vod, "Kino")])
        let afterLockChange = ContentLockEpoch(scope: ContentLockScope(snapshot: stricterList), catalog: 1)
        #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: afterLockChange, verdicts: verdicts).isEmpty)
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: afterLockChange, verdicts: verdicts))

        // 6. Wieder-Sperren nach offener Sitzung: Urteil der offenen Sitzung erlaubt nichts mehr.
        let unlockedEpoch = ContentLockEpoch(scope: ContentLockScope(snapshot: .unlocked, marking: list), catalog: 1)
        let unlockedVerdicts = DownloadLockVerdicts(epoch: unlockedEpoch, allowedIDs: ids(adult, normal), lockedIDs: [adult.id])
        #expect(DownloadLockVisibility.artworkHealingCandidates(rows, epoch: enforcedEpoch, verdicts: unlockedVerdicts).isEmpty)
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: normal.id, epoch: enforcedEpoch, verdicts: unlockedVerdicts))
        #expect(!DownloadLockVisibility.permitsArtworkHealing(downloadID: adult.id, epoch: enforcedEpoch, verdicts: unlockedVerdicts))
    }
}
