import Testing
import Foundation
import SwiftData
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-823: Schreibweg, Lese-Aktor, Positivliste und Quellenlöschung der gespeicherten Folgenliste.
@Suite struct SeriesEpisodeListStoreTests {
    /// Antwort wie ein Panel sie schickt — samt Feldern, die NIE auf die Platte dürfen.
    private static let panelJSON = """
    {
      "info": {"name": "Serie", "cover": "http://panel.example/cover.jpg", "plot": "Handlung",
               "cast": "A, B", "genre": "Drama", "category_id": "3", "tmdb": "99"},
      "seasons": [{"season_number": 1, "name": "Staffel 1", "overview": "x", "cover": "http://panel.example/s.jpg"}],
      "episodes": {
        "1": [
          {"id": "101", "episode_num": 1, "title": "Pilot", "container_extension": "mkv", "season": 1,
           "direct_source": "http://panel.example:8080/series/nutzer/geheim123/101.mkv",
           "custom_sid": "geheim-sid",
           "info": {"movie_image": "http://user:pass@panel.example/img/1.jpg", "plot": "Folgentext",
                    "duration_secs": 2700, "duration": "00:45:00"}},
          {"id": "102", "episode_num": 2, "title": "Zwei", "container_extension": "mp4", "season": 1,
           "info": {"movie_image": "https://img.example/2.jpg", "plot": "Text 2"}}
        ],
        "2": [{"id": "201", "episode_num": 1, "title": "Neu", "container_extension": "mkv", "season": 2}]
      }
    }
    """

