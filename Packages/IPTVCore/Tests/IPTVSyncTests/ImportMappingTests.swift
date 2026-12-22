import Testing
import Foundation
import IPTVModels
import IPTVProviders
@testable import IPTVSync

@Suite struct ImportMappingTests {
    // MARK: - M3U

    @Test func m3uItemMapsFieldsAndKeepsCleanStreamURL() {
        let item = ParsedM3UItem(
            name: "Das Erste",
            url: "http://host/stream/1.ts",
            tvgID: "das.de",
            tvgName: "Das Erste HD",
            tvgLogo: "http://x/logo.png",
            groupTitle: "DE"
        )

        let dto = ImportMapping.m3uItem(item)

        // streamID ist ein stabiler SHA256-Digest (64 Hex-Zeichen) — nie die rohe URL.
        #expect(dto.streamID.count == 64)
        #expect(dto.streamID == ImportMapping.m3uItem(item).streamID)
        #expect(dto.streamID != item.url)
        #expect(dto.streamURL == "http://host/stream/1.ts")
        #expect(dto.name == "Das Erste")
        #expect(dto.logoURL == "http://x/logo.png")
        #expect(dto.groupTitle == "DE")
        #expect(dto.tvgID == "das.de")
        #expect(dto.kind == .live)
        #expect(dto.plot == nil)
    }

    @Test func m3uItemMapsPlotFromPlaylist() {
        let item = ParsedM3UItem(
            name: "Amber Horizon",
            url: "http://host/movie.mp4",
            groupTitle: "Filme",
            plot: "Zwei Schwestern kehren an die Küste zurück."
        )
        let dto = ImportMapping.m3uItem(item)
        #expect(dto.kind == .vod)
        #expect(dto.plot == "Zwei Schwestern kehren an die Küste zurück.")
    }

    @Test func m3uItemHandlesMissingOptionalFields() {
        let item = ParsedM3UItem(name: "No Metadata", url: "http://host/stream/2.ts")

        let dto = ImportMapping.m3uItem(item)

        #expect(dto.logoURL == nil)
        #expect(dto.groupTitle == nil)
        #expect(dto.tvgID == nil)
        #expect(dto.streamURL == "http://host/stream/2.ts")
    }

    // MARK: - Gruppentitel-Normalisierung

    @Test(arguments: ["", "   ", "\n\t"])
    func m3uItemNormalizesBlankGroupTitleToNil(groupTitle: String) {
        // M3U-Playlists liefern teils ein leeres `group-title`-Attribut — der Parser reicht das
        // als leerer statt fehlender String durch. Ohne Normalisierung entstünden zwei getrennte
        // Buckets: „Ohne Gruppe" (nil) UND eine Gruppe mit leerem Anzeigenamen.
        let item = ParsedM3UItem(name: "X", url: "http://host/stream/3.ts", groupTitle: groupTitle)
        #expect(ImportMapping.m3uItem(item).groupTitle == nil)
    }

    @Test func m3uItemTrimsGroupTitleWhitespace() {
        let item = ParsedM3UItem(name: "X", url: "http://host/stream/4.ts", groupTitle: "  DE  ")
        #expect(ImportMapping.m3uItem(item).groupTitle == "DE")
    }

    // MARK: - M3U Credential-Guard (ADR 0002)

