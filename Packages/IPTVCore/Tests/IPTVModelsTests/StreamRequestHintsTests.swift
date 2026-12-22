import Foundation
import Testing
@testable import IPTVModels

/// Der einzige Weg zu `StreamRequestHints` ist ein prüfender Init (B-893).
@Suite struct StreamRequestHintsTests {

    @Test func acceptsValidUserAgentAndReferer() {
        let hints = StreamRequestHints(userAgent: "  Mozilla/5.0 \n", referer: "https://example.com/page")
        #expect(hints?.userAgent == "Mozilla/5.0")
        #expect(hints?.referer == "https://example.com/page")
    }

    @Test func bothNilOrEmptyYieldsNil() {
        #expect(StreamRequestHints(userAgent: nil, referer: nil) == nil)
        #expect(StreamRequestHints(userAgent: "   ", referer: "") == nil)
    }

    @Test func controlCharacterDiscardsOnlyThatValue() {
        let hints = StreamRequestHints(userAgent: "Agent\r\nX-Evil: 1", referer: "https://example.com/")
        #expect(hints?.userAgent == nil)
        #expect(hints?.referer == "https://example.com/")
        #expect(StreamRequestHints(userAgent: "A\u{0}B", referer: nil) == nil)
    }

    @Test func userAgentIsCappedAt512Bytes() {
        #expect(StreamRequestHints(userAgent: String(repeating: "a", count: 512), referer: nil) != nil)
        #expect(StreamRequestHints(userAgent: String(repeating: "a", count: 513), referer: nil) == nil)
        // Mehrbyte-Zeichen zählen in Bytes: 257 × 2 Bytes = 514.
        #expect(StreamRequestHints(userAgent: String(repeating: "ä", count: 257), referer: nil) == nil)
    }

    @Test func refererIsCappedAt2048Bytes() {
        let ok = "https://example.com/" + String(repeating: "a", count: 2048 - 20)
        let tooLong = ok + "a"
        #expect(StreamRequestHints(userAgent: nil, referer: ok) != nil)
        #expect(StreamRequestHints(userAgent: nil, referer: tooLong) == nil)
    }

    @Test func refererNeedsHttpOrHttpsWithHost() {
        #expect(StreamRequestHints(userAgent: nil, referer: "ftp://example.com/") == nil)
        #expect(StreamRequestHints(userAgent: nil, referer: "javascript:alert(1)") == nil)
        #expect(StreamRequestHints(userAgent: nil, referer: "https://") == nil)
        #expect(StreamRequestHints(userAgent: nil, referer: "example.com") == nil)
        #expect(StreamRequestHints(userAgent: nil, referer: "HTTP://example.com") != nil)
    }

    @Test func invalidRefererKeepsValidUserAgent() {
        let hints = StreamRequestHints(userAgent: "VLC", referer: "nonsense")
        #expect(hints?.userAgent == "VLC")
        #expect(hints?.referer == nil)
    }

    @Test func mediaItemDefaultsToNoHints() {
        let item = MediaItem(
            id: "1", title: "t", url: URL(string: "https://example.com/a")!, streamType: .unknown, kind: .live
        )
        #expect(item.requestHints == nil)
    }
}
