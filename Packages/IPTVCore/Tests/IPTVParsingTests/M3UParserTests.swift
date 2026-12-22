import Foundation
import Testing
import IPTVModels
@testable import IPTVParsing

@Test func parsesExtinfWithAttributes() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1 tvg-id="das.de" tvg-logo="http://x/logo.png" group-title="DE",Das Erste
    http://host/stream/1.ts
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 1)
    #expect(items[0].tvgID == "das.de")
    #expect(items[0].groupTitle == "DE")
    #expect(items[0].name == "Das Erste")
    #expect(items[0].url == "http://host/stream/1.ts")
}

@Test func parsesExtDescBetweenExtinfAndURL() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1 group-title="Filme",Amber Horizon
    #EXTDESC:Zwei Schwestern kehren an die Küste zurück.
    http://host/movie.mp4
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 1)
    #expect(items[0].plot == "Zwei Schwestern kehren an die Küste zurück.")
    #expect(items[0].url == "http://host/movie.mp4")
}

@Test func parsesPlotAttributeOnExtinf() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1 plot="Kurzer Text" group-title="Filme",Titel
    http://host/movie.mp4
    """
    let items = try M3UParser().parse(raw)
    #expect(items[0].plot == "Kurzer Text")
}

@Test func extDescOverridesPlotAttribute() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1 plot="Attribut" group-title="Filme",Titel
    #EXTDESC:Direktive gewinnt
    http://host/movie.mp4
    """
    let items = try M3UParser().parse(raw)
    #expect(items[0].plot == "Direktive gewinnt")
}

@Test func emptyExtDescYieldsNilPlot() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1 group-title="Filme",Titel
    #EXTDESC:   
    http://host/movie.mp4
    """
    let items = try M3UParser().parse(raw)
    #expect(items[0].plot == nil)
}

@Test func skipsMalformedLines() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1,Valid Channel
    http://host/valid.ts
    #EXTINF:-1,Orphan
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 1)
    #expect(items[0].name == "Valid Channel")
}

@Test func appliesExtgrpGroup() throws {
    let raw = """
    #EXTM3U
    #EXTGRP:News
    #EXTINF:-1,Channel One
    http://host/one.ts
    #EXTINF:-1 group-title="Sports",Channel Two
    http://host/two.ts
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 2)
    #expect(items[0].groupTitle == "News")
    #expect(items[1].groupTitle == "Sports")
}

@Test func deduplicatesByURL() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1,Channel A
    http://host/dup.ts
    #EXTINF:-1,Channel A Duplicate
    http://host/dup.ts
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 1)
    #expect(items[0].name == "Channel A")
}

@Test func preservesEntryWithInlineExtgrp() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1,Channel A
    #EXTGRP:News
    http://host/a.ts
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 1)
    #expect(items[0].name == "Channel A")
    #expect(items[0].url == "http://host/a.ts")
    #expect(items[0].groupTitle == "News")
}

@Test func inlineExtgrpDoesNotLeakToLaterEntries() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1,A
    #EXTGRP:News
    http://host/a.ts
    #EXTINF:-1,B
    http://host/b.ts
    """
    let items = try M3UParser().parse(raw)
    #expect(items.count == 2)
    #expect(items[0].groupTitle == "News")
    #expect(items[1].groupTitle == nil)
}

@Test func parsesLatin1Data() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1,Kanäle
    http://host/kanaele.ts
    """
    let data = try #require(raw.data(using: .isoLatin1))
    let items = try M3UParser().parse(data)
    #expect(items.count == 1)
    #expect(items[0].name.contains("ä"))
}

@Test func parses50kEntriesWithoutQuadraticBlowup() throws {
    var lines = ["#EXTM3U"]
    lines.reserveCapacity(1 + 50_000 * 2)
    for index in 0..<50_000 {
        lines.append(#"#EXTINF:-1 tvg-id="ch\#(index)" tvg-logo="http://x/\#(index).png" group-title="Group\#(index % 20)",Channel \#(index)"#)
        lines.append("http://host/stream/\(index).ts")
    }
    let raw = lines.joined(separator: "\n")

    let parser = M3UParser()
    // B-847: Gemessen wird die CPU-Zeit dieses einen Threads, nicht die Wanduhr. Die Wanduhr misst
    // mit, was andere Tests desselben Ziels und andere Prozesse auf der Maschine gerade belegen:
    // Unter Last stand sie bei 4,2 bis 5,3 s (Ruhe: 0,5 bis 1 s) und riss die Grenze in einem von
    // 50 Läufen, ohne dass der Parser etwas anderes tat. `parse` ist synchron und läuft vollständig
    // auf diesem Thread — die Thread-CPU-Zeit enthält deshalb jede Rechenarbeit des Parsers und
    // keine Wartezeit auf fremde Last.
    let start = threadCPUTime()
    let itemCount = try parser.parse(raw).count
    let duration = threadCPUTime() - start

    #expect(itemCount == 50_000)
    // Dieselbe großzügige Grenze wie zuvor gegen echte Blowups (O(n²)): O(n) kostet ~0,5 s CPU;
    // erst eine Regression in den Sekunden-/Minutenbereich reißt die 5-s-Marke. Kein Mikro-Benchmark.
    #expect(duration < .seconds(5))
}

/// CPU-Zeit des aufrufenden Threads (Mach-Uhr `CLOCK_THREAD_CPUTIME_ID`).
private func threadCPUTime() -> Duration {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return .seconds(time.tv_sec) + .nanoseconds(time.tv_nsec)
}

// MARK: - url-tvg EPG-Header (B-114)

@Test func parsePlaylistReadsURLTVGFromHeader() throws {
    let raw = """
    #EXTM3U url-tvg="http://epg.example/guide.xml"
    #EXTINF:-1 tvg-id="das.de",Das Erste
    http://host/stream/1.ts
    """
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == "http://epg.example/guide.xml")
    #expect(playlist.items.count == 1)
}

