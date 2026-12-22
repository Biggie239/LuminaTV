import Foundation
import Testing
import IPTVModels
@testable import IPTVTopShelf

/// B-747 PR 1: Das Eingabe-Alphabet des Deep-Link-Parsers, je Zeile ein definiertes Verhalten
/// (Plan §3). Alles Nichtaufgezählte muss verworfen werden — die Tests zählen deshalb sowohl
/// die Annahme- als auch die Verwerfungsfälle ausdrücklich auf.
@Suite("TopShelfDeepLink")
struct TopShelfDeepLinkTests {
    private static let sourceID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func validURL(
        kind: String = "vod",
        source: String = TopShelfDeepLinkTests.sourceID.uuidString,
        stream: String = "4711"
    ) -> URL {
        var components = URLComponents()
        components.scheme = "luminatv"
        components.host = "detail"
        components.queryItems = [
            URLQueryItem(name: "kind", value: kind),
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "stream", value: stream),
        ]
        return components.url!
    }

    // MARK: Roundtrip — Bauweg und Parseweg sind dieselbe Wahrheit

    @Test(arguments: [ChannelKind.live, .vod, .series])
    func roundtripPreservesAllFields(kind: ChannelKind) throws {
        let link = try #require(TopShelfDeepLink(kind: kind, sourceID: Self.sourceID, streamID: "abc-123"))
        let url = try #require(link.url)
        let parsed = try #require(TopShelfDeepLink(url: url))
        #expect(parsed == link)
    }

    @Test func parsesValidURL() throws {
        let parsed = try #require(TopShelfDeepLink(url: validURL()))
        #expect(parsed.kind == .vod)
        #expect(parsed.sourceID == Self.sourceID)
        #expect(parsed.streamID == "4711")
    }

    /// `streamID`s aus M3U-Quellen sind Hashes/Wörter mit Sonderzeichen — der Roundtrip
    /// muss auch percent-encoding-pflichtige Werte unverändert tragen.
    @Test func roundtripSurvivesCharactersNeedingEncoding() throws {
        let streamID = "serie/staffel 1&folge=2?ß"
        let link = try #require(TopShelfDeepLink(kind: .series, sourceID: Self.sourceID, streamID: streamID))
        let url = try #require(link.url)
        let parsed = try #require(TopShelfDeepLink(url: url))
        #expect(parsed.streamID == streamID)
    }

    // MARK: Verwerfungs-Alphabet

    @Test func rejectsForeignScheme() {
        let url = URL(string: "https://detail?kind=vod&source=\(Self.sourceID.uuidString)&stream=1")!
        #expect(TopShelfDeepLink(url: url) == nil)
    }

    @Test func rejectsForeignHost() {
        let url = URL(string: "luminatv://play?kind=vod&source=\(Self.sourceID.uuidString)&stream=1")!
        #expect(TopShelfDeepLink(url: url) == nil)
    }

    @Test func rejectsMissingParameter() {
        let url = URL(string: "luminatv://detail?kind=vod&source=\(Self.sourceID.uuidString)")!
        #expect(TopShelfDeepLink(url: url) == nil)
    }

    @Test func rejectsExtraParameter() {
        let url = URL(string: "luminatv://detail?kind=vod&source=\(Self.sourceID.uuidString)&stream=1&autoplay=1")!
        #expect(TopShelfDeepLink(url: url) == nil)
    }

    /// Ein doppelter Parameter ist ein klassischer Verwechslungs-Trick (der Parser nimmt den
    /// einen, der Konsument den anderen) — hier: verwerfen, nicht wählen.
    @Test func rejectsDuplicateParameter() {
        let url = URL(string: "luminatv://detail?kind=vod&kind=series&source=\(Self.sourceID.uuidString)&stream=1")!
        #expect(TopShelfDeepLink(url: url) == nil)
    }

    @Test func rejectsEmptyValue() {
        #expect(TopShelfDeepLink(url: validURL(stream: "")) == nil)
    }

    @Test func rejectsOverlongValue() {
        let overlong = String(repeating: "a", count: TopShelfDeepLink.maxValueLength + 1)
        #expect(TopShelfDeepLink(url: validURL(stream: overlong)) == nil)
    }

    @Test func acceptsValueAtExactLengthLimit() throws {
        let atLimit = String(repeating: "a", count: TopShelfDeepLink.maxValueLength)
        let parsed = try #require(TopShelfDeepLink(url: validURL(stream: atLimit)))
        #expect(parsed.streamID == atLimit)
    }

    @Test func rejectsUnknownKind() {
        #expect(TopShelfDeepLink(url: validURL(kind: "radio")) == nil)
    }

    @Test func rejectsInvalidSourceUUID() {
        #expect(TopShelfDeepLink(url: validURL(source: "nicht-eine-uuid")) == nil)
    }

    @Test func rejectsURLWithoutQuery() {
        #expect(TopShelfDeepLink(url: URL(string: "luminatv://detail")!) == nil)
    }

    // MARK: Bauweg-Grenzen (Bau muss Parse immer überleben)

    @Test func builderRejectsEmptyStreamID() {
        #expect(TopShelfDeepLink(kind: .vod, sourceID: Self.sourceID, streamID: "") == nil)
    }

    @Test func builderRejectsOverlongStreamID() {
        let overlong = String(repeating: "x", count: TopShelfDeepLink.maxValueLength + 1)
        #expect(TopShelfDeepLink(kind: .vod, sourceID: Self.sourceID, streamID: overlong) == nil)
    }
}
