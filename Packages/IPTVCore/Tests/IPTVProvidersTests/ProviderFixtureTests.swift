import Foundation
import Testing
@testable import IPTVParsing

@Test func fixtureM3UFieldInventory() throws {
    let url = Bundle.module.url(forResource: "sample", withExtension: "m3u")!
    let raw = try String(contentsOf: url, encoding: .utf8)
    let items = try M3UParser().parse(raw)

    let groups = Set(items.compactMap(\.groupTitle))
    #expect(groups.contains("UK"))
    #expect(groups.contains("News"))

    let streamFormats = Set(items.map { $0.url.hasSuffix(".ts") ? "ts" : ($0.url.hasSuffix(".m3u8") ? "hls" : "other") })
    #expect(streamFormats.contains("ts"))
    #expect(streamFormats.contains("hls"))
}

@Test func fixtureXtreamAuthShape() throws {
    let url = Bundle.module.url(forResource: "xtream_auth", withExtension: "json")!
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    let userInfo = json?["user_info"] as? [String: Any]
    #expect(userInfo?["username"] as? String == "demo_user")
    #expect(userInfo?["auth"] as? Int == 1)
}

@Test func fixtureXtreamLiveStreamsShape() throws {
    let url = Bundle.module.url(forResource: "xtream_live_streams", withExtension: "json")!
    let streams = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]]
    #expect(streams?.count == 2)
    #expect(streams?.first?["stream_id"] as? Int == 101)
    #expect(streams?.first?["tv_archive"] as? Int == 1)
}