    private func panelInfo() throws -> XtreamSeriesInfo {
        try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(Self.panelJSON.utf8))
    }

    private struct Rig {
        let container: ModelContainer
        let repo: ChannelCacheRepository
        let cache: SeriesEpisodeListCache
    }

    private func makeRig() throws -> Rig {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return Rig(
            container: container, repo: ChannelCacheRepository.make(modelContainer: container),
            cache: SeriesEpisodeListCache.make(modelContainer: container)
        )
    }

    private func count(_ container: ModelContainer, _ sourceID: UUID? = nil) throws -> Int {
        let context = ModelContext(container)
        guard let sourceID else { return try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>()) }
        return try context.fetchCount(FetchDescriptor<CachedSeriesEpisodeList>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
    }

    // MARK: - Nutzlast

    @Test func payloadCarriesOnlyThePositiveListFields() {
        func names(_ value: Any) -> Set<String> { Set(Mirror(reflecting: value).children.compactMap(\.label)) }
        // B-840: Wertung und Erscheinungsjahr sind Anzeigewerte ohne Zugangsdaten und kamen dazu.
        #expect(names(SeriesEpisodeListPayload.Series()) == [
            "name", "plot", "cast", "genre", "providerTMDBID", "rating", "releaseYear", "backdropURL"
        ])
        #expect(names(SeriesEpisodeListPayload.Episode()) == [
            "id", "episodeNum", "season", "title", "containerExtension", "imageURL", "plot",
            "durationSeconds", "durationText"
        ])
        #expect(names(SeriesEpisodeListPayload.Season(number: 1, episodes: [])) == ["number", "episodes"])
    }

    /// Secret-Probe: Weder die Abspiel-Adresse (`direct_source`), noch Zugangsdaten in einer
    /// Bild-Adresse, noch sonstige Panel-Felder erreichen die gespeicherten Bytes.
    @Test func secretsNeverReachTheStoredBytes() throws {
        let payload = SeriesEpisodeListPayload(try panelInfo())
        let json = try #require(String(data: try JSONEncoder().encode(payload), encoding: .utf8))
        for secret in ["direct_source", "geheim123", "geheim-sid", "user:pass", "pass@", "nutzer", "8080", "panel.example"] {
            #expect(!json.contains(secret), "\(secret) darf nicht gespeichert werden")
        }
        let episodes = payload.seasons.flatMap(\.episodes)
        #expect(episodes.first { $0.id == 101 }?.imageURL == nil)
        #expect(episodes.first { $0.id == 102 }?.imageURL == "https://img.example/2.jpg")
    }

    /// Bis zu den gespeicherten Bytes: Stream-Pfade, Zugangsdaten in der Query und fremde Schemata
    /// werden nicht gespeichert, eine gewöhnliche Bild-Adresse bleibt.
    @Test func credentialShapedImageURLsNeverReachTheStoredBytes() async throws {
        let rig = try makeRig()
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: rig.container)
        let bad = [
            "https://panel.example/series/alice/secret/101.mkv",
            "https://panel.example/image.jpg?username=alice&password=secret",
            "file:///tmp/image.jpg",
            "https://panel.example/movie/alice/secret/5.mp4",
            "https://panel.example/live/alice/secret/9.ts",
            "https://panel.example/img.jpg?token=abc",
            "https://panel.example/stream.m3u8"
        ]
        let episodes = (bad + ["https://img.example/ok.jpg"]).enumerated().map { index, url in
            "{\"id\": \"\(index + 1)\", \"episode_num\": \(index + 1), \"season\": 1, \"title\": \"T\", \"info\": {\"movie_image\": \"\(url)\"}}"
        }.joined(separator: ",")
        let json = "{\"info\": {\"name\": \"S\"}, \"episodes\": {\"1\": [\(episodes)]}}"
        let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(json.utf8))
        try await rig.repo.storeSeriesEpisodeList(SeriesEpisodeListPayload(info), sourceID: source, seriesID: "1")

        let row = try #require(try ModelContext(rig.container).fetch(FetchDescriptor<CachedSeriesEpisodeList>()).first)
        let stored = try #require(String(data: row.payload, encoding: .utf8))
        for secret in ["alice", "secret", "token=abc", "file:", ".mkv", ".mp4", ".ts", "m3u8", "username"] {
            #expect(!stored.contains(secret), "\(secret) darf nicht in den gespeicherten Bytes stehen")
        }
        #expect(stored.contains("img.example") && stored.contains("ok.jpg"))
    }

    @Test func imageURLsWithUserInfoOrGarbageAreDropped() {
        #expect(SeriesEpisodeListPayload.safeImageURL("http://u:p@host/a.jpg") == nil)
        #expect(SeriesEpisodeListPayload.safeImageURL("http://u@host/a.jpg") == nil)
        #expect(SeriesEpisodeListPayload.safeImageURL("") == nil)
        #expect(SeriesEpisodeListPayload.safeImageURL(nil) == nil)
        #expect(SeriesEpisodeListPayload.safeImageURL("https://host/a.jpg?x=1") == "https://host/a.jpg?x=1")
    }

    // MARK: - Schreiben und Lesen

    @Test func storedListComesBackWithTextsAndImages() async throws {
        let rig = try makeRig()
        let (container, repo, cache) = (rig.container, rig.repo, rig.cache)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        try await repo.storeSeriesEpisodeList(SeriesEpisodeListPayload(try panelInfo()), sourceID: source, seriesID: "7")

        let hit = try #require(try await cache.cached(sourceID: source, seriesID: "7"))
        #expect(hit.info.info?.name == "Serie")
        #expect(hit.info.info?.plot == "Handlung")
        #expect(hit.info.info?.tmdbID == 99)
        #expect(hit.info.episodesBySeasonNumber.keys.sorted() == [1, 2])
        let second = try #require(hit.info.episodesBySeasonNumber[1]?.last)
        #expect(second.title == "Zwei")
        #expect(second.info?.plot == "Text 2")
        #expect(second.info?.image == "https://img.example/2.jpg")
        #expect(hit.info.episodesBySeasonNumber[2]?.first?.info == nil)
        #expect(try await cache.cached(sourceID: source, seriesID: "8") == nil)
        #expect(try await cache.cached(sourceID: UUID(), seriesID: "7") == nil)
    }

    @Test func episodeImageIsFoundByEpisodeID() async throws {
        let rig = try makeRig()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: rig.container)
        try await rig.cache.store(try panelInfo(), sourceID: sourceID, seriesID: "7")
        let hit = try await rig.cache.episodeImage(episodeID: "102", sourceID: sourceID, seriesIDs: ["7"])
        #expect(hit == StoredEpisodeImage(seriesID: "7", imageURL: "https://img.example/2.jpg"))
    }

    /// Mehrere Fassungen desselben Titels: Die Liste mit der Folge entscheidet, nicht die Reihenfolge.
    @Test func episodeImageSkipsListsWithoutTheEpisode() async throws {
        let rig = try makeRig()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: rig.container)
        try await rig.cache.store(try panelInfo(), sourceID: sourceID, seriesID: "7")
        let hit = try await rig.cache.episodeImage(
            episodeID: "102", sourceID: sourceID, seriesIDs: ["fehlt", "7"]
        )
        #expect(hit?.seriesID == "7")
        let miss = try await rig.cache.episodeImage(episodeID: "999", sourceID: sourceID, seriesIDs: ["7"])
        #expect(miss == nil)
    }

    /// Die Folge steht in der Liste, nur ohne Bild: ein Treffer, kein Fehltreffer.
    @Test func episodeWithoutImageIsStillAHit() async throws {
        let rig = try makeRig()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: rig.container)
        try await rig.cache.store(try panelInfo(), sourceID: sourceID, seriesID: "7")
        let hit = try await rig.cache.episodeImage(episodeID: "201", sourceID: sourceID, seriesIDs: ["7"])
        #expect(hit == StoredEpisodeImage(seriesID: "7", imageURL: nil))
    }

    @Test func episodeImageFollowsTheThirtyDayLimit() async throws {
        let rig = try makeRig()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: rig.container)
        let now = Date()
        let old = now.addingTimeInterval(-SeriesEpisodeListCache.defaultMaxAge - 1)
        try await rig.cache.store(try panelInfo(), sourceID: sourceID, seriesID: "7", fetchedAt: old)
        let hit = try await rig.cache.episodeImage(
            episodeID: "102", sourceID: sourceID, seriesIDs: ["7"], now: now
        )
        #expect(hit == nil)
    }

    @Test func rewritingReplacesInsteadOfDuplicating() async throws {
        let rig = try makeRig()
        let (container, repo, cache) = (rig.container, rig.repo, rig.cache)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        let payload = SeriesEpisodeListPayload(try panelInfo())
        try await repo.storeSeriesEpisodeList(payload, sourceID: source, seriesID: "7")
        try await repo.storeSeriesEpisodeList(payload, sourceID: source, seriesID: "7")
        #expect(try count(container, source) == 1)
        #expect(try await cache.cached(sourceID: source, seriesID: "7") != nil)
    }

    @Test func listsOlderThanThirtyDaysAreAMiss() async throws {
        let rig = try makeRig()
        let (container, repo, cache) = (rig.container, rig.repo, rig.cache)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        let now = Date()
        let payload = SeriesEpisodeListPayload(try panelInfo())
        try await repo.storeSeriesEpisodeList(payload, sourceID: source, seriesID: "young", fetchedAt: now.addingTimeInterval(-29 * 86_400))
        try await repo.storeSeriesEpisodeList(payload, sourceID: source, seriesID: "old", fetchedAt: now.addingTimeInterval(-31 * 86_400))
        #expect(try await cache.cached(sourceID: source, seriesID: "young", now: now) != nil)
        #expect(try await cache.cached(sourceID: source, seriesID: "old", now: now) == nil)
    }

    /// Grenze exakt: 30 Tage = Treffer, 30 Tage + 1 s = Fehltreffer.
    @Test func theThirtyDayBoundaryIsInclusive() async throws {
        let rig = try makeRig()
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: rig.container)
        let now = Date()
        let payload = SeriesEpisodeListPayload(try panelInfo())
        try await rig.repo.storeSeriesEpisodeList(payload, sourceID: source, seriesID: "edge", fetchedAt: now.addingTimeInterval(-30 * 86_400))
        try await rig.repo.storeSeriesEpisodeList(payload, sourceID: source, seriesID: "over", fetchedAt: now.addingTimeInterval(-30 * 86_400 - 1))
        #expect(try await rig.cache.cached(sourceID: source, seriesID: "edge", now: now) != nil)
        #expect(try await rig.cache.cached(sourceID: source, seriesID: "over", now: now) == nil)
    }

    @Test func aDifferentPayloadVersionIsAMiss() async throws {
        let rig = try makeRig()
        let (container, cache) = (rig.container, rig.cache)
        let source = UUID()
        let data = try JSONEncoder().encode(SeriesEpisodeListPayload(try panelInfo()))
        let context = ModelContext(container)
        context.insert(CachedSeriesEpisodeList(sourceID: source, seriesID: "7", payload: data, payloadVersion: 99))
        try context.save()
        #expect(try await cache.cached(sourceID: source, seriesID: "7") == nil)
    }

    @Test func unreadableBytesAreAMissNotAnError() async throws {
        let rig = try makeRig()
        let (container, cache) = (rig.container, rig.cache)
        let source = UUID()
        let context = ModelContext(container)
        context.insert(CachedSeriesEpisodeList(sourceID: source, seriesID: "7", payload: Data([1, 2, 3])))
        try context.save()
        #expect(try await cache.cached(sourceID: source, seriesID: "7") == nil)
    }

}

