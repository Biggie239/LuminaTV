import Foundation
import Testing
@testable import IPTVProviders

/// `max_connections` und `active_cons` in `user_info` (B-859). Panels senden Zahl oder String;
/// `"0"`, Text und fehlend heißen unbekannt.
@Suite("XtreamUserInfo — Verbindungsgrenze")
struct XtreamUserInfoConnectionTests {
    private func decode(_ fields: String) throws -> XtreamUserInfo {
        let json = #"{"username": "u", "auth": 1\#(fields)}"#
        return try JSONDecoder().decode(XtreamUserInfo.self, from: Data(json.utf8))
    }

    @Test func aStringLimitIsRead() throws {
        let info = try decode(#", "max_connections": "1", "active_cons": "0""#)
        #expect(info.maxConnections == 1)
        #expect(info.activeConnections == 0)
    }

    @Test func aNumericLimitIsRead() throws {
        #expect(try decode(#", "max_connections": 3"#).maxConnections == 3)
    }

    @Test func aMissingLimitIsUnknown() throws {
        let info = try decode("")
        #expect(info.maxConnections == nil)
        #expect(info.activeConnections == nil)
    }

    @Test func zeroIsUnknownNotALimit() throws {
        #expect(try decode(#", "max_connections": "0""#).maxConnections == nil)
        #expect(try decode(#", "max_connections": 0"#).maxConnections == nil)
    }

    @Test func textAndNullAreUnknown() throws {
        #expect(try decode(#", "max_connections": "viele""#).maxConnections == nil)
        #expect(try decode(#", "max_connections": null"#).maxConnections == nil)
    }

    @Test func theInitializerKeepsTheLimit() {
        let info = XtreamUserInfo(
            username: "u", auth: 1, status: nil, expDate: nil, isTrial: nil, maxConnections: 2
        )
        #expect(info.maxConnections == 2)
        #expect(XtreamUserInfo(
            username: "u", auth: 1, status: nil, expDate: nil, isTrial: nil, maxConnections: 0
        ).maxConnections == nil)
    }
}
