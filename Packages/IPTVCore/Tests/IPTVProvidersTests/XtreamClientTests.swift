import Foundation
import Testing
@testable import IPTVProviders

/// Lädt eine JSON-Fixture aus dem Test-Bundle als `Data`.
private func fixtureData(_ name: String, ext: String = "json") throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: ext))
    return try Data(contentsOf: url)
}

/// Baut einen Test-Stub-Transport, der je nach `action`-Query-Parameter der angefragten URL
/// die passende Fixture liefert. `nil`-Action (kein `action`-Parameter) = Auth-Check.
private func stubTransport(routes: [String?: Data]) -> HTTPTransport {
    HTTPTransport { url in
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let action = components?.queryItems?.first(where: { $0.name == "action" })?.value
        guard let data = routes[action] else {
            throw URLError(.fileDoesNotExist)
        }
        return data
    }
}

private func makeClient(routes: [String?: Data]) -> XtreamClient {
    XtreamClient(
        host: "provider.example",
        port: 8080,
        username: "demo_user",
        password: "secret",
        transport: stubTransport(routes: routes)
    )
}

/// Fängt die zuletzt vom Transport angefragte URL ein — als Actor statt `var`-Capture,
/// weil `HTTPTransport.data` eine `@Sendable`-Closure ist (Swift 6 strict concurrency).
private actor URLCapture {
    private(set) var url: URL?

    func record(_ url: URL) {
        self.url = url
    }
}

@Suite("XtreamClient authenticate()")
struct XtreamClientAuthenticateTests {
    @Test func authenticateReturnsUserInfoOnSuccess() async throws {
        let client = makeClient(routes: [nil: try fixtureData("xtream_auth")])
        let userInfo = try await client.authenticate()
        #expect(userInfo.username == "demo_user")
        #expect(userInfo.auth == 1)
        #expect(userInfo.status == "Active")
        #expect(userInfo.isTrial == "0")
    }

    @Test func apiURLIncludesCredentialsAndHost() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_auth")
        }
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: transport)
        _ = try await client.authenticate()

        let url = try #require(await capture.url)
        #expect(url.absoluteString.hasPrefix("http://provider.example:8080/player_api.php"))
        #expect(url.absoluteString.contains("username=demo_user"))
        #expect(url.absoluteString.contains("password=secret"))
    }

    @Test func httpsFlagBuildsHTTPSScheme() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_auth")
        }
        let client = XtreamClient(host: "provider.example", port: 8443, username: "demo_user", password: "secret", transport: transport, https: true)
        _ = try await client.authenticate()

        let url = try #require(await capture.url)
        #expect(url.scheme == "https")
    }
}

@Suite("XtreamClient authenticate() Fehlerfälle")
struct XtreamClientAuthenticateFailureTests {
    @Test func authenticateThrowsAuthFailedWhenAuthIsZero() async throws {
        let client = makeClient(routes: [nil: try fixtureData("xtream_auth_fail")])
        await #expect(throws: XtreamError.self) {
            _ = try await client.authenticate()
        }
    }

    @Test func authenticateThrowsAuthFailedWhenUserInfoMissing() async throws {
        let emptyResponse = Data("{}".utf8)
        let client = makeClient(routes: [nil: emptyResponse])
        await #expect(throws: XtreamError.self) {
            _ = try await client.authenticate()
        }
    }

    @Test func authFailedIsSpecificallyThrown() async throws {
        let client = makeClient(routes: [nil: try fixtureData("xtream_auth_fail")])
        do {
            _ = try await client.authenticate()
            Issue.record("authenticate() hätte werfen müssen")
        } catch XtreamError.authFailed {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
    }
}