    @Test(arguments: [
        "http://user:geheim@host/stream/1.ts",              // Userinfo
        "http://host/stream/1.ts?token=abc123",             // Token-Query
        "http://host/stream/1.ts?username=u&password=p",    // Credential-Query
        "http://host/stream/1.ts?access_token=abc123",      // Bearer-Token-Variante
        "http://host/stream/1.ts?auth=abc123",              // auth-Parameter
        "http://host/stream/1.ts?key=abc123",               // key-Parameter
        "http://host/stream/1.ts?client_secret=abc123",     // secret-Fragment
        "http://host/stream/1.ts?sig=abc123",               // Signatur (signierte URL)
        "http://host/stream/1.ts?wmsAuthSign=abc123",       // signierter CDN-Parameter
        "http://host/stream/1.ts?stream_key=abc123",        // key-Fragment
        "http://host/stream/1.ts?session=abc123",           // Session-Token
        "http://host/stream/1.ts?sid=abc123",               // Session-ID
        "http://host/stream/1.ts?ticket=abc123",            // Ticket-Token
        "http://host/live/maxuser/pass123/42.ts",           // Xtream-Pfad live
        "http://host/movie/maxuser/pass123/42.mp4",         // Xtream-Pfad movie
        "http://host/series/maxuser/pass123/42.mkv",        // Xtream-Pfad series
        "https://host/panel/live/maxuser/pass123/42.ts",    // Xtream-Pfad hinter Präfix
        "http://host/live/de%2Fmo/pa%2Fss123/42.ts"         // Xtream-Pfad mit kodiertem Slash in Creds
    ])
    func m3uItemNeverPersistsCredentialBearingURL(url: String) {
        let dto = ImportMapping.m3uItem(ParsedM3UItem(name: "Signed", url: url))

        #expect(dto.streamURL == nil)
        // Auch streamID darf keine Credential-Bestandteile tragen (Digest statt Roh-URL).
        #expect(!dto.streamID.contains("geheim"))
        #expect(!dto.streamID.contains("pass123"))
        #expect(!dto.streamID.contains("token"))
    }

    @Test func dualKeyIdentityCoversRotationAndQuerySelection() {
        // Exakter Schlüssel: Query-selektierte Kanäle (play.php?channel=1 vs. 2) bleiben getrennt.
        let ch1 = ImportMapping.stableDigest("http://host/play.php?channel=1")
        let ch2 = ImportMapping.stableDigest("http://host/play.php?channel=2")
        #expect(ch1 != ch2)

        // Normalisierter Zweitschlüssel: Token-Rotation (teils pro Abruf) ändert die Identität nicht.
        let atImport = ImportMapping.normalizedKey("http://host/live/stream/1.ts?token=abc123&expires=111")
        let atPlay = ImportMapping.normalizedKey("http://host/live/stream/1.ts?token=xyz789&expires=222")
        #expect(atImport == atPlay)

        // Unterschiedliche Pfade bleiben auch normalisiert unterschiedliche Identitäten.
        #expect(atImport != ImportMapping.normalizedKey("http://host/live/stream/2.ts?token=abc123"))

        // Userinfo-Rotation ebenso identitäts-neutral; Host-Case egal.
        let a = ImportMapping.normalizedKey("http://user:old@HOST/live/1.ts")
        let b = ImportMapping.normalizedKey("http://user:new@host/live/1.ts")
        #expect(a == b)

        // m3uItem trägt beide Schlüssel.
        let dto = ImportMapping.m3uItem(ParsedM3UItem(name: "X", url: "http://host/live/1.ts?token=t1"))
        #expect(dto.normalizedStreamKey == ImportMapping.normalizedKey("http://host/live/1.ts?token=t1"))
    }

    @Test func m3uItemTreatsUnparseableURLAsCredentialBearing() {
        let dto = ImportMapping.m3uItem(ParsedM3UItem(name: "Broken", url: "http://["))
        #expect(dto.streamURL == nil)
    }

    @Test func m3uItemKeepsBenignThreeSegmentPath() {
        // Bare /a/b/c-Pfade OHNE Xtream-Präfix sind legitime Direktlinks — nicht flaggen.
        let dto = ImportMapping.m3uItem(ParsedM3UItem(name: "Cam", url: "http://host/sports/hd/stream.ts"))
        #expect(dto.streamURL == "http://host/sports/hd/stream.ts")
    }

    @Test func m3uItemNeverCachesAnyURLWithQueryParameters() {
        // Default-Deny (ADR 0002): Secrets verstecken sich hinter beliebigen Parameter-Namen —
        // eine Namens-Denylist bleibt zwangsläufig unvollständig. Deshalb wird JEDE URL mit
        // Query-Parametern nicht gecacht, auch scheinbar harmlose; Playback löst zur Laufzeit auf.
        let url = "http://host/stream/1.ts?channel=1&format=hls&quality=high"
        let dto = ImportMapping.m3uItem(ParsedM3UItem(name: "MitQuery", url: url))
        #expect(dto.streamURL == nil)
    }