extension SeriesEpisodeListStoreTests {
    // MARK: - Deckel

    @Test func theOldestListsAreEvictedBeyondTheCapacity() async throws {
        let rig = try makeRig()
        let (container, repo, cache) = (rig.container, rig.repo, rig.cache)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        let payload = SeriesEpisodeListPayload(try panelInfo())
        let base = Date()
        let capacity = ChannelCacheRepository.seriesEpisodeListCapacity
        for index in 0..<(capacity + 5) {
            try await repo.storeSeriesEpisodeList(
                payload, sourceID: source, seriesID: String(index),
                fetchedAt: base.addingTimeInterval(TimeInterval(index))
            )
        }
        #expect(try count(container) == capacity)
        #expect(try await cache.cached(sourceID: source, seriesID: "0", now: base) == nil)
        #expect(try await cache.cached(sourceID: source, seriesID: "4", now: base) == nil)
        #expect(try await cache.cached(sourceID: source, seriesID: "5", now: base) != nil)
        #expect(try await cache.cached(sourceID: source, seriesID: String(capacity + 4), now: base) != nil)
    }

    /// Zwei Quellen, getrennte Repository-Instanzen, gleichzeitig bei 199 vorhandenen Zeilen: Der
    /// Deckel gilt quellenübergreifend und hält dauerhaft.
    @Test func concurrentWritesFromTwoSourcesNeverExceedTheCapacity() async throws {
        let capacity = ChannelCacheRepository.seriesEpisodeListCapacity
        for round in 0..<8 {
            let container = try ModelContainerFactory.makeInMemoryContainer()
            let sourceA = UUID(), sourceB = UUID(), filler = UUID()
            for source in [sourceA, sourceB, filler] { try seedSource(sourceID: source, kind: .xtream, in: container) }
            let payload = SeriesEpisodeListPayload(try panelInfo())
            let base = Date().addingTimeInterval(-1_000_000)
            let seed = ChannelCacheRepository.make(modelContainer: container)
            for index in 0..<(capacity - 1) {
                try await seed.storeSeriesEpisodeList(
                    payload, sourceID: filler, seriesID: "f\(index)",
                    fetchedAt: base.addingTimeInterval(TimeInterval(index))
                )
            }
            #expect(try count(container) == capacity - 1)

            let repoA = ChannelCacheRepository.make(modelContainer: container)
            let repoB = ChannelCacheRepository.make(modelContainer: container)
            async let first: Bool = repoA.storeSeriesEpisodeList(payload, sourceID: sourceA, seriesID: "a\(round)")
            async let second: Bool = repoB.storeSeriesEpisodeList(payload, sourceID: sourceB, seriesID: "b\(round)")
            _ = try await (first, second)

            #expect(try count(container) <= capacity)
            let cache = SeriesEpisodeListCache.make(modelContainer: container)
            #expect(try await cache.cached(sourceID: sourceA, seriesID: "a\(round)") != nil)
            #expect(try await cache.cached(sourceID: sourceB, seriesID: "b\(round)") != nil)
        }
    }