@Test func parsePlaylistReadsXTVGURLVariant() throws {
    let raw = """
    #EXTM3U x-tvg-url="http://epg.example/alt.xml"
    #EXTINF:-1,Kanal
    http://host/stream/1.ts
    """
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == "http://epg.example/alt.xml")
}

@Test func parsePlaylistPrefersURLTVGOverXTVGURL() throws {
    let raw = """
    #EXTM3U url-tvg="http://epg.example/a.xml" x-tvg-url="http://epg.example/b.xml"
    #EXTINF:-1,Kanal
    http://host/stream/1.ts
    """
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == "http://epg.example/a.xml")
}

@Test func parsePlaylistFallsBackWhenURLTVGIsEmpty() throws {
    let raw = """
    #EXTM3U url-tvg="" x-tvg-url="http://epg.example/b.xml"
    #EXTINF:-1,Kanal
    http://host/stream/1.ts
    """
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == "http://epg.example/b.xml")
}

@Test func parsePlaylistWithoutEPGAttributeYieldsNil() throws {
    let raw = """
    #EXTM3U
    #EXTINF:-1,Kanal
    http://host/stream/1.ts
    """
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == nil)
}

@Test func parsePlaylistWithoutHeaderLineYieldsNil() throws {
    let raw = """
    #EXTINF:-1,Kanal
    http://host/stream/1.ts
    """
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == nil)
    #expect(playlist.items.count == 1)
}

@Test func parseWrapperMatchesParsePlaylistItems() throws {
    let raw = """
    #EXTM3U url-tvg="http://epg.example/guide.xml"
    #EXTINF:-1 tvg-id="das.de" group-title="DE",Das Erste
    http://host/stream/1.ts
    #EXTINF:-1,ZDF
    http://host/stream/2.ts
    """
    let viaParse = try M3UParser().parse(raw)
    let viaPlaylist = try M3UParser().parsePlaylist(raw)
    #expect(viaParse == viaPlaylist.items)
}

@Test func parsePlaylistStripsLeadingBOMBeforeHeaderDetection() throws {
    // UTF-8-BOM vor #EXTM3U (manche Provider): Kopfzeile muss trotzdem erkannt werden,
    // sonst geht die url-tvg-EPG-Adresse still verloren.
    let raw = "\u{FEFF}#EXTM3U url-tvg=\"http://epg.example/guide.xml\"\n#EXTINF:-1,Kanal\nhttp://host/stream/1.ts"
    let playlist = try M3UParser().parsePlaylist(raw)
    #expect(playlist.epgURL == "http://epg.example/guide.xml")
    #expect(playlist.items.count == 1)
}

// MARK: - Anfrage-Header (B-893)

private func hintedPlaylist(_ lines: [String]) throws -> ParsedM3UPlaylist {
    try M3UParser().parsePlaylist((["#EXTM3U"] + lines).joined(separator: "\n"))
}

@Test func parsesVLCOptionHeaders() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "#EXTVLCOPT:http-user-agent=Mozilla/5.0 Test",
        "#extvlcopt:HTTP-Referrer=https://example.com/live",
        "http://host/a.m3u8"
    ])
    let hints = playlist.requestHints["http://host/a.m3u8"]
    #expect(hints?.userAgent == "Mozilla/5.0 Test")
    #expect(hints?.referer == "https://example.com/live")
}

@Test func parsesVLCOptionRefererSpelling() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "#EXTVLCOPT:http-referer=https://example.com/",
        "http://host/a.m3u8"
    ])
    #expect(playlist.requestHints["http://host/a.m3u8"]?.referer == "https://example.com/")
    #expect(playlist.requestHints["http://host/a.m3u8"]?.userAgent == nil)
}

@Test func parsesKodiStreamAndManifestHeaders() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "#KODIPROP:inputstream.adaptive.stream_headers=User-Agent=Foo%20Bar&Referer=https%3A%2F%2Fexample.com%2Fp%3Fa%3D1",
        "http://host/a.mpd",
        "#EXTINF:-1,B",
        "#KODIPROP:inputstream.adaptive.manifest_headers=user-agent=Manifest%2FUA",
        "http://host/b.mpd"
    ])
    #expect(playlist.requestHints["http://host/a.mpd"]?.userAgent == "Foo Bar")
    #expect(playlist.requestHints["http://host/a.mpd"]?.referer == "https://example.com/p?a=1")
    #expect(playlist.requestHints["http://host/b.mpd"]?.userAgent == "Manifest/UA")
}