    @Test func m3uItemKeepsQueryFreeDirectURL() {
        // Query-freie Direkt-URLs (ohne Userinfo, ohne Xtream-Pfad) bleiben cachebar.
        let dto = ImportMapping.m3uItem(ParsedM3UItem(name: "Direkt", url: "http://host/sport/hd.m3u8"))
        #expect(dto.streamURL == "http://host/sport/hd.m3u8")
    }

    // MARK: - Xtream Live (ADR 0002 Kern)

    @Test func xtreamLiveNeverPersistsStreamURL() {
        let stream = XtreamLiveStream(
            num: 1,
            name: "BBC One",
            streamType: "live",
            streamID: 101,
            streamIcon: "http://x/bbc.png",
            epgChannelID: "bbc.uk",
            categoryID: "1",
            tvArchive: 1,
            tvArchiveDuration: 72
        )

        let dto = ImportMapping.xtreamLive(stream)

        #expect(dto.streamURL == nil, "ADR 0002: Xtream-Mapping darf NIE eine credential-behaftete Stream-URL persistieren")
        #expect(dto.streamID == "101")
        #expect(dto.name == "BBC One")
        #expect(dto.logoURL == "http://x/bbc.png")
        #expect(dto.tvgID == "bbc.uk")
        #expect(dto.kind == .live)
        // Ohne Kategorie-Zuordnung bleibt die Gruppe leer — kein erfundener Wert.
        #expect(dto.groupTitle == nil)
    }

    @Test func xtreamLiveResolvesGroupTitleFromCategoryNames() {
        let stream = XtreamLiveStream(
            num: 1,
            name: "BBC One",
            streamType: "live",
            streamID: 101,
            streamIcon: nil,
            epgChannelID: nil,
            categoryID: "7",
            tvArchive: nil,
            tvArchiveDuration: nil
        )

        let dto = ImportMapping.xtreamLive(stream, categoryNames: ["7": "News", "9": "Sport"])

        #expect(dto.groupTitle == "News")
        // Unbekannte category_id → Gruppe bleibt leer statt falsch.
        let unknown = ImportMapping.xtreamLive(stream, categoryNames: ["9": "Sport"])
        #expect(unknown.groupTitle == nil)
    }

    @Test func xtreamLiveNormalizesBlankCategoryNameToNilGroupTitle() {
        // Panels können auch für Xtream-Kategorien Blank-Namen liefern —
        // dieselbe Normalisierung wie bei M3U gilt auch hier.
        let stream = XtreamLiveStream(
            num: 1, name: "BBC One", streamType: "live", streamID: 101, streamIcon: nil,
            epgChannelID: nil, categoryID: "1", tvArchive: nil, tvArchiveDuration: nil
        )
        #expect(ImportMapping.xtreamLive(stream, categoryNames: ["1": "  "]).groupTitle == nil)
    }

    @Test func xtreamLiveHandlesMissingOptionalFields() {
        let stream = XtreamLiveStream(
            num: nil,
            name: nil,
            streamType: nil,
            streamID: 202,
            streamIcon: nil,
            epgChannelID: nil,
            categoryID: nil,
            tvArchive: nil,
            tvArchiveDuration: nil
        )

        let dto = ImportMapping.xtreamLive(stream)

        #expect(dto.streamURL == nil)
        #expect(dto.streamID == "202")
        #expect(dto.name == "")
        #expect(dto.logoURL == nil)
        #expect(dto.tvgID == nil)
    }

    // MARK: - Xtream VOD (ADR 0002 Kern)

    @Test func xtreamVODNeverPersistsStreamURL() {
        let stream = XtreamVODStream(
            num: 1,
            name: "The Great Adventure",
            streamID: 5001,
            streamIcon: "http://x/movie.png",
            categoryID: "10",
            rating: "7.8",
            added: "1700000000",
            containerExtension: "mp4"
        )

        let dto = ImportMapping.xtreamVOD(stream)

        #expect(dto.streamURL == nil, "ADR 0002: Xtream-Mapping darf NIE eine credential-behaftete Stream-URL persistieren")
        #expect(dto.streamID == "5001")
        #expect(dto.name == "The Great Adventure")
        #expect(dto.logoURL == "http://x/movie.png")
        #expect(dto.kind == .vod)
    }

