import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 8: Xtream-Folgen leben in einem eigenen Nummernraum und werden nie als Serienzeile gesucht.
@MainActor
struct ContentLockXtreamEpisodeTests {
    private let source = UUID()

    private func makeContainer() throws -> ModelContainer {
        try ModelContainerFactory.makeInMemoryContainer()
    }

    private func channel(
        _ container: ModelContainer, id: String, name: String? = nil, kind: ChannelKind, group: String?
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name ?? id, groupTitle: group, kind: kind, sourceID: source
        ))
    }

    private func group(
        _ container: ModelContainer, kind: ChannelKind, title: String?, count: Int = 10, adult: Int = 0
    ) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: kind, groupTitle: title, channelCount: count, adultChannelCount: adult
        ))
    }

    private func key(_ kind: ChannelKind, _ title: String?) -> HiddenGroupKey {
        HiddenGroupKey(sourceID: source, kind: kind, groupTitle: title)
    }

    private func verdict(
        _ container: ModelContainer, _ target: ContentLockTarget, _ snapshot: ContentLockSnapshot
    ) async throws -> ContentLockVerdict {
        try container.mainContext.save()
        return await ContentLockResolver.make(modelContainer: container).verdict(for: target, snapshot: snapshot)
    }

    private func enforced(
        recognized: Bool = true, locked: Set<HiddenGroupKey> = [], exempt: Set<HiddenGroupKey> = [],
        channels: Set<LockedChannelKey> = []
    ) -> ContentLockSnapshot {
        .enforced(ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: locked, exemptGroups: exempt, lockedChannels: channels
        )!)
    }

    private func movie(_ id: String) -> ContentLockTarget {
        .channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: id))
    }

    private func xtreamEpisode(
        id: String, group: String? = nil, series: String? = "Folgenserie", parent: String? = nil,
        oldDownload: Bool = false
    ) -> ContentLockTarget {
        .playable(
            sourceID: source, kind: .series, streamID: id, groupTitle: group, seriesTitle: series,
            allowsMissingRow: oldDownload, parentSeriesStreamID: parent, isXtreamEpisode: true
        )
    }

    @Test func episodeIDEqualToALockedSeriesIDNeverTakesThatSeriesCategory() async throws {
        let container = try makeContainer()
        // Die Folge 4711 einer anderen Serie trägt zufällig dieselbe Zahl wie die gesperrte Serie 4711.
        channel(container, id: "4711", name: "Gesperrte Serie", kind: .series, group: "Erotik Serien")
        group(container, kind: .series, title: "Erotik Serien")
        let locked = enforced(locked: [key(.series, "Erotik Serien")])
        // Alter Download ohne Zuordnung: Nutzerentscheid 5, sichtbar — nicht „gesperrt" durch die Fremdserie.
        #expect(try await verdict(container, xtreamEpisode(id: "4711", series: "Andere Serie", oldDownload: true), locked) == .allowed)
        // Umgekehrt: Eine erlaubte Fremdserie mit gleicher Nummer macht eine gesperrte Folge nicht erlaubt.
        let other = try makeContainer()
        channel(other, id: "4711", name: "Harmlos", kind: .series, group: "Krimi")
        channel(other, id: "100", name: "Geheime Serie", kind: .series, group: "Erotik Serien")
        group(other, kind: .series, title: "Krimi")
        group(other, kind: .series, title: "Erotik Serien")
        let lockedOther = enforced(locked: [key(.series, "Erotik Serien")])
        let download = xtreamEpisode(id: "4711", series: "Geheime Serie", oldDownload: true)
        #expect(try await verdict(other, download, lockedOther) == .locked)
        // Ein festgehaltener Gruppentitel entscheidet allein; die Fremdserie 4711 (Krimi) spielt keine Rolle.
        let stored = xtreamEpisode(id: "4711", group: "Erotik Serien", series: "Geheime Serie", oldDownload: true)
        #expect(try await verdict(other, stored, lockedOther) == .locked)
    }

    @Test func onlineXtreamEpisodeWithoutParentIsLockedUnderAnEnforcingLock() async throws {
        let container = try makeContainer()
        channel(container, id: "9999", name: "Harmlos", kind: .series, group: "Krimi")
        channel(container, id: "100", name: "Folgenserie", kind: .series, group: "Krimi")
        group(container, kind: .series, title: "Krimi")
        let target = xtreamEpisode(id: "9999")
        #expect(try await verdict(container, target, enforced()) == .locked)
        // Ohne greifende Sperre kein Katalogzugriff und keine Sperre.
        #expect(try await verdict(container, target, .unlocked) == .allowed)
    }

    @Test func onlineXtreamEpisodeWithParentIsDecidedByTheParentsCurrentCategory() async throws {
        let container = try makeContainer()
        channel(container, id: "100", name: "Folgenserie", kind: .series, group: "Erotik Serien")
        // Die Folge-Kennung ist zugleich Kennung einer harmlosen Serie: Sie darf nicht mitzählen.
        channel(container, id: "9999", name: "Zufall", kind: .series, group: "Krimi")
        group(container, kind: .series, title: "Erotik Serien")
        group(container, kind: .series, title: "Krimi")
        let target = xtreamEpisode(id: "9999", parent: "100")
        #expect(try await verdict(container, target, enforced(locked: [key(.series, "Erotik Serien")])) == .locked)
        #expect(try await verdict(container, target, enforced(recognized: false, locked: [key(.series, "Krimi")])) == .allowed)
        #expect(try await verdict(container, xtreamEpisode(id: "9999", parent: "404"), enforced()) == .locked)
    }

    @Test func downloadTargetMarksXtreamEpisodesButNotM3UEpisodes() {
        func target(key: String?) -> ContentLockTarget {
            .download(DownloadSnapshot(
                id: UUID(), streamID: "1", sourceID: source, kind: .series, displayTitle: "T",
                episodeSeriesTitle: "S", containerExtension: nil, normalizedStreamKey: key,
                currentAttemptID: nil, retainedAttemptIDs: [], relativeFilePath: nil, byteCount: 0,
                expectedByteCount: nil, allowsCellular: false, cellularStalled: false,
                cellularSynthesized: false, status: .completed, failureReason: nil, createdAt: Date(),
                providerArtworkURL: nil
            ))
        }
        #expect(target(key: nil) == .playable(
            sourceID: source, kind: .series, streamID: "1", groupTitle: nil, seriesTitle: "S",
            allowsMissingRow: true, parentSeriesStreamID: nil, isXtreamEpisode: true
        ))
        #expect(target(key: "m3u-key") == .playable(
            sourceID: source, kind: .series, streamID: "1", groupTitle: nil, seriesTitle: "S",
            allowsMissingRow: true, parentSeriesStreamID: nil, isXtreamEpisode: false
        ))
    }

    // MARK: - Gespeicherte Download-Kategorie schließt die heutige Serie nicht kurz

    private func download(
        id: String = "5001", group: String? = nil, series: String? = "Folgenserie", parent: String? = nil
    ) -> DownloadSnapshot {
        DownloadSnapshot(
            id: UUID(), streamID: id, sourceID: source, kind: .series, displayTitle: "T",
            episodeSeriesTitle: series, containerExtension: nil, normalizedStreamKey: nil,
            currentAttemptID: nil, retainedAttemptIDs: [], relativeFilePath: nil, byteCount: 0,
            expectedByteCount: nil, allowsCellular: false, cellularStalled: false,
            cellularSynthesized: false, status: .completed, failureReason: nil, createdAt: Date(),
            providerArtworkURL: nil, groupTitle: group, parentSeriesStreamID: parent
        )
    }

    /// Das Player-Ziel, das `PlayerScreen+Gate` aus demselben Download baut (`PlayableItem(download:)`).
    private func playerTarget(_ download: DownloadSnapshot) -> ContentLockTarget {
        let item = PlayableItem(download: download)
        return .playable(
            sourceID: item.sourceID, kind: item.kind, streamID: item.streamID, groupTitle: item.groupTitle,
            seriesTitle: item.seriesTitle, allowsMissingRow: item.localDownloadID != nil,
            parentSeriesStreamID: item.parentSeriesStreamID, isXtreamEpisode: item.isXtreamEpisode
        )
    }

    @Test func storedAllowedCategoryDoesNotShortCircuitALockedCurrentParent() async throws {
        let container = try makeContainer()
        // Die Serie lag beim Einreihen in „Krimi" und liegt nach einem Import in „Privat".
        channel(container, id: "100", name: "Folgenserie", kind: .series, group: "Privat")
        group(container, kind: .series, title: "Privat")
        group(container, kind: .series, title: "Krimi")
        let locked = enforced(locked: [key(.series, "Privat")])
        let row = download(group: "Krimi", parent: "100")
        #expect(try await verdict(container, .download(row), locked) == .locked)
        #expect(try await verdict(container, playerTarget(row), locked) == .locked)
        // Gespeicherte Kategorie gesperrt, Serie heute woanders: auch das sperrt (jede gesperrte Zuordnung sperrt).
        let allowedNow = enforced(locked: [key(.series, "Krimi")])
        #expect(try await verdict(container, .download(row), allowedNow) == .locked)
        // Beides erlaubt.
        #expect(try await verdict(container, .download(row), enforced(recognized: false, locked: [key(.series, "Drama")])) == .allowed)
    }

    @Test func downloadWithAParentWhoseRowIsMissingIsLocked() async throws {
        let container = try makeContainer()
        group(container, kind: .series, title: "Krimi")
        let row = download(group: "Krimi", parent: "404")
        #expect(try await verdict(container, .download(row), enforced()) == .locked)
        #expect(try await verdict(container, playerTarget(row), enforced()) == .locked)
    }

    @Test func oldDownloadWithoutAnyMappingStaysAllowed() async throws {
        let container = try makeContainer()
        group(container, kind: .series, title: "Privat")
        let row = download(series: "Unbekannte Serie")
        let locked = enforced(locked: [key(.series, "Privat")])
        #expect(try await verdict(container, .download(row), locked) == .allowed)
        #expect(try await verdict(container, playerTarget(row), locked) == .allowed)
    }

    @Test func oldDownloadWithStoredTitleAndNoParentAlsoChecksTheUniqueSeriesTitle() async throws {
        let container = try makeContainer()
        channel(container, id: "100", name: "Folgenserie", kind: .series, group: "Privat")
        group(container, kind: .series, title: "Privat")
        group(container, kind: .series, title: "Krimi")
        let locked = enforced(locked: [key(.series, "Privat")])
        let row = download(group: "Krimi")
        #expect(try await verdict(container, .download(row), locked) == .locked)
        #expect(try await verdict(container, playerTarget(row), locked) == .locked)
        // Mehrdeutig: nie erlaubt.
        let twin = try makeContainer()
        channel(twin, id: "1", name: "Folgenserie", kind: .series, group: "Krimi")
        channel(twin, id: "2", name: "Folgenserie", kind: .series, group: "Drama")
        #expect(try await verdict(twin, .download(row), enforced()) == .locked)
        // Serie nicht auffindbar: Der gespeicherte, erlaubte Titel genügt.
        let none = try makeContainer()
        group(none, kind: .series, title: "Krimi")
        #expect(try await verdict(none, .download(row), enforced()) == .allowed)
    }

    @Test func downloadCarriesItsParentIntoTheTargetAndThePlayerItem() {
        let row = download(group: "Krimi", parent: "100")
        #expect(PlayableItem(download: row).parentSeriesStreamID == "100")
        #expect(ContentLockTarget.download(row) == .playable(
            sourceID: source, kind: .series, streamID: "5001", groupTitle: "Krimi", seriesTitle: "Folgenserie",
            allowsMissingRow: true, parentSeriesStreamID: "100", isXtreamEpisode: true
        ))
    }

    // MARK: - Weiterschauen: Titel statt Folgen-Kennung

    private func continueTarget(id: String, series: String) -> ContentLockTarget {
        .playable(
            sourceID: source, kind: .series, streamID: id, groupTitle: nil, seriesTitle: series,
            allowsMissingRow: false, isXtreamEpisode: true, resolvesSeriesByTitle: true
        )
    }

    @Test func continueWatchingEpisodesFollowTheirSeriesNotAForeignRowWithTheSameID() async throws {
        let container = try makeContainer()
        // Gesperrte Serie A (Kennung 100) und erlaubte Serie B (Kennung 9999).
        channel(container, id: "100", name: "Serie A", kind: .series, group: "Privat")
        channel(container, id: "9999", name: "Serie B", kind: .series, group: "Krimi")
        group(container, kind: .series, title: "Privat")
        group(container, kind: .series, title: "Krimi")
        let locked = enforced(locked: [key(.series, "Privat")])
        // Eine Folge von A trägt zufällig die Kennung 9999 von B: Sie ist gesperrt.
        #expect(try await verdict(container, continueTarget(id: "9999", series: "Serie A"), locked) == .locked)
        // Eine Folge von B trägt zufällig die Kennung 100 von A: Sie ist erlaubt.
        #expect(try await verdict(container, continueTarget(id: "100", series: "Serie B"), locked) == .allowed)
        // Unbekannte oder fehlende Serie: gesperrt.
        #expect(try await verdict(container, continueTarget(id: "1", series: "Unbekannt"), locked) == .locked)
    }
}
