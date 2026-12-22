import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Beurteilung der Systemantwort (B-624-Neuentwurf, PR 3).
///
/// Diese Suite trägt die gesamte prüfbare Last des URLSession-Adapters: Das App-Target hat kein
/// Test-Target, also ist alles Entscheidbare hierher gezogen. Was dort bleibt, ist reines
/// Übersetzen von Rückrufen.
@Suite struct DownloadTransferAssessmentTests {

    // MARK: - Was keine Datei ist

    @Test func aManifestAnswerIsRejectedAsUnsupportedFormat() {
        // Drei Wege, auf denen sich ein Inhaltsverzeichnis zu erkennen gibt — jeder für sich muss
        // reichen. Der dritte ist der teuer gelernte: Endpunkte wie `play.php` tragen eine Endung,
        // die nichts sagt, und liefern die Playlist unter `Content-Disposition` aus.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: "application/vnd.apple.mpegurl",
            finalURL: nil, suggestedFilename: nil
        ) == .reject(.unsupportedFormat))

        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/stream.m3u8"), suggestedFilename: nil
        ) == .reject(.unsupportedFormat))

        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/play.php"),
            suggestedFilename: "stream.m3u8"
        ) == .reject(.unsupportedFormat))
    }

    @Test func anErrorPageWithStatus200IsRejectedAsNotMedia() {
        // Der abgelaufene Token: Status 200, aber eine HTML-Seite. Ohne diese Prüfung stünde die
        // Zeile als „Verfügbar offline", und die Wiedergabe scheiterte ohne Netz zwangsläufig.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: "text/html; charset=UTF-8",
            finalURL: URL(string: "https://host.invalid/error"), suggestedFilename: nil
        ) == .reject(.notMedia))
    }

    @Test func aNonSuccessStatusRejectsRegardlessOfContent() {
        // Der Status kommt zuerst: Eine Fehlerantwort ist keine Datei, egal was in ihr steht.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 403, mimeType: "video/mp4",
            finalURL: URL(string: "https://host.invalid/film.mp4"), suggestedFilename: "film.mp4"
        ) == .reject(.transferFailed))
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 500, mimeType: nil, finalURL: nil, suggestedFilename: nil
        ) == .reject(.transferFailed))
    }

    // MARK: - Was eine Datei ist

    @Test func anUntypedBinaryStreamIsAccepted() {
        // Der häufigste echte Fall. Eine Positivliste erlaubter Medientypen würde genau ihn
        // abweisen — deshalb ist die Prüfung eine Negativliste.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: "application/octet-stream",
            finalURL: URL(string: "https://host.invalid/movie"), suggestedFilename: nil
        ) == .accept(containerExtension: nil))

        #expect(DownloadTransferAssessment.verdict(
            statusCode: nil, mimeType: nil, finalURL: nil, suggestedFilename: nil
        ) == .accept(containerExtension: nil))
    }

    @Test func theExtensionPrefersTheSuggestedFilename() {
        // Die Absicht des Anbieters schlägt die Adresse: `play.php` sagt nichts über den Inhalt.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/play.php"),
            suggestedFilename: "Der Film.mkv"
        ) == .accept(containerExtension: "mkv"))

        // Ohne vorgeschlagenen Namen zählt die Zieladresse.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/film.mp4"), suggestedFilename: nil
        ) == .accept(containerExtension: "mp4"))
    }

    @Test func onlyKnownContainerSuffixesBecomeTheExtension() {
        // **Der teuerste Fund dieses PRs**: Ohne Allowlist ist jeder Text hinter dem
        // letzten Punkt eine „Endung". `URLResponse.suggestedFilename` schützt nicht davor — fehlt
        // ein echter `Content-Disposition`-Name, bildet das System ihn aus der Adresse.
        //
        // Der Helper-Endpunkt: Der Film läge als `.php` und die Wiedergabe liefe ins Leere.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/play.php"), suggestedFilename: "play.php"
        ) == .accept(containerExtension: nil))

        // **Der Sicherheitsfall:** Der Teil hinter dem Punkt ist ein Zugangstoken. Er darf nicht
        // in einen dauerhaften Dateinamen wandern (ADR 0002).
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/session.abc123def456secret"),
            suggestedFilename: nil
        ) == .accept(containerExtension: nil))

        // Gegenprobe: Ein echtes Container-Kürzel kommt weiterhin durch — auch in Großschreibung.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: nil,
            finalURL: URL(string: "https://host.invalid/film.MKV"), suggestedFilename: nil
        ) == .accept(containerExtension: "mkv"))
    }

    @Test func theAllowlistIsSharedWithTheImportPath() {
        // Zwei getrennte Listen wären der eigentliche Fehler: Sie driften unbemerkt auseinander,
        // und genau dieses Auseinanderdriften war die Ursache — der Import-Pfad hatte die
        // Sicherung seit PR #208, der Download-Pfad nicht.
        #expect(MediaContainerExtension.known("mp4") == "mp4")
        #expect(MediaContainerExtension.known("PHP") == nil)
        #expect(MediaContainerExtension.known("") == nil)
        #expect(MediaContainerExtension.known(nil) == nil)
        #expect(ImportMapping.routingExtension(of: "https://host.invalid/film.mp4") == "mp4")
        #expect(ImportMapping.routingExtension(of: "https://host.invalid/session.tokenwert") == nil)
    }

    @Test func anEmptyMimeTypeWithMediaExtensionIsAccepted() {
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: "",
            finalURL: URL(string: "https://host.invalid/film.avi"), suggestedFilename: nil
        ) == .accept(containerExtension: "avi"))
    }

    @Test func xmlWithoutManifestHintsStaysRepeatable() {
        // Abgrenzung zur Verzeichnis-Semantik: XML wird abgelehnt, aber als `notMedia` — also
        // wiederholbar. Ein echtes DASH scheitert beim nächsten Versuch erneut, eine Fehlerseite
        // kann verschwinden. `unsupportedFormat` wäre die endgültigere und damit falsche Aussage.
        #expect(DownloadTransferAssessment.verdict(
            statusCode: 200, mimeType: "application/xml",
            finalURL: URL(string: "https://host.invalid/endpoint"), suggestedFilename: nil
        ) == .reject(.notMedia))
    }

    // MARK: - Der Fehlerpfad, erschöpfend

    @Test func everyMappedURLErrorCodeBecomesItsReason() {
        let expected: [(URLError.Code, DownloadFailureReason)] = [
            (.notConnectedToInternet, .networkUnavailable),
            (.networkConnectionLost, .networkUnavailable),
            (.cannotFindHost, .networkUnavailable),
            (.cannotConnectToHost, .networkUnavailable),
            // B-700: nachgetragen mit der geteilten Liste — derselbe Sachverhalt wie
            // `.cannotFindHost`, vorher in beiden Listen unbegründet abwesend.
            (.dnsLookupFailed, .networkUnavailable),
            (.dataNotAllowed, .networkUnavailable),
            (.internationalRoamingOff, .networkUnavailable),
            (.timedOut, .timedOut),
            (.cancelled, .transferInterrupted),
            (.cannotCreateFile, .storageUnavailable),
            (.cannotWriteToFile, .storageUnavailable)
        ]
        for (code, reason) in expected {
            #expect(DownloadTransferAssessment.failureReason(for: URLError(code)) == reason)
        }
    }

    @Test func anUnmappedURLErrorFallsBackToTransferFailed() {
        #expect(DownloadTransferAssessment.failureReason(for: URLError(.badServerResponse))
                == .transferFailed)
    }

    @Test func aForeignErrorTypeBecomesTransferFailed() {
        struct Foreign: Error {}
        #expect(DownloadTransferAssessment.failureReason(for: Foreign()) == .transferFailed)
    }

    @Test func theFailureReasonNeverReadsTheFailingURL() {
        // ADR 0002 als Test statt als Zusage: Der Fehler bringt die vollständige Adresse samt
        // Zugangsdaten in seinem `userInfo` mit. Das Ergebnis ist ein geschlossener Enum-Fall —
        // es gibt keinen Weg, auf dem die Adresse ihn verlassen könnte.
        let leaking = URLError(.timedOut, userInfo: [
            NSURLErrorFailingURLErrorKey: URL(string: "https://host.invalid/x?password=geheim")!
        ])
        let reason = DownloadTransferAssessment.failureReason(for: leaking)
        #expect(reason == .timedOut)
        #expect(!reason.rawValue.contains("geheim"))
    }
}