    @Test func xtreamVODHandlesMissingOptionalFields() {
        let stream = XtreamVODStream(
            num: nil,
            name: nil,
            streamID: 5002,
            streamIcon: nil,
            categoryID: nil,
            rating: nil,
            added: nil,
            containerExtension: nil
        )

        let dto = ImportMapping.xtreamVOD(stream)

        #expect(dto.streamURL == nil)
        #expect(dto.streamID == "5002")
        #expect(dto.name == "")
        #expect(dto.logoURL == nil)
    }

    @Test func xtreamVODMapsContainerExtension() {
        let stream = XtreamVODStream(
            num: 1,
            name: "The Great Adventure",
            streamID: 5001,
            streamIcon: nil,
            categoryID: nil,
            rating: nil,
            added: nil,
            containerExtension: "mp4"
        )

        #expect(ImportMapping.xtreamVOD(stream).containerExtension == "mp4")
    }

    @Test func xtreamVODNormalizesBlankCategoryNameToNilGroupTitle() {
        let stream = XtreamVODStream(
            num: 1, name: "The Great Adventure", streamID: 5001, streamIcon: nil, categoryID: "10",
            rating: nil, added: nil, containerExtension: nil
        )
        #expect(ImportMapping.xtreamVOD(stream, categoryNames: ["10": "   "]).groupTitle == nil)
    }

    @Test func xtreamVODNormalizesEmptyContainerExtensionToNil() {
        let stream = XtreamVODStream(
            num: 1,
            name: "The Great Adventure",
            streamID: 5001,
            streamIcon: nil,
            categoryID: nil,
            rating: nil,
            added: nil,
            containerExtension: ""
        )

        #expect(ImportMapping.xtreamVOD(stream).containerExtension == nil)
    }

    @Test func xtreamVODCarriesOnlyPositiveTMDBIDs() {
        func stream(tmdbID: Int?) -> XtreamVODStream {
            XtreamVODStream(
                num: 1, name: "The Great Adventure", streamID: 5001, streamIcon: nil,
                categoryID: nil, rating: nil, added: nil, containerExtension: nil, tmdbID: tmdbID
            )
        }
        #expect(ImportMapping.xtreamVOD(stream(tmdbID: 603)).providerTMDBID == 603)
        // `0` ist der Panel-Platzhalter für „nicht gesetzt".
        #expect(ImportMapping.xtreamVOD(stream(tmdbID: 0)).providerTMDBID == nil)
        #expect(ImportMapping.xtreamVOD(stream(tmdbID: -1)).providerTMDBID == nil)
        #expect(ImportMapping.xtreamVOD(stream(tmdbID: nil)).providerTMDBID == nil)
    }

