import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Frage hinter jedem Fall: Kann das, was angekommen ist, überhaupt eine Mediendatei sein?
/// (B-624)
@Suite struct DownloadPayloadCheckTests {

    @Test func aPlainMediaResponseIsAccepted() {
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "video/mp4",
            finalURL: URL(string: "https://anbieter.example/movie/12345.mp4"),
            suggestedFilename: "film.mp4"
        ) == nil)
    }

    @Test func anUntypedBinaryStreamIsAccepted() {
        // Der häufigste echte Fall: Anbieter liefern Filme ohne aussagekräftigen Typ aus. Eine
        // Positivliste erlaubter Medientypen würde genau hier gültige Downloads abweisen.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/octet-stream",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == nil)
        #expect(DownloadPayloadCheck.rejection(
            mimeType: nil, finalURL: nil, suggestedFilename: nil
        ) == nil)
    }

    @Test func anEndpointWithoutExtensionIsCaughtByItsContentType() {
        // Die angefragte Adresse trägt keine Endung, die Vorabprüfung
        // startet deshalb einen Datei-Transfer — erst die Antwort verrät die Playlist.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/vnd.apple.mpegurl",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == .manifest)
    }

    @Test func aContentTypeWithParametersStillCounts() {
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/x-mpegURL; charset=UTF-8",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == .manifest)
    }

    @Test func aRedirectToAPlaylistIsCaughtByTheTargetAddress() {
        // Der Anbieter antwortet mit einem nichtssagenden Typ, hat aber auf eine Playlist
        // umgeleitet: Nur die ZIELadresse zeigt das.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/octet-stream",
            finalURL: URL(string: "https://cdn.example/hls/12345/index.m3u8"),
            suggestedFilename: nil
        ) == .manifest)
    }

    @Test func aDASHManifestIsCaughtAsWell() {
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/dash+xml",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == .manifest)
    }

    @Test func aScriptEndpointDoesNotHideTheSuggestedFilename() {
        // `play.php` TRÄGT eine Endung — nur eine nichtssagende. Sie darf den
        // einzigen echten Hinweis nicht verdecken; beide Angaben zählen, nicht die erstbeste.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/octet-stream",
            finalURL: URL(string: "https://anbieter.example/play.php?id=12345"),
            suggestedFilename: "stream.m3u8"
        ) == .manifest)
    }

    @Test func theSuggestedFilenameIsTheLastResort() {
        #expect(DownloadPayloadCheck.rejection(
            mimeType: nil,
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: "12345.m3u8"
        ) == .manifest)
    }

    @Test func anErrorPageWithStatus200IsNoMedia() {
        // Abgelaufenes Token, Anbieter antwortet mit 200 und einer
        // HTML-Seite. Ohne diese Prüfung stünde die Zeile als „Verfügbar offline".
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "text/html; charset=iso-8859-1",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == .notMedia)
    }

    @Test func aGenericXMLBodyIsNoMedia() {
        // DASH wird gelegentlich als `application/xml` ausgeliefert. Bei einem
        // endungslosen Endpunkt verrät weder Adresse noch Dateiname etwas — ohne diesen Eintrag
        // rutschte die Antwort als Medium durch.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/xml",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == .notMedia)
    }

    @Test func aJSONErrorBodyIsNoMediaEither() {
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "application/json",
            finalURL: URL(string: "https://anbieter.example/movie/12345"),
            suggestedFilename: nil
        ) == .notMedia)
    }

    @Test func aManifestOutranksTheNonMediaVerdict() {
        // Beides trifft zu — gemeldet wird das Verzeichnis, weil es die genauere Auskunft ist
        // und zu einem anderen Fehlercode führt als eine Fehlerseite.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "text/plain",
            finalURL: URL(string: "https://cdn.example/hls/12345/index.m3u8"),
            suggestedFilename: nil
        ) == .manifest)
    }

    @Test func aMediaFileWhosePathMentionsHLSIsAccepted() {
        // `/hls/` im Pfad ist im Transferdienst ein Hinweis auf den HLS-Weg, aber kein Beleg,
        // dass die ANTWORT ein Verzeichnis war — hier zählt allein, was ankam.
        #expect(DownloadPayloadCheck.rejection(
            mimeType: "video/mp2t",
            finalURL: URL(string: "https://cdn.example/hls/12345/segment-1.ts"),
            suggestedFilename: nil
        ) == nil)
    }
}
