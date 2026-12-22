import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-876 PR 7b: Eine Xtream-Folge trägt die Kennung ihrer Elternserie. Die Zielprüfung
/// schlägt die Serienzeile **in ihrer eigenen Klammer** nach und urteilt über deren heutige Kategorie —
/// ein alter Gruppentitel ist nie ein Freigabebeweis.
@MainActor
struct EpisodeParentSeriesTests {
    private let source = UUID()
    private let generationA = UUID()
    private let generationB = UUID()
    private let container: ModelContainer
    private let locked = ContentLockSnapshot.enforced(ContentLockList()!)

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generationA, for: kind) }
        container.mainContext.insert(meta)
    }

    private var readsB: ChannelFetch.GenerationReader {
        let generation = generationB
        return { _, _ in generation }
    }

    private func insertGroup(_ title: String, adult: Int, generation: UUID) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .series, groupTitle: title, channelCount: 10,
            generation: generation, adultChannelCount: adult
        ))
    }

    private func insertSeries(_ id: String, name: String, group: String, generation: UUID) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: name, groupTitle: group, kind: .series, sourceID: source, generation: generation
        ))
    }

    private func episode(parent: String?, group: String? = nil) -> ContentLockTarget {
        .playable(
            sourceID: source, kind: .series, streamID: "9999", groupTitle: group, seriesTitle: "Doppelt",
            parentSeriesStreamID: parent
        )
    }

    private func verdict(_ target: ContentLockTarget, reader: ChannelFetch.GenerationReader? = nil) async throws
        -> ContentLockVerdict {
        try container.mainContext.save()
        return await ContentLockResolver.make(modelContainer: container)
            .verdict(for: target, snapshot: locked, generationReader: reader)
    }

    /// Das alte Item bleibt erhalten; die Serie liegt in B in einer neu erkannten Kategorie → gesperrt.
    @Test func anOldEpisodeItemIsLockedWhenItsParentMovedIntoARecognizedCategory() async throws {
        insertGroup("Krimi", adult: 0, generation: generationA)
        insertGroup("Privat", adult: 0, generation: generationA)
        insertSeries("S1", name: "Doppelt", group: "Krimi", generation: generationA)
        insertGroup("Krimi", adult: 0, generation: generationB)
        insertGroup("Privat", adult: 10, generation: generationB)
        insertSeries("S1", name: "Doppelt", group: "Privat", generation: generationB)
        // Das Item wurde unter „Krimi“ (A) erzeugt und trägt den alten Titel mit — er zählt nicht mehr.
        #expect(try await verdict(episode(parent: "S1"), reader: nil) == .allowed)
        #expect(try await verdict(episode(parent: "S1"), reader: readsB) == .locked)
    }

    /// Gleichnamige Serien bleiben über ihre Kennung unterscheidbar.
    @Test func sameNamedSeriesStayDistinguishableByTheirIdentity() async throws {
        insertGroup("Krimi", adult: 0, generation: generationA)
        insertGroup("Erotik Serien", adult: 10, generation: generationA)
        insertSeries("S1", name: "Doppelt", group: "Krimi", generation: generationA)
        insertSeries("S2", name: "Doppelt", group: "Erotik Serien", generation: generationA)
        #expect(try await verdict(episode(parent: "S1")) == .allowed)
        #expect(try await verdict(episode(parent: "S2")) == .locked)
        // Ohne Elternkennung bleibt es bei „eindeutig oder gesperrt“.
        #expect(try await verdict(episode(parent: nil)) == .locked)
    }

    /// Fehlt die Serienzeile in der aktuellen Generation, ist die Folge gesperrt — auch mit passendem Titel.
    @Test func aMissingParentRowIsLockedEvenWithAMatchingTitle() async throws {
        insertGroup("Krimi", adult: 0, generation: generationA)
        insertSeries("S1", name: "Doppelt", group: "Krimi", generation: generationA)
        #expect(try await verdict(episode(parent: "S1")) == .allowed)
        #expect(try await verdict(episode(parent: "weg", group: "Krimi")) == .locked)
        // In B existiert S1 nicht mehr.
        insertGroup("Krimi", adult: 0, generation: generationB)
        #expect(try await verdict(episode(parent: "S1", group: "Krimi"), reader: readsB) == .locked)
    }

    /// Alter Download ohne Elternkennung bleibt unter der Regel „fehlende Zeile erlaubt“ (Entscheid 5).
    @Test func anOldDownloadWithoutParentStaysUnderTheMissingRowRule() async throws {
        insertGroup("Krimi", adult: 0, generation: generationA)
        let download = ContentLockTarget.playable(
            sourceID: source, kind: .series, streamID: "9999", groupTitle: nil, seriesTitle: nil,
            allowsMissingRow: true
        )
        #expect(try await verdict(download) == .allowed)
    }

    @Test func theEpisodeItemCarriesTheParentIdentityAndKeepsTheSeriesTitleRules() throws {
        let episode = XtreamEpisode(id: 77, episodeNum: 1, title: "Folge 1", containerExtension: "mkv", season: 1)
        let item = try #require(PlayableItem(
            episode: episode, seriesTitle: "Doppelt", sourceID: source, parentSeriesStreamID: "S1"
        ))
        #expect(item.parentSeriesStreamID == "S1")
        #expect(item.groupTitle == nil)
        #expect(item.seriesTitle == "Doppelt")
        #expect(item.title == EpisodeDisplayTitle.compose(seriesTitle: "Doppelt", episodeTitle: "Folge 1"))
        #expect(item.id == "\(source.uuidString)/series/77")
    }
}