    @Test func xtreamListsDecodeTheTMDBIDAsNumberStringOrAbsent() throws {
        let decoder = JSONDecoder()
        let asNumber = try decoder.decode(
            XtreamVODStream.self, from: Data(#"{"stream_id": 1, "tmdb": 603}"#.utf8)
        )
        let asString = try decoder.decode(
            XtreamVODStream.self, from: Data(#"{"stream_id": 1, "tmdb": "603"}"#.utf8)
        )
        let empty = try decoder.decode(
            XtreamVODStream.self, from: Data(#"{"stream_id": 1, "tmdb": ""}"#.utf8)
        )
        let absent = try decoder.decode(XtreamVODStream.self, from: Data(#"{"stream_id": 1}"#.utf8))
        #expect(asNumber.tmdbID == 603)
        #expect(asString.tmdbID == 603)
        #expect(empty.tmdbID == nil)
        #expect(absent.tmdbID == nil)

        let series = try decoder.decode(
            XtreamSeries.self, from: Data(#"{"series_id": 7, "tmdb": "1399"}"#.utf8)
        )
        #expect(series.tmdbID == 1399)
        #expect(ImportMapping.xtreamSeries(series).providerTMDBID == 1399)
    }

    // MARK: - Xtream Serien (ADR 0002 Kern)

    @Test func xtreamSeriesNeverPersistsStreamURL() {
        let series = XtreamSeries(
            num: 1,
            name: "Die Serie",
            seriesID: 7001,
            cover: "http://x/cover.png",
            categoryID: "3",
            plot: "Handlung"
        )

        let dto = ImportMapping.xtreamSeries(series, categoryNames: ["3": "Drama"])

        #expect(dto.streamURL == nil, "ADR 0002: Serien-Mapping darf NIE eine credential-behaftete Stream-URL persistieren")
        #expect(dto.streamID == "7001")
        #expect(dto.name == "Die Serie")
        #expect(dto.logoURL == "http://x/cover.png")
        #expect(dto.groupTitle == "Drama")
        #expect(dto.kind == .series)
        #expect(dto.containerExtension == nil)
        #expect(dto.tvgID == nil)
    }

    @Test func xtreamSeriesResolvesUnknownCategoryToNilGroupTitle() {
        let series = XtreamSeries(num: 1, name: "Die Serie", seriesID: 7001, cover: nil, categoryID: "9", plot: nil)

        let dto = ImportMapping.xtreamSeries(series, categoryNames: ["3": "Drama"])

        #expect(dto.groupTitle == nil)
    }

    @Test func xtreamSeriesNormalizesBlankCategoryNameToNilGroupTitle() {
        let series = XtreamSeries(num: 1, name: "Die Serie", seriesID: 7001, cover: nil, categoryID: "3", plot: nil)
        #expect(ImportMapping.xtreamSeries(series, categoryNames: ["3": ""]).groupTitle == nil)
    }

    @Test func xtreamSeriesHandlesMissingOptionalFields() {
        let series = XtreamSeries(num: nil, name: nil, seriesID: 7002, cover: nil, categoryID: nil, plot: nil)

        let dto = ImportMapping.xtreamSeries(series)

        #expect(dto.streamID == "7002")
        #expect(dto.name == "")
        #expect(dto.logoURL == nil)
        #expect(dto.groupTitle == nil)
        #expect(dto.streamURL == nil)
    }

    // MARK: - Programme

    @Test func programmeMapsFieldsWithExplicitStop() {
        let start = Date()
        let stop = start.addingTimeInterval(1800)
        let parsed = ParsedProgramme(channelTvgID: "das.de", title: "Tagesschau", description: "News", start: start, stop: stop)

        let dto = ImportMapping.programme(parsed)

        #expect(dto.channelTvgID == "das.de")
        #expect(dto.title == "Tagesschau")
        #expect(dto.desc == "News")
        #expect(dto.start == start)
        #expect(dto.stop == stop)
    }

    @Test func programmeWithNilStopUsesStartAsPlaceholder() {
        // XMLTV: stop ist #IMPLIED — offene Sendungen (24/7-/News-Sender) haben nur start.
        // CachedProgramme.stop ist non-optional, daher stop = start als dokumentierter Platzhalter.
        let start = Date()
        let parsed = ParsedProgramme(channelTvgID: "news.de", title: "Dauernachrichten", start: start, stop: nil)

        let dto = ImportMapping.programme(parsed)

        #expect(dto.stop == dto.start)
        #expect(dto.start == start)
    }
}

extension ImportMappingTests {
    @Test func streamIdentityDigestsStayExactLowercaseAnd64Characters() {
        let digest = ImportMapping.stableDigest("abc")
        #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(digest.count == 64)
        #expect(digest == digest.lowercased())
        let isHex = digest.allSatisfy { $0.isHexDigit }
        #expect(isHex)
    }
}

@Suite struct ImportMappingShiftTests {
    @Test func m3uItemSchreibtDenEpgVersatz() {
        let item = ParsedM3UItem(name: "Sport", url: "http://host/s.ts", tvgID: "s", epgShiftSeconds: -3600)
        #expect(ImportMapping.m3uItem(item).epgShiftSeconds == -3600)
        #expect(ImportMapping.m3uItem(ParsedM3UItem(name: "Sport", url: "http://host/s.ts")).epgShiftSeconds == nil)
    }

    @Test func versatzUeberlebtSpeichernUndLesen() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, [
            CachedChannelDTO(streamID: "1", name: "Mit", kind: .live, epgShiftSeconds: 7200),
            CachedChannelDTO(streamID: "2", name: "Ohne", kind: .live),
        ])
        let mit = try await repo.channelSnapshot(sourceID: sourceID, streamID: "1", kind: .live)
        let ohne = try await repo.channelSnapshot(sourceID: sourceID, streamID: "2", kind: .live)
        #expect(mit?.epgShiftSeconds == 7200)
        #expect(ohne?.epgShiftSeconds == nil)
    }
}
