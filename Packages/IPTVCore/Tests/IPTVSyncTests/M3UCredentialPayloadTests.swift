import Foundation
import Testing
@testable import IPTVSync

/// B-733 PR 1: Decoder-Alphabet für die versionierte M3U-Nutzlast.
/// v1-Secrets bleiben byte-identisch lesbar; v2 (JSON, `version >= 2`) liefert die Playlist-URL
/// plus optionale Übersteuerung. Bestehende `ProviderAccessTests` für den v1-Pfad bleiben
/// unverändert — diese Suite ergänzt nur die neuen Klassen.
struct M3UCredentialPayloadTests {
    private let v1URL = "https://provider.example/get.php?username=demo&password=secret"
    private let overrideURL = "https://provider.example/xmltv.php?username=demo&password=secret"

    // MARK: - v1

    @Test func v1RawURLReadsPlaylistAndNoOverride() throws {
        let payload = try ProviderAccess.m3uPayload(secret: Data(v1URL.utf8))
        #expect(payload.version == 1)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == nil)
        #expect(try ProviderAccess.m3uPlaylistURL(secret: Data(v1URL.utf8)).absoluteString == v1URL)
    }

    @Test func v1WhitespaceIsTrimmedLikeToday() throws {
        let secret = Data("  \(v1URL)  \n".utf8)
        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == nil)
        #expect(try ProviderAccess.m3uPlaylistURL(secret: secret).absoluteString == v1URL)
    }

    @Test func v1NonHTTPSchemeStillYieldsPlaylistURL() throws {
        let raw = "file:///tmp/playlist.m3u"
        let payload = try ProviderAccess.m3uPayload(secret: Data(raw.utf8))
        #expect(payload.playlistURL == raw)
        #expect(payload.epgOverrideURL == nil)
        #expect(try ProviderAccess.m3uPlaylistURL(secret: Data(raw.utf8)).absoluteString == raw)
    }

    // MARK: - v2

    @Test func v2WithOverrideReadsPlaylistAndOverride() throws {
        let secret = try M3UCredentialPayload(
            version: 2,
            playlistURL: v1URL,
            epgOverrideURL: overrideURL
        ).encoded()

        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 2)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == overrideURL)
        #expect(try ProviderAccess.m3uPlaylistURL(secret: secret).absoluteString == v1URL)
    }

    @Test func v2WithoutOverrideReadsPlaylistAndNilOverride() throws {
        let secret = try M3UCredentialPayload(
            version: 2,
            playlistURL: v1URL,
            epgOverrideURL: nil
        ).encoded()

        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 2)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == nil)
        #expect(try ProviderAccess.m3uPlaylistURL(secret: secret).absoluteString == v1URL)
    }

    @Test func v2WithHigherVersionStillReadsPlaylistURL() throws {
        let secret = Data(
            """
            {"version":3,"playlistURL":"https://provider.example/get.php","extraField":"ignored"}
            """.utf8
        )
        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 3)
        #expect(payload.playlistURL == "https://provider.example/get.php")
        #expect(try ProviderAccess.m3uPlaylistURL(secret: secret).absoluteString == "https://provider.example/get.php")
    }

    @Test func v2WithWhitespaceOnlyOverrideNormalizesToNil() throws {
        let secret = Data(
            """
            {"version":2,"playlistURL":"\(v1URL)","epgOverrideURL":"   "}
            """.utf8
        )
        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 2)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == nil)
    }

    // MARK: - keine v2-Erkennung

    @Test func versionOneJSONFallsThroughToV1PathAndFailsThere() {
        // Arbeitsliste PR 1, Punkt 2: `version < 2` lehnt `recognizedV2Payload` ab — das JSON
        // selbst ist keine gültige v1-URL (kein Schema), scheitert also im v1-Pfad.
        let secret = Data(
            """
            {"version":1,"playlistURL":"\(v1URL)"}
            """.utf8
        )
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPayload(secret: secret)
        }
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: secret)
        }
    }

    @Test func v2WithEmptyPlaylistURLFallsThroughToV1PathAndFailsThere() {
        // Arbeitsliste PR 1, Punkt 2: eine leere `playlistURL` lehnt `recognizedV2Payload` ab.
        let secret = Data(
            """
            {"version":2,"playlistURL":""}
            """.utf8
        )
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPayload(secret: secret)
        }
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: secret)
        }
    }

    @Test func v2WithUnusablePlaylistURLFallsThroughToV1PathAndFailsThere() {
        // Nachtrag T1: seit Punkt 3 validiert `recognizedV2Payload` `playlistURL` mit derselben
        // Regel wie der v1-Pfad — eine Nutzlast ohne Schema fällt jetzt in den v1-Pfad und
        // scheitert dort laut, statt in `m3uPayload` zu gelingen und erst in `m3uPlaylistURL`
        // zu scheitern.
        let secret = Data(
            """
            {"version":2,"playlistURL":"kein url"}
            """.utf8
        )
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPayload(secret: secret)
        }
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: secret)
        }
    }

    @Test func brokenJSONStartingWithBraceFallsThroughToInvalidURL() {
        let secret = Data("{not-json".utf8)
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPayload(secret: secret)
        }
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: secret)
        }
    }

    @Test func nonUTF8BytesThrowInvalidURL() {
        let secret = Data([0xFF, 0xFE, 0x00, 0x01])
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPayload(secret: secret)
        }
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: secret)
        }
    }

    @Test func emptyBytesThrowInvalidURL() {
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPayload(secret: Data())
        }
        #expect(throws: M3UAccessError.invalidURL) {
            _ = try ProviderAccess.m3uPlaylistURL(secret: Data())
        }
    }

    // MARK: - Schreibregel (secretData)

    /// Ohne Übersteuerung bleiben die Bytes byte-identisch mit der rohen Adresse. Das ist die
    /// Zusage aus Nutzerentscheid F1: Ältere App-Stände lesen unübersteuerte Quellen weiter.
    @Test func writesByteIdenticalV1WithoutOverride() throws {
        let secret = try #require(
            M3UCredentialPayload.secretData(playlistURL: v1URL, epgOverrideURL: nil)
        )
        #expect(secret == Data(v1URL.utf8))
    }

    /// Nur Leerzeichen zählen als „keine Übersteuerung" — sonst entstünde eine v2-Nutzlast,
    /// die einen leeren Wert transportiert und ältere Stände grundlos aussperrt.
    @Test func whitespaceOnlyOverrideStillWritesV1() throws {
        let secret = try #require(
            M3UCredentialPayload.secretData(playlistURL: v1URL, epgOverrideURL: "   ")
        )
        #expect(secret == Data(v1URL.utf8))
    }

    /// Mit Übersteuerung entsteht v2, und beide Adressen kommen unverändert wieder heraus.
    @Test func writesV2WithOverrideAndReadsBothBack() throws {
        let secret = try #require(
            M3UCredentialPayload.secretData(playlistURL: v1URL, epgOverrideURL: overrideURL)
        )
        let payload = try ProviderAccess.m3uPayload(secret: secret)
        #expect(payload.version == 2)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == overrideURL)
    }

    /// Der Rundlauf, den die Oberfläche geht: Übersteuerung setzen, später leeren. Danach müssen
    /// die Bytes wieder byte-identisch mit v1 sein — sonst bliebe eine Quelle für ältere Stände
    /// unlesbar, obwohl der Nutzer die Übersteuerung entfernt hat.
    @Test func clearingOverrideReturnsToByteIdenticalV1() throws {
        let withOverride = try #require(
            M3UCredentialPayload.secretData(playlistURL: v1URL, epgOverrideURL: overrideURL)
        )
        #expect(try ProviderAccess.m3uPayload(secret: withOverride).version == 2)

        let cleared = try #require(
            M3UCredentialPayload.secretData(playlistURL: v1URL, epgOverrideURL: "")
        )
        #expect(cleared == Data(v1URL.utf8))
    }

    /// Führende und nachlaufende Leerzeichen der Playlist-Adresse werden getrimmt — identisch
    /// zum bisherigen Encoder, damit die Änderung des Speicherorts nichts am Ergebnis dreht.
    @Test func trimsPlaylistURLLikeTheFormerEncoder() throws {
        let secret = try #require(
            M3UCredentialPayload.secretData(playlistURL: "  \(v1URL)  ", epgOverrideURL: nil)
        )
        #expect(secret == Data(v1URL.utf8))
    }

    // MARK: - Rundlauf

    /// Der eigentliche Save-Rundlauf: ein v2-Secret wird gelesen, die beiden gelesenen Adressen
    /// gehen unverändert wieder an `secretData` — das Ergebnis muss byte-identisch mit dem
    /// Original sein. Lesen (`m3uPayload`) und Schreiben (`secretData`) waren bisher nur
    /// einzeln geprüft, nie im Zusammenspiel.
    @Test func roundTripV2SecretReencodesByteIdentical() throws {
        let original = try #require(
            M3UCredentialPayload.secretData(playlistURL: v1URL, epgOverrideURL: overrideURL)
        )
        let payload = try ProviderAccess.m3uPayload(secret: original)
        let reencoded = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: payload.playlistURL, epgOverrideURL: payload.epgOverrideURL
            )
        )
        #expect(reencoded == original)
    }

    /// Derselbe Rundlauf für v1 ohne Übersteuerung — muss ebenfalls byte-identisch bleiben.
    @Test func roundTripV1SecretWithoutOverrideReencodesByteIdentical() throws {
        let original = Data(v1URL.utf8)
        let payload = try ProviderAccess.m3uPayload(secret: original)
        let reencoded = try #require(
            M3UCredentialPayload.secretData(
                playlistURL: payload.playlistURL, epgOverrideURL: payload.epgOverrideURL
            )
        )
        #expect(reencoded == original)
    }

    /// Nagelt die JSON-Schlüsselnamen fest — bewusst HANDGESCHRIEBEN statt über `encoded()`
    /// erzeugt, damit ein künftiger Encoder den Schlüsselbund nicht still umschreiben kann,
    /// ohne dass dieser Test es bemerkt.
    @Test func decodesHandWrittenJSONWithExpectedKeyNames() throws {
        let secret = Data(
            """
            {"version":2,"playlistURL":"\(v1URL)","epgOverrideURL":"\(overrideURL)"}
            """.utf8
        )
        let payload = try M3UCredentialPayload.decoded(from: secret)
        #expect(payload.version == 2)
        #expect(payload.playlistURL == v1URL)
        #expect(payload.epgOverrideURL == overrideURL)
    }
}