@Test func splitsPipeAttachmentFromURL() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "http://host/a.m3u8|User-Agent=Agent%201&Referer=https://example.com/&X-Other=1"
    ])
    #expect(playlist.items[0].url == "http://host/a.m3u8")
    let hints = playlist.requestHints["http://host/a.m3u8"]
    #expect(hints?.userAgent == "Agent 1")
    #expect(hints?.referer == "https://example.com/")
}

@Test func attachmentWithoutKnownHeaderIsStrippedButYieldsNoHints() throws {
    let playlist = try hintedPlaylist(["#EXTINF:-1,A", "http://host/a.m3u8|X-Other=1"])
    #expect(playlist.items[0].url == "http://host/a.m3u8")
    #expect(playlist.requestHints.isEmpty)
}

@Test func pipeWithoutEqualsStaysPartOfAddress() throws {
    let playlist = try hintedPlaylist(["#EXTINF:-1,A", "http://host/a|b.ts"])
    #expect(playlist.items[0].url == "http://host/a|b.ts")
    #expect(playlist.requestHints.isEmpty)
}

@Test func firstNonEmptyValueWinsAndAttachmentComesLast() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "#EXTVLCOPT:http-user-agent=",
        "#EXTVLCOPT:http-user-agent=First",
        "#EXTVLCOPT:http-user-agent=Second",
        "http://host/a.ts|User-Agent=Attach&Referer=https://example.com/"
    ])
    let hints = playlist.requestHints["http://host/a.ts"]
    #expect(hints?.userAgent == "First")
    #expect(hints?.referer == "https://example.com/")
}

@Test func headersDoNotLeakToNextEntry() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "#EXTVLCOPT:http-user-agent=OnlyA",
        "http://host/a.ts",
        "#EXTINF:-1,B",
        "http://host/b.ts",
        "#EXTINF:-1,C",
        "#EXTVLCOPT:http-user-agent=Dropped",
        "#EXTINF:-1,D",
        "http://host/d.ts"
    ])
    #expect(playlist.requestHints["http://host/a.ts"]?.userAgent == "OnlyA")
    #expect(playlist.requestHints["http://host/b.ts"] == nil)
    #expect(playlist.requestHints["http://host/d.ts"] == nil)
    #expect(playlist.requestHints.count == 1)
}

@Test func ignoresUnknownVLCAndKodiOptions() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A",
        "#EXTVLCOPT:network-caching=1000",
        "#EXTVLCOPT:http-cookie=secret=1",
        "#KODIPROP:inputstream.adaptive.license_type=clearkey",
        "#KODIPROP:inputstream.adaptive.stream_headers=Cookie=abc&Authorization=Bearer%20x",
        "http://host/a.ts"
    ])
    #expect(playlist.requestHints.isEmpty)
    #expect(playlist.items.count == 1)
}

@Test func parsesExtHttpJSON() throws {
    let playlist = try hintedPlaylist([
        #"#EXTINF:-1,A"#,
        #"#EXTHTTP:{"User-Agent":"JsonAgent","Referer":"https://example.com/x","Cookie":"c=1"}"#,
        "http://host/a.ts",
        "#EXTINF:-1,B",
        "#EXTHTTP:{kaputt",
        "http://host/b.ts"
    ])
    #expect(playlist.requestHints["http://host/a.ts"]?.userAgent == "JsonAgent")
    #expect(playlist.requestHints["http://host/a.ts"]?.referer == "https://example.com/x")
    #expect(playlist.requestHints["http://host/b.ts"] == nil)
}

@Test func duplicateCheckUsesAddressWithoutAttachment() throws {
    let playlist = try hintedPlaylist([
        "#EXTINF:-1,A", "http://host/a.ts|User-Agent=One",
        "#EXTINF:-1,B", "http://host/a.ts|User-Agent=Two"
    ])
    #expect(playlist.items.count == 1)
    #expect(playlist.requestHints["http://host/a.ts"]?.userAgent == "One")
}

@Test func parsedItemKeepsItsSize() {
    // Sieben Strings bzw. optionale Strings à 16 Byte plus der optionale Versatz (`Int?`, 9 Byte,
    // auf 16 aufgerundet) — B-893 PR 2 erlaubt höchstens 16 Byte Wachstum. Die Sendernummer
    // (B-893 PR 3) liegt als `UInt32` in den freien Byte hinter dem Versatz und lässt das Element
    // NICHT wachsen; ein `Int32?` hätte 8 Byte gekostet. Das Radio-Kennzeichen (B-893 Teil 3)
    // nimmt eines der drei Byte zwischen Versatz und Nummer. Die Header liegen bewusst NICHT am
    // Eintrag.
    #expect(MemoryLayout<ParsedM3UItem>.stride == 8 * MemoryLayout<String>.stride)
}
