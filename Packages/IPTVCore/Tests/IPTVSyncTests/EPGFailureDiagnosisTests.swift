import Foundation
import Testing
import IPTVParsing
@testable import IPTVSync

/// B-905 PR 2, Plan §8 Nr. 5: Diagnosewörter als reine Funktion — feste Wörter, Fehlerart, Nummer,
/// nie die Adresse.
@Suite struct EPGFailureDiagnosisTests {
    private let secretURL = "https://nutzer:geheimes-passwort@epg.example.test/pfad/xmltv.xml?token=GEHEIM123#frag"

    private func urlError(_ code: URLError.Code) -> URLError {
        URLError(code, userInfo: [
            NSURLErrorFailingURLStringErrorKey: secretURL,
            NSURLErrorFailingURLErrorKey: URL(string: secretURL)!,
            NSLocalizedDescriptionKey: "Nicht erreichbar: \(secretURL)"
        ])
    }

    @Test func theMappingIsFixed() throws {
        func word(_ error: Error, _ fallback: EPGProgrammeFailureWord = .write) -> EPGProgrammeFailureWord? {
            EPGFailureDiagnosis.diagnose(error, fallback: fallback)?.word
        }
        #expect(word(EPGExternalDownloadError.http(401)) == .blocked)
        #expect(word(EPGExternalDownloadError.http(403)) == .blocked)
        #expect(word(EPGExternalDownloadError.http(429)) == .blocked)
        #expect(word(EPGExternalDownloadError.http(451)) == .blocked)
        #expect(word(EPGExternalDownloadError.http(404)) == .download)
        #expect(word(EPGExternalDownloadError.http(503)) == .download)
        #expect(word(EPGExternalDownloadError.tooLarge) == .tooLarge)
        #expect(word(EPGExternalDownloadError.insecureRedirect) == .insecureRedirect)
        #expect(word(EPGExternalDownloadError.tooManyRedirects) == .insecureRedirect)
        #expect(word(EPGExternalDownloadError.transport(-1009)) == .download)
        #expect(word(urlError(.timedOut)) == .download)
        #expect(word(EPGFeedUnpacker.UnpackError.outputLimitExceeded) == .tooLarge)
        #expect(word(EPGFeedUnpacker.UnpackError.corruptArchive) == .unpack)
        #expect(word(EPGFeedUnpacker.UnpackError.checksumMismatch) == .unpack)
        #expect(word(XMLTVParseError.malformed) == .notXMLTV)
        #expect(word(TransportProbe(), .write) == .write, "unbekannte Fehler erhalten das Wort ihrer Stufe")
        #expect(word(TransportProbe(), .unpack) == .unpack)
    }

    @Test func numbersAreStatusOrCodeOnly() {
        #expect(EPGFailureDiagnosis.diagnose(EPGExternalDownloadError.http(503), fallback: .download)?.code == 503)
        #expect(EPGFailureDiagnosis.diagnose(urlError(.timedOut), fallback: .download)?.code == URLError.Code.timedOut.rawValue)
        #expect(EPGFailureDiagnosis.diagnose(EPGExternalDownloadError.tooLarge, fallback: .download)?.code == nil)
    }

    @Test func cancellationIsNotAFailure() {
        #expect(EPGFailureDiagnosis.diagnose(CancellationError(), fallback: .download) == nil)
        #expect(EPGFailureDiagnosis.diagnose(URLError(.cancelled), fallback: .download) == nil)
    }

    @Test func noAddressPartEverAppearsInADiagnosis() {
        let errors: [Error] = [
            urlError(.timedOut), urlError(.notConnectedToInternet), urlError(.cannotFindHost),
            urlError(.secureConnectionFailed), urlError(.badServerResponse),
            NSError(domain: NSURLErrorDomain, code: -1001, userInfo: [NSURLErrorFailingURLStringErrorKey: secretURL]),
            EPGExternalDownloadError.http(403)
        ]
        let forbidden = ["nutzer", "geheimes-passwort", "GEHEIM123", "token=", "epg.example.test", "xmltv.xml", "frag", "http"]
        for error in errors {
            let diagnosis = EPGFailureDiagnosis.diagnose(error, fallback: .download)
            let text = [
                diagnosis?.logLine ?? "", diagnosis?.errorType ?? "", diagnosis.map { "\($0)" } ?? "",
                diagnosis?.word.rawValue ?? ""
            ].joined(separator: " ")
            for part in forbidden { #expect(!text.contains(part), "\(part) in \(text)") }
        }
    }

    @Test func theLogLineConsistsOfWordTypeAndNumberOnly() throws {
        let diagnosis = try #require(EPGFailureDiagnosis.diagnose(urlError(.timedOut), fallback: .download))
        #expect(diagnosis.logLine == "word=download type=URLError code=-1001")
        let bare = try #require(EPGFailureDiagnosis.diagnose(EPGExternalDownloadError.tooLarge, fallback: .download))
        #expect(bare.logLine == "word=tooLarge type=EPGExternalDownloadError code=-")
    }
}

private struct TransportProbe: Error {}