@Suite("XtreamClient live categories + streams")
struct XtreamClientLiveTests {
    @Test func liveCategoriesDecodesFixture() async throws {
        let client = makeClient(routes: ["get_live_categories": try fixtureData("xtream_categories")])
        let categories = try await client.liveCategories()
        #expect(categories.count == 2)
        #expect(categories.first?.categoryID == "1")
        #expect(categories.first?.categoryName == "UK")
        #expect(categories.first?.parentID == 0)
    }

    @Test func liveStreamsDecodesFixture() async throws {
        let client = makeClient(routes: ["get_live_streams": try fixtureData("xtream_live_streams")])
        let streams = try await client.liveStreams()
        #expect(streams.count == 2)
        #expect(streams.first?.streamID == 101)
        #expect(streams.first?.name == "BBC One")
        #expect(streams.first?.categoryID == "1")
        #expect(streams.first?.tvArchive == 1)
        #expect(streams.last?.streamIcon == "")
    }

    @Test func liveStreamsForwardsCategoryIDAsQueryParameter() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_live_streams")
        }
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: transport)
        _ = try await client.liveStreams(categoryID: "1")

        let url = try #require(await capture.url)
        #expect(url.absoluteString.contains("category_id=1"))
        #expect(url.absoluteString.contains("action=get_live_streams"))
    }

    @Test func liveStreamsReturnsEmptyArrayForRealEmptyJSONArray() async throws {
        let client = makeClient(routes: ["get_live_streams": Data("[]".utf8)])
        let streams = try await client.liveStreams(categoryID: "999")
        #expect(streams.isEmpty)
    }

    @Test func liveStreamsReturnsEmptyArrayWhenPanelSendsFalseForEmptyCategory() async throws {
        // Manche Xtream-Panels antworten bei einer leeren/unbekannten Kategorie mit `false`
        // statt `[]` — das darf nicht crashen, sondern muss als leeres Array behandelt werden.
        let client = makeClient(routes: ["get_live_streams": Data("false".utf8)])
        let streams = try await client.liveStreams(categoryID: "999")
        #expect(streams.isEmpty)
    }

    @Test func liveStreamsReturnsEmptyArrayWhenPanelSendsEmptyObjectForEmptyCategory() async throws {
        let client = makeClient(routes: ["get_live_streams": Data("{}".utf8)])
        let streams = try await client.liveStreams(categoryID: "999")
        #expect(streams.isEmpty)
    }
}

@Suite("XtreamClient VOD categories + streams")
struct XtreamClientVODTests {
    @Test func vodCategoriesDecodesFixture() async throws {
        let client = makeClient(routes: ["get_vod_categories": try fixtureData("xtream_categories")])
        let categories = try await client.vodCategories()
        #expect(categories.count == 2)
        #expect(categories.first?.categoryName == "UK")
    }

    @Test func vodStreamsDecodesFixtureWithMixedTypes() async throws {
        let client = makeClient(routes: ["get_vod_streams": try fixtureData("xtream_vod_streams")])
        let streams = try await client.vodStreams()
        #expect(streams.count == 2)

        let first = try #require(streams.first)
        #expect(first.streamID == 5001)
        #expect(first.name == "The Great Adventure")
        #expect(first.rating == "7.8")
        #expect(first.containerExtension == "mp4")

        // Zweiter Eintrag hat stream_id als String und rating als Zahl — beide müssen
        // trotzdem sauber dekodiert werden (defensives Decoding gegen Xtream-Inkonsistenz).
        let second = try #require(streams.last)
        #expect(second.streamID == 5002)
        #expect(second.rating == "6")
        #expect(second.containerExtension == "mkv")
    }