    // MARK: - Quelle

    @Test func removeAllClearsTheListsOfThatSourceOnly() async throws {
        let rig = try makeRig()
        let (container, repo) = (rig.container, rig.repo)
        let gone = UUID(), kept = UUID()
        try seedSource(sourceID: gone, kind: .xtream, in: container)
        try seedSource(sourceID: kept, kind: .xtream, in: container)
        let payload = SeriesEpisodeListPayload(try panelInfo())
        try await repo.storeSeriesEpisodeList(payload, sourceID: gone, seriesID: "1")
        try await repo.storeSeriesEpisodeList(payload, sourceID: kept, seriesID: "1")
        try await repo.removeAll(sourceID: gone)
        #expect(try count(container, gone) == 0)
        #expect(try count(container, kept) == 1)
    }

    /// Spätantwort: Die Netzantwort trifft nach der Löschung der Quelle ein — nichts entsteht.
    @Test func aLateWriteAfterSourceRemovalIsRejected() async throws {
        let rig = try makeRig()
        let (container, repo) = (rig.container, rig.repo)
        let source = UUID()
        try seedSource(sourceID: source, kind: .xtream, in: container)
        let context = ModelContext(container)
        try context.delete(model: Source.self, where: #Predicate { $0.id == source })
        try context.save()
        try await repo.removeAll(sourceID: source)

        await #expect(performing: {
            try await repo.storeSeriesEpisodeList(SeriesEpisodeListPayload(try panelInfo()), sourceID: source, seriesID: "1")
        }, throws: { error in
            if case ImportError.sourceRemoved = error { return true }
            return false
        })
        #expect(try count(container, source) == 0)
    }
}

