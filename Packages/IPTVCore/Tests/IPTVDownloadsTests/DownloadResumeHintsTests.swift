import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Kostenlose Auskünfte aus den ohnehin empfangenen Antwortköpfen (B-735 / B-740).
///
/// **Keine Zusatzanfrage, keine Werte:** Ob der Anbieter Teilabrufe unterstützt und ob er einen
/// Fingerabdruck der Datei mitliefert, steht in jeder Download-Antwort. Die Werte selbst — ETag,
/// Last-Modified, Accept-Ranges — gehören nicht ins Protokoll; ADR 0002 lässt nur typisierte
/// Wahrheitswerte zu.
@Suite struct DownloadResumeHintsTests {

    @Test func bytesRangeAndBothFingerprintsAreDetected() throws {
        let hints = try hints([
            "Accept-Ranges": "bytes",
            "ETag": "\"abc\"",
            "Last-Modified": "Wed, 21 Oct 2015 07:28:00 GMT"
        ])
        #expect(hints.supportsPartialRequests)
        #expect(hints.hasEntityTag)
        #expect(hints.hasLastModified)
    }

    @Test func missingHeadersMeanNoSupportAndNoFingerprint() throws {
        let hints = try hints([:])
        #expect(hints.supportsPartialRequests == false)
        #expect(hints.hasEntityTag == false)
        #expect(hints.hasLastModified == false)
    }

    @Test func acceptRangesNoneIsNotPartialSupport() throws {
        let hints = try hints(["Accept-Ranges": "none"])
        #expect(hints.supportsPartialRequests == false)
    }

    @Test func headerNamesAreReadCaseInsensitively() throws {
        let hints = try hints([
            "accept-ranges": "Bytes",
            "etag": "W/\"weak\"",
            "last-modified": "Tue, 15 Nov 1994 12:45:26 GMT"
        ])
        #expect(hints.supportsPartialRequests)
        #expect(hints.hasEntityTag)
        #expect(hints.hasLastModified)
    }

    @Test func emptyFingerprintValuesDoNotCount() throws {
        let hints = try hints(["ETag": "  ", "Last-Modified": ""])
        #expect(hints.hasEntityTag == false)
        #expect(hints.hasLastModified == false)
    }

    private func hints(_ fields: [String: String]) throws -> DownloadResumeHints {
        let url = try #require(URL(string: "https://host.invalid/f.mkv"))
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: fields)
        )
        return DownloadResumeHints(http: response)
    }
}