    @Test func vodStreamsForwardsCategoryIDAsQueryParameter() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_vod_streams")
        }
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: transport)
        _ = try await client.vodStreams(categoryID: "10")

        let url = try #require(await capture.url)
        #expect(url.absoluteString.contains("category_id=10"))
        #expect(url.absoluteString.contains("action=get_vod_streams"))
    }

    @Test func vodStreamsReturnsEmptyArrayForEmptyCategory() async throws {
        let client = makeClient(routes: ["get_vod_streams": Data("false".utf8)])
        let streams = try await client.vodStreams(categoryID: "999")
        #expect(streams.isEmpty)
    }

    // B-523: Panels liefern für Titel OHNE Metadaten `info` (und teils `movie_data`) als leeres
    // Array `[]` statt Objekt. Das darf nicht den ganzen Decode werfen („Die Antwort der Quelle
    // konnte nicht gelesen werden." auf der Detailseite), sondern nil-Metadaten ergeben —
    // `movie_data` (Container-Endung fürs Playback) bleibt lesbar.
    @Test func vodInfoTreatsEmptyArrayInfoAsNilInsteadOfThrowing() async throws {
        let json = Data(#"{"info": [], "movie_data": {"container_extension": "mp4"}}"#.utf8)
        let client = makeClient(routes: ["get_vod_info": json])
        let result = try await client.vodInfo(vodID: 42)
        #expect(result.info == nil)
        #expect(result.movieData?.containerExtension == "mp4")
    }

    // Regelfall bleibt intakt: ein echtes `info`-Objekt wird normal dekodiert.
    @Test func vodInfoDecodesRealInfoObject() async throws {
        let json = Data(#"{"info": {"name": "Zero Fucks Given", "tmdb_id": "12345"}, "movie_data": {"container_extension": "mkv"}}"#.utf8)
        let client = makeClient(routes: ["get_vod_info": json])
        let result = try await client.vodInfo(vodID: 7)
        #expect(result.info?.name == "Zero Fucks Given")
        #expect(result.info?.tmdbID == 12345)
        #expect(result.movieData?.containerExtension == "mkv")
    }
}

@Suite("XtreamClient series() + seriesInfo()")
struct XtreamClientSeriesTests {
    @Test func seriesCategoriesDecodesFixture() async throws {
        let client = makeClient(routes: ["get_series_categories": try fixtureData("xtream_categories")])
        let categories = try await client.seriesCategories()
        #expect(categories.count == 2)
        #expect(categories.first?.categoryName == "UK")
    }

    @Test func seriesCategoriesReturnsEmptyArrayWhenPanelSendsFalse() async throws {
        let client = makeClient(routes: ["get_series_categories": Data("false".utf8)])
        let categories = try await client.seriesCategories()
        #expect(categories.isEmpty)
    }

    @Test func seriesDecodesFixtureWithMixedSeriesIDTypes() async throws {
        let client = makeClient(routes: ["get_series": try fixtureData("xtream_series")])
        let series = try await client.series()
        #expect(series.count == 2)

        let first = try #require(series.first)
        #expect(first.seriesID == 9001)
        #expect(first.name == "Northern Lights")
        #expect(first.categoryID == "20")

        // series_id kommt hier als String — muss trotzdem zu Int dekodiert werden.
        let second = try #require(series.last)
        #expect(second.seriesID == 9002)
        #expect(second.cover == "")
    }

    @Test func seriesForwardsCategoryIDAsQueryParameter() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_series")
        }
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: transport)
        _ = try await client.series(categoryID: "20")

        let url = try #require(await capture.url)
        #expect(url.absoluteString.contains("category_id=20"))
        #expect(url.absoluteString.contains("action=get_series"))
    }

    @Test func seriesReturnsEmptyArrayForEmptyCategory() async throws {
        let client = makeClient(routes: ["get_series": Data("false".utf8)])
        let series = try await client.series(categoryID: "999")
        #expect(series.isEmpty)
    }

    @Test func seriesInfoDecodesFixtureIncludingEpisodesGroupedBySeason() async throws {
        let client = makeClient(routes: ["get_series_info": try fixtureData("xtream_series_info")])
        let info = try await client.seriesInfo(seriesID: 9001)

        #expect(info.info?.name == "Northern Lights")
        #expect(info.info?.categoryID == "20")
        #expect(info.info?.tmdbID == 654321)
        #expect(info.seasons?.count == 1)
        #expect(info.seasons?.first?.seasonNumber == 1)

        let episodesSeason1 = try #require(info.episodesBySeasonNumber[1])
        #expect(episodesSeason1.count == 2)
        #expect(episodesSeason1.first?.id == 70001)
        #expect(episodesSeason1.first?.title == "Ankunft")
        // episode_num kommt beim zweiten Eintrag als String — muss trotzdem zu Int dekodiert werden.
        #expect(episodesSeason1.last?.episodeNum == 2)
    }

    @Test func seriesInfoThrowsAuthFailedForAuthFailureEnvelope() async throws {
        // Abgelaufene/abgelehnte Zugangsdaten: Panel antwortet mit dem Auth-Envelope statt
        // Seriendaten — darf NICHT als leere Serie durchrutschen.
        let envelope = Data(#"{"user_info": {"auth": 0, "status": "Expired"}}"#.utf8)
        let client = makeClient(routes: ["get_series_info": envelope])

        do {
            _ = try await client.seriesInfo(seriesID: 9001)
            Issue.record("seriesInfo hätte werfen müssen")
        } catch XtreamError.authFailed {
            // erwartet
        } catch {
            Issue.record("Erwartet authFailed, bekommen: \(error)")
        }
    }

    @Test func seriesInfoForwardsSeriesIDAsQueryParameter() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_series_info")
        }
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: transport)
        _ = try await client.seriesInfo(seriesID: 9001)

        let url = try #require(await capture.url)
        #expect(url.absoluteString.contains("series_id=9001"))
        #expect(url.absoluteString.contains("action=get_series_info"))
    }
}