extension SeriesEpisodeListStoreTests {
    /// Gewöhnliche Bildverzeichnisse namens `series`/`movie` bleiben erhalten;
    /// nur die Xtream-Abspielform am Pfadanfang fällt weg, auch ohne Endung.
    @Test func ordinaryImagePathsWithSeriesOrMovieSegmentsAreKept() {
        let kept = [
            "https://img.example/images/series/42/episode-1.jpg",
            "https://artworks.thetvdb.com/banners/v4/series/82280/posters/68f6797060dcd.jpg",
            "https://artworks.thetvdb.com/banners/v4/movie/123/posters/456.jpg",
            "https://image.tmdb.org/t/p/w500/abc.jpg",
            "https://artworks.thetvdb.com/banners/episodes/82280/123.jpg"
        ]
        for url in kept {
            #expect(SeriesEpisodeListPayload.safeImageURL(url) == url, "\(url) muss erhalten bleiben")
        }
        #expect(SeriesEpisodeListPayload.safeImageURL("https://panel.example/live/alice/secret/9") == nil)
        #expect(SeriesEpisodeListPayload.safeImageURL("https://panel.example/series/alice/secret/101.jpg") == nil)
    }
}

/// B-840: Die gespeicherte Folgenliste trägt Wertung und Jahr in die Offline-Ansicht mit.
@Suite struct SeriesEpisodeListPayloadMetaTests {
    @Test func storedListKeepsRatingAndReleaseYear() throws {
        let info = XtreamSeriesInfo(
            info: XtreamSeriesDetail(
                name: "Serie", cover: nil, plot: nil, cast: nil, genre: "Drama", categoryID: nil,
                rating: "7.5", releaseDate: "2018-03-04"
            ),
            seasons: nil,
            episodesBySeasonNumber: [:]
        )
        let restored = SeriesEpisodeListPayload(info).makeInfo().info
        #expect(restored?.rating == "7.5")
        #expect(restored?.releaseYear == 2018)
    }

    /// Eine Liste aus der Zeit vor B-840 hat die Schlüssel nicht und dekodiert trotzdem.
    @Test func olderStoredListWithoutTheKeysStillDecodes() throws {
        let json = #"{"series":{"name":"Alt","genre":"Krimi"},"seasons":[]}"#
        let payload = try JSONDecoder().decode(SeriesEpisodeListPayload.self, from: Data(json.utf8))
        #expect(payload.series?.rating == nil)
        #expect(payload.series?.releaseYear == nil)
        #expect(payload.series?.genre == "Krimi")
        #expect(payload.series?.backdropURL == nil)
        #expect(payload.makeInfo().info?.backdropURL == nil)
    }

