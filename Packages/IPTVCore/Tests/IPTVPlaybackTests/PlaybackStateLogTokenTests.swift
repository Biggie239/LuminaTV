import IPTVModels
import Testing
@testable import IPTVPlayback

@Suite struct PlaybackStateLogTokenTests {
    @Test(arguments: [
        (PlaybackState.idle, "idle"),
        (.loading, "loading"),
        (.playing, "playing"),
        (.paused, "paused"),
        (.buffering, "buffering"),
        (.ended, "ended")
    ])
    func everyStateHasItsOwnToken(state: PlaybackState, expected: String) {
        #expect(state.logToken == expected)
    }

    /// ADR 0002: Die Fehlermeldung kann Anbietertext oder eine Adresse enthalten und darf deshalb
    /// nie im Protokoll landen — auch nicht als Teil des Zustands-Tokens.
    @Test func failureTokenNeverCarriesTheUnderlyingMessage() {
        let token = PlaybackState.failed(.loadFailed("http://example.invalid/geheim.ts")).logToken
        #expect(token == "failed")
        #expect(!token.contains("example"))
        #expect(PlaybackState.failed(.engineUnavailable).logToken == token)
    }
}