/// Reiner URL-Bau, kein Netzwerk nötig — Transport wird nie aufgerufen.
private func unusedTransport() -> HTTPTransport {
    HTTPTransport { _ in
        throw URLError(.unsupportedURL)
    }
}

@Suite("XtreamClient streamURL() Bau-Matrix")
struct XtreamClientStreamURLTests {
    private func client(https: Bool = false) -> XtreamClient {
        XtreamClient(
            host: "provider.example",
            port: https ? 8443 : 8080,
            username: "demo_user",
            password: "s3cr3t",
            transport: unusedTransport(),
            https: https
        )
    }

    @Test(
        "streamURL Matrix: kind × ext",
        arguments: [
            (XtreamStreamKind.live, "ts"),
            (XtreamStreamKind.live, "m3u8"),
            (XtreamStreamKind.movie, "mp4"),
            (XtreamStreamKind.movie, "mkv"),
            (XtreamStreamKind.series, "mp4"),
            (XtreamStreamKind.series, "ts"),
        ]
    )
    func streamURLBuildsExpectedPathForEachKindAndExtension(kind: XtreamStreamKind, ext: String) throws {
        let url = try client().streamURL(streamID: 4242, kind: kind, ext: ext)
        #expect(url.absoluteString == "http://provider.example:8080/\(kind.rawValue)/demo_user/s3cr3t/4242.\(ext)")
    }

    @Test func streamURLUsesHTTPSWhenFlagIsSet() throws {
        let url = try client(https: true).streamURL(streamID: 1, kind: .live, ext: "ts")
        #expect(url.absoluteString == "https://provider.example:8443/live/demo_user/s3cr3t/1.ts")
    }

    @Test func streamURLContainsCredentialsInPath() throws {
        // Dokumentiert bewusst das ADR-0002-Verhalten: die URL enthält Credentials im Klartext
        // und ist NUR zur Laufzeit gedacht — nie persistieren/cachen (siehe Doc-Kommentar am Call-Site).
        let url = try client().streamURL(streamID: 99, kind: .movie, ext: "mp4")
        #expect(url.path.contains("demo_user"))
        #expect(url.path.contains("s3cr3t"))
    }