    /// B-889: Das Anbieter-Querbild übersteht Speichern und Wiederaufbau (Offline-Serienseite).
    @Test func storedListKeepsTheProviderBackdrop() throws {
        let json = #"{"info": {"name": "S", "backdrop_path": ["", "https://image.tmdb.org/t/p/w1280/a.jpg", "https://img.example/b.jpg"]}, "episodes": {}}"#
        let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(json.utf8))
        let payload = SeriesEpisodeListPayload(info)
        let bytes = try JSONEncoder().encode(payload)
        let restored = try JSONDecoder().decode(SeriesEpisodeListPayload.self, from: bytes).makeInfo()
        #expect(restored.info?.backdropURL == "https://image.tmdb.org/t/p/w1280/a.jpg")
        #expect(restored.info?.backdropPath == ["https://image.tmdb.org/t/p/w1280/a.jpg"])
    }

    /// B-889: Ein Querbild mit Zugangsdaten erreicht die gespeicherten Bytes nie.
    @Test func credentialShapedBackdropsNeverReachTheStoredBytes() throws {
        let bad = [
            "http://alice:secret@panel.example/bd.jpg",
            "https://panel.example/bd.jpg?username=alice&password=secret",
            "https://panel.example/series/alice/secret/101.jpg",
            "https://panel.example/img.jpg?token=abc"
        ]
        for url in bad {
            let json = #"{"info": {"name": "S", "backdrop_path": ""# + url + #""}, "episodes": {}}"#
            let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(json.utf8))
            let payload = SeriesEpisodeListPayload(info)
            let stored = try #require(String(data: try JSONEncoder().encode(payload), encoding: .utf8))
            #expect(payload.series?.backdropURL == nil, "\(url) darf nicht gespeichert werden")
            for secret in ["alice", "secret", "token=abc"] {
                #expect(!stored.contains(secret), "\(secret) aus \(url) darf nicht gespeichert werden")
            }
        }
    }
}

/// B-902 PR 5b: Bild, Nummern und Anbieter-Kennung einer gespeicherten Folge in einem Durchgang.
extension SeriesEpisodeListStoreTests {
    @Test func theEpisodeHitCarriesImageNumbersAndProviderID() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = SeriesEpisodeListCache.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, kind: .xtream, in: container)
        let info = try JSONDecoder().decode(XtreamSeriesInfo.self, from: Data(Self.hitJSON.utf8))
        try await cache.store(info, sourceID: sourceID, seriesID: "7")

        let hit = try await cache.episodeHit(episodeID: "201", sourceID: sourceID, seriesIDs: ["7"])
        let miss = try await cache.episodeHit(episodeID: "999", sourceID: sourceID, seriesIDs: ["7"])
        let otherSource = try await cache.episodeHit(episodeID: "201", sourceID: UUID(), seriesIDs: ["7"])

        #expect(hit == StoredEpisodeHit(
            seriesID: "7", imageURL: "https://img.example/e.jpg", seasonNumber: 2, episodeNumber: 3, providerTMDBID: 99
        ))
        #expect(miss == nil && otherSource == nil)
    }

    private static let hitJSON = """
    {"info": {"name": "Serie", "tmdb": "99"},
     "episodes": {"2": [{"id": "201", "episode_num": 3, "title": "Neu", "season": 2,
                         "info": {"movie_image": "https://img.example/e.jpg"}}]}}
    """
}

extension SeriesEpisodeListStoreTests {
    @Test func speichernUndFremdeVerdraengungAendernDieJeweiligeRevision() async throws {
        let rig = try makeRig()
        let first = UUID(), second = UUID()
        try seedSource(sourceID: first, kind: .xtream, in: rig.container)
        try seedSource(sourceID: second, kind: .xtream, in: rig.container)
        let context = ModelContext(rig.container)
        for index in 0..<ChannelCacheRepository.seriesEpisodeListCapacity {
            context.insert(CachedSeriesEpisodeList(sourceID: first, seriesID: String(index)))
        }
        try context.save()
        let revisions = CatalogRevision.shared
        let previous = revisions.value(sourceID: first)
        let own = revisions.value(sourceID: second)
        try await rig.repo.storeSeriesEpisodeList(SeriesEpisodeListPayload(try panelInfo()), sourceID: second, seriesID: "neu")
        #expect(revisions.value(sourceID: second) == own + 2)
        #expect(revisions.value(sourceID: first) == previous + 2)
    }
}
