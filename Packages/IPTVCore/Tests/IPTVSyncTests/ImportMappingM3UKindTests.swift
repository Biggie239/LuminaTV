import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// Tests für `ImportMapping.classifyM3UKind` (B-415): konservative Kind-Heuristik für M3U-
/// Einträge — Wurzel-Fix-Datenteil für B-410 (reale Playlists markierten JEDEN Eintrag als
/// `.live`, der ungedeckelte LiveTV-Tab riss dadurch VOD/Serien mit in eine einzige Liste).
/// Eigene Datei getrennt von `ImportMappingTests.swift` (ADR-0002/Mapping-Fokus dort) — eine
/// Verantwortung pro Datei.
@Suite struct ImportMappingM3UKindTests {
    @Test func classifyM3UKindDetectsVODByURLMoviePathSegment() {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/movie/1.ts", groupTitle: nil, name: nil) == .vod)
        #expect(ImportMapping.classifyM3UKind(url: "http://host/movies/1.ts", groupTitle: nil, name: nil) == .vod)
    }

    @Test func classifyM3UKindDetectsVODByFileExtension() {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/movie.mp4", groupTitle: nil, name: nil) == .vod)
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/movie.mkv", groupTitle: nil, name: nil) == .vod)
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/movie.avi", groupTitle: nil, name: nil) == .vod)
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/movie.m4v", groupTitle: nil, name: nil) == .vod)
        // .ts (Live-Standardformat) darf NICHT als VOD-Signal gelten.
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: nil, name: nil) == .live)
    }

    @Test(arguments: ["VOD | Action", "Movies ➾ US", "Film - Drama", "Filme (DE)"])
    func classifyM3UKindDetectsVODByGroupTitlePrefix(groupTitle: String) {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: groupTitle, name: nil) == .vod)
    }

    @Test func classifyM3UKindDetectsSeriesByURLPathSegment() {
        let url = "http://host/series/1/2/3.mkv"
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: nil, name: nil) == .series)
    }

    @Test(arguments: ["Breaking Bad S01E02", "Breaking Bad s1e2", "The Wire S03E10 Extra"])
    func classifyM3UKindDetectsSeriesByEpisodeMarkerInName(name: String) {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: nil, name: name) == .series)
    }

    // B-503: Der reale Marker der Gerätequelle (`S01 E01` mit Leerzeichen) und übliche Trenner
    // müssen dasselbe Serien-Signal liefern wie die zusammenhängende Form.
    @Test(arguments: [
        "The Walking Dead S01 E01", "dark s1 e9", "Dark S01.E03", "The Wire S02-E05",
        "Show S01_E02", "True Detective S03 - E04"
    ])
    func classifyM3UKindDetectsSeriesBySpacedEpisodeMarker(name: String) {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: nil, name: name) == .series)
    }

    // B-503: konservative Grenze — Trenner gelten nur ZWISCHEN den beiden Zahlenblöcken;
    // Staffel ohne Folgen-Zahl bleibt kein Marker.
    @Test(arguments: ["Show S05 Extra", "Boeing 747 S 12 E 3", "Show S01 Ende 2"])
    func classifyM3UKindKeepsSeasonWithoutEpisodeNumberAsLive(name: String) {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: nil, name: name) == .live)
    }

    @Test(arguments: ["Series | Drama", "Serien (DE)"])
    func classifyM3UKindDetectsSeriesByGroupTitlePrefix(groupTitle: String) {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: groupTitle, name: nil) == .series)
    }

    @Test(arguments: ["Serie A", "Serie - Krimi"])
    func classifyM3UKindDoesNotFlagBareSerieGroupPrefixAsSeries(groupTitle: String) {
        // B-410 Teil 2: „Serie A" ist die italienische Live-
        // Fußball-Liga, kein Serien-Bucket — das bloße Wort „Serie" (ohne „s"/"n"-Endung) darf
        // kein Serien-Signal mehr sein (nur noch "series"/"serien").
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: groupTitle, name: nil) == .live)
    }

    @Test func classifyM3UKindPrefersSeriesOverVODExtensionOnConflictingURLSignals() {
        // Xtream-Serien-Episoden liegen typischerweise unter /series/... UND enden auf eine
        // Video-Datei-Endung (z.B. .mkv) — das Serien-Pfadsegment muss gewinnen, sonst würde
        // jede Episode fälschlich als VOD eingestuft.
        let url = "http://host/series/7/8/9.mp4"
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: nil, name: nil) == .series)
    }

    @Test func classifyM3UKindKeepsLiteralSerieWordInNameAsLive() {
        // Grenzfall aus dem Auftrag: der bloße Wortbestandteil „Serie" im Namen ist KEIN
        // Episoden-Marker (kein SxxExx-Muster) — bleibt live.
        let name = "Serie A Live-Feed"
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: nil, name: name) == .live)
    }

    @Test func classifyM3UKindHandlesNilGroupTitleAndName() {
        #expect(ImportMapping.classifyM3UKind(url: "http://host/x/1.ts", groupTitle: nil, name: nil) == .live)
    }

    @Test func classifyM3UKindIsCaseInsensitiveForGroupTitle() {
        let url = "http://host/x/1.ts"
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: "vod | action", name: nil) == .vod)
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: "SERIES | Drama", name: nil) == .series)
    }

    @Test func classifyM3UKindTreatsUnparseableURLAsNoSignalDefaultingToLive() {
        #expect(ImportMapping.classifyM3UKind(url: "http://[", groupTitle: nil, name: nil) == .live)
    }

    @Test func classifyM3UKindDoesNotFlagNewsOrSportGroupsAsVOD() {
        // Regressions-Guard gegen zu aggressive Präfix-Erkennung.
        let url = "http://host/x/1.ts"
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: "News", name: nil) == .live)
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: "DE | Sport", name: nil) == .live)
    }

    @Test func classifyM3UKindDoesNotFlagBareMovieGroupPrefixAsVOD() {
        // B-410 Teil 2: „Movie News" ist ein Entertainment-/
        // Nachrichten-Bucket, kein VOD-Katalog — das bloße Wort „Movie" darf kein VOD-Signal mehr
        // sein (nur noch die spezifischeren "movies"/"film"/"filme").
        let url = "http://host/x/1.ts"
        #expect(ImportMapping.classifyM3UKind(url: url, groupTitle: "Movie News", name: nil) == .live)
    }

    @Test func m3uItemUsesClassifiedKindInsteadOfHardLive() {
        let vod = ParsedM3UItem(name: "Der Film", url: "http://host/movie/1.mkv", groupTitle: "VOD")
        #expect(ImportMapping.m3uItem(vod).kind == .vod)

        let series = ParsedM3UItem(name: "Breaking Bad S01E01", url: "http://host/stream/1.ts")
        #expect(ImportMapping.m3uItem(series).kind == .series)
    }

    @Test func m3uItemDefaultsToLiveForPlainStream() {
        let item = ParsedM3UItem(name: "Das Erste", url: "http://host/stream/1.ts", groupTitle: "DE | News")
        #expect(ImportMapping.m3uItem(item).kind == .live)
    }

    @Test func m3uItemClassificationDoesNotAffectCredentialGuardOrDigests() {
        // ADR-0002-Regression: die Kind-Heuristik darf streamURL-Nulling und die Digest-Bildung
        // nicht beeinflussen — beide Belange sind unabhängig voneinander.
        let item = ParsedM3UItem(name: "Der Film", url: "http://host/movie/maxuser/pass123/42.mp4")
        let dto = ImportMapping.m3uItem(item)
        #expect(dto.kind == .vod)
        #expect(dto.streamURL == nil, "Xtream-Pfad-Signatur bleibt credential-behaftet, unabhängig vom Kind")
        #expect(dto.streamID.count == 64)
    }
}