    @Test func streamURLDoesNotTouchTransport() async throws {
        // Sicherstellen, dass streamURL() rein synthetisch ist und niemals einen Netzwerk-Call macht —
        // der übergebene Transport wirft bei jedem Aufruf, streamURL() darf ihn nie aufrufen.
        let url = try client().streamURL(streamID: 7, kind: .series, ext: "mkv")
        #expect(url.absoluteString == "http://provider.example:8080/series/demo_user/s3cr3t/7.mkv")
    }
}

@Suite("XtreamClient vodInfo()")
struct XtreamClientVODInfoTests {
    @Test func vodInfoDecodesFixtureIncludingAllFields() async throws {
        let client = makeClient(routes: ["get_vod_info": try fixtureData("xtream_vod_info")])
        let info = try await client.vodInfo(vodID: 555)

        #expect(info.info?.name == "The Long Horizon")
        #expect(info.info?.plot == "Ein Ozeanograf entdeckt ein Signal, das alles verändert.")
        #expect(info.info?.movieImage == "https://example.com/long-horizon.png")
        #expect(info.info?.coverBig == "https://example.com/long-horizon-big.png")
        #expect(info.info?.genre == "Sci-Fi, Drama")
        // rating kommt in der Fixture als Zahl (7.8) — muss trotzdem zu String dekodiert werden.
        #expect(info.info?.rating == "7.8")
        #expect(info.info?.releaseDate == "2019-05-01")
        // duration_secs kommt in der Fixture als String — muss trotzdem zu Int dekodiert werden.
        #expect(info.info?.durationSecs == 6420)
        #expect(info.info?.tmdbID == 123456)
        #expect(info.movieData?.containerExtension == "mkv")
    }

    @Test func vodInfoThrowsAuthFailedForAuthFailureEnvelope() async throws {
        // Abgelaufene/abgelehnte Zugangsdaten: Panel antwortet mit dem Auth-Envelope statt
        // VOD-Daten — darf NICHT als leere Metadaten durchrutschen (Muster PR #16 / seriesInfo).
        let envelope = Data(#"{"user_info": {"auth": 0, "status": "Expired"}}"#.utf8)
        let client = makeClient(routes: ["get_vod_info": envelope])

        do {
            _ = try await client.vodInfo(vodID: 555)
            Issue.record("vodInfo hätte werfen müssen")
        } catch XtreamError.authFailed {
            // erwartet
        } catch {
            Issue.record("Erwartet authFailed, bekommen: \(error)")
        }
    }

    @Test func vodInfoThrowsDecodingForBrokenJSON() async throws {
        let broken = Data("{not valid json".utf8)
        let client = makeClient(routes: ["get_vod_info": broken])

        do {
            _ = try await client.vodInfo(vodID: 555)
            Issue.record("vodInfo hätte werfen müssen")
        } catch XtreamError.decoding {
            // erwartet
        } catch {
            Issue.record("Erwartet decoding, bekommen: \(error)")
        }
    }

    @Test func vodInfoForwardsVODIDAndActionAsQueryParameters() async throws {
        let capture = URLCapture()
        let transport = HTTPTransport { url in
            await capture.record(url)
            return try fixtureData("xtream_vod_info")
        }
        let client = XtreamClient(host: "provider.example", port: 8080, username: "demo_user", password: "secret", transport: transport)
        _ = try await client.vodInfo(vodID: 555)

        let url = try #require(await capture.url)
        #expect(url.absoluteString.contains("vod_id=555"))
        #expect(url.absoluteString.contains("action=get_vod_info"))
    }

    @Test func vodInfoDecodesMinimalFixtureWithMissingFieldsAsNil() async throws {
        let minimal = Data("{}".utf8)
        let client = makeClient(routes: ["get_vod_info": minimal])
        let info = try await client.vodInfo(vodID: 555)

        #expect(info.info == nil)
        #expect(info.movieData == nil)
    }
}
