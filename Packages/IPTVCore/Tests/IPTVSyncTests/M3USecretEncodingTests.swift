import Foundation
import Testing
@testable import IPTVSync

struct M3USecretEncodingTests {
    private let playlist = "https://provider.example/get.php?username=demo&password=secret"
    private let override = "https://provider.example/xmltv.php?username=demo&password=secret"

    @Test func emptyOverrideWritesV1URLBytes() throws {
        let secret = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: nil))
        #expect(secret == Data(playlist.utf8))
        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 1)
        #expect(payload.epgOverrideURL == nil)
    }

    @Test func whitespaceOverrideStillWritesV1() throws {
        let secret = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: "  "))
        #expect(secret == Data(playlist.utf8))
    }

    @Test func setOverrideWritesV2Payload() throws {
        let secret = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: override))
        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 2)
        #expect(payload.playlistURL == playlist)
        #expect(payload.epgOverrideURL == override)
    }

    @Test func clearingOverrideReturnsToV1() throws {
        let withOverride = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: override))
        #expect((try ProviderAccess.m3uPayload(secret: withOverride)).version == 2)
        let cleared = try #require(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: ""))
        #expect(cleared == Data(playlist.utf8))
    }

    @Test func invalidOverrideReturnsNil() {
        #expect(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: "kein url") == nil)
        #expect(M3UCredentialPayload.secretData(playlistURL: playlist, epgOverrideURL: "ftp://x.example/guide.xml") == nil)
    }
}
