import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Klassifikation des Datei-Kopfes (B-624-Neuentwurf).
///
/// Zweite von drei Linien: Davor prüft `DownloadPayloadCheck` die Antwort-Kopfzeilen, dahinter
/// scheitert die Wiedergabe an allem, was kein Medium ist. Diese Suite hat einen eigenen Schnitt,
/// weil sie mehr Fälle gesammelt hat als die Ablage selbst.
@Suite struct DownloadPayloadClassificationTests {

    private func makeStore() throws -> (DownloadFileStore, URL) {
        let root = try makeTemporaryDirectory()
        return (DownloadFileStore(root: root), root)
    }

    private func makeTempFile(_ contents: Data, in root: URL) throws -> URL {
        let url = root.appending(path: "incoming-\(UUID().uuidString)")
        try contents.write(to: url)
        return url
    }

    private func name(_ attemptID: UUID) -> String {
        DownloadFileName(attemptID: attemptID, containerExtension: "mp4").value
    }

    // MARK: - Prüfung vor der Freigabe

    @Test func aPlaylistIsRejectedAsUnsupportedFormat() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        let playlist = Data("#EXTM3U\n#EXTINF:-1,Film\nhttp://host/segment.ts\n".utf8)
        try store.stage(from: try makeTempFile(playlist, in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .unsupportedFormat)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func anErrorPageIsRejectedAsNotMedia() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        let page = Data("<!DOCTYPE html><html><body>Token expired</body></html>".utf8)
        try store.stage(from: try makeTempFile(page, in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .notMedia)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func aPlaylistWithAByteOrderMarkIsStillRecognised() throws {
        // Eine BOM ist kein Leerraum: Sie überlebt das Trimmen und schob früher jede Prüfung ins
        // Leere. Gerade M3U-Dateien werden häufig mit BOM ausgeliefert.
        let (store, root) = try makeStore()
        let attempt = UUID()
        let playlist = Data([0xEF, 0xBB, 0xBF]) + Data("#EXTM3U\n#EXTINF:-1,Film\n".utf8)
        try store.stage(from: try makeTempFile(playlist, in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .unsupportedFormat)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func anErrorPageWithAByteOrderMarkIsStillRecognised() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        let page = Data([0xEF, 0xBB, 0xBF]) + Data("<!DOCTYPE html><html>Fehler</html>".utf8)
        try store.stage(from: try makeTempFile(page, in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .notMedia)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func anyMarkupIsRefusedWhateverItsFirstElementIs() {
        // Die Gattung entscheidet, nicht die Einzelform: Kein Medien-Container beginnt mit einem
        // spitzen Klammerauf. Ohne diese Verallgemeinerung wäre jede weitere Wurzel — Kommentar,
        // Verarbeitungsanweisung, unbekanntes Element — eine eigene Lücke.
        for markup in ["<!-- erzeugt am Montag --><html>Fehler</html>",
                       "<?php echo 'Fehler'; ?>",
                       "<error><code>401</code></error>",
                       "<!DOCTYPE html><html></html>",
                       "<!-- unabgeschlossener Kommentar <html>"] {
            #expect(DownloadPolicy.rejectsPrefix(Data(markup.utf8)) == .notMedia)
        }
    }

    @Test func onlyARealManifestIsCalledAnUnsupportedFormat() {
        // Der Unterschied ist für den Nutzer bedeutsam: „Format nicht unterstützt" ist endgültig,
        // alles andere lädt sich beim nächsten Versuch vielleicht doch herunter.
        for manifest in [
            "<?xml version=\"1.0\"?><MPD profiles=\"urn:mpeg:dash:profile\"></MPD>",
            "<!-- erzeugt von einem Werkzeug -->\n<?xml version=\"1.0\"?><MPD></MPD>",
            "<!-- eins --><!-- zwei --><MPD></MPD>",
            "<?xml version=\"1.0\"?><?xml-stylesheet href=\"x\"?><MPD></MPD>",
            // Namensraum-Präfix: Es zählt der lokale Name.
            "<?xml version=\"1.0\"?><dash:MPD xmlns:dash=\"urn:mpeg:dash\"></dash:MPD>"
        ] {
            #expect(DownloadPolicy.rejectsPrefix(Data(manifest.utf8)) == .unsupportedFormat)
        }
    }

    @Test func anythingThatMerelyResemblesAManifestStaysRetryable() {
        // Ein Name ist kein Teilstring: Sonst wäre jede Fehlermeldung, die MPD erwähnt oder ein
        // ähnlich heißendes Element trägt, ein endgültig nicht unterstütztes Format — und der
        // Nutzer bekäme „versuch es gar nicht erst wieder" für einen vorübergehenden Fehler.
        for document in [
            "<?xml version=\"1.0\"?><mpd-code>401</mpd-code>",
            "<?xml version=\"1.0\"?><mpdata>x</mpdata>",
            "<?xml version=\"1.0\"?><error>MPD nicht verfügbar</error>",
            "<!-- MPD folgt --><error>Token expired</error>",
            // Abgeschnitten: Der Name könnte weitergehen, also bleibt es beim wiederholbaren Fehler.
            "<?xml version=\"1.0\"?><mpd",
            "<!-- unabgeschlossen <MPD>"
        ] {
            #expect(DownloadPolicy.rejectsPrefix(Data(document.utf8)) == .notMedia)
        }
    }

    @Test func binaryContainersRemainUntouched() {
        // Die Gegenprobe zur Verallgemeinerung: Was wie ein Medium anfängt, wird nicht abgewiesen.
        let mp4 = Data([0x00, 0x00, 0x00, 0x20]) + Data("ftypisom".utf8)
        let matroska = Data([0x1A, 0x45, 0xDF, 0xA3, 0x01, 0x00, 0x00, 0x00])
        let transportStream = Data([0x47, 0x40, 0x00, 0x10, 0x00, 0x00, 0xB0, 0x0D])
        let riff = Data("RIFF".utf8) + Data([0x24, 0x00, 0x00, 0x00]) + Data("AVI ".utf8)

        for container in [mp4, matroska, transportStream, riff] {
            #expect(DownloadPolicy.rejectsPrefix(container) == nil)
        }
    }

    @Test func aTextPayloadIsRecognisedBehindHundredsOfBytesOfWhitespace() throws {
        // Server-Vorlagen schieben Fehlerseiten gern Leerzeilen voran. Wäre der gelesene
        // Ausschnitt kürzer als dieser Vorspann, bliebe nach dem Trimmen nichts übrig — und
        // genau das hieße „ist wohl ein Medium".
        let (store, root) = try makeStore()
        let attempt = UUID()
        let padded = Data(String(repeating: "\n", count: 300).utf8)
            + Data("<!DOCTYPE html><html>Token expired</html>".utf8)
        try store.stage(from: try makeTempFile(padded, in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .notMedia)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func aPaddedPlaylistIsRecognisedInBothWidths() throws {
        let padding = String(repeating: " ", count: 200)
        let narrow = Data("\(padding)#EXTM3U\n#EXTINF:-1,Film".utf8)
        let wide = Data([0xFF, 0xFE])
            + (try #require("\(padding)#EXTM3U\n#EXTINF:-1,Film".data(using: .utf16LittleEndian)))

        #expect(DownloadPolicy.rejectsPrefix(narrow) == .unsupportedFormat)
        #expect(DownloadPolicy.rejectsPrefix(wide) == .unsupportedFormat)
    }

    @Test func theReadWindowMatchesWhatTheClassificationLooksAt() throws {
        // Eine Quelle für beide: Läse die Ablage weniger, als die Prüfung auswertet, wäre der
        // Vorspann-Fall trotz allem wieder offen.
        let (store, root) = try makeStore()
        let attempt = UUID()
        let padded = Data(String(repeating: "\n", count: DownloadPolicy.headByteLimit - 20).utf8)
            + Data("<html>Fehler</html>".utf8)
        try store.stage(from: try makeTempFile(padded, in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .notMedia)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func aWideTextPayloadIsRecognisedInBothByteOrders() throws {
        // Zwei-Byte-Text trägt seine Reihenfolge in der Marke. Ohne sie auszuwerten läge zwischen
        // jedem Buchstaben ein Nullbyte, und keine Kennung spräche an.
        let littleEndian = Data([0xFF, 0xFE])
            + (try #require("<!DOCTYPE html><html>Fehler".data(using: .utf16LittleEndian)))
        let bigEndian = Data([0xFE, 0xFF])
            + (try #require("#EXTM3U\n#EXTINF:-1,Film".data(using: .utf16BigEndian)))

        #expect(DownloadPolicy.rejectsPrefix(littleEndian.prefix(64)) == .notMedia)
        #expect(DownloadPolicy.rejectsPrefix(bigEndian.prefix(64)) == .unsupportedFormat)
    }

    @Test func aVeryWideTextPayloadIsNotMistakenForANarrowerOne() throws {
        // Die Vier-Byte-Marke beginnt mit derselben Folge wie die Zwei-Byte-Marke. Wird die
        // kürzere zuerst geprüft, liest man Vier-Byte-Text als Zwei-Byte-Text — und der ist
        // wieder voller Nullbytes, womit keine Kennung anspricht.
        let littleEndian = Data([0xFF, 0xFE, 0x00, 0x00])
            + (try #require("<html>Fehler</html>".data(using: .utf32LittleEndian)))
        let bigEndian = Data([0x00, 0x00, 0xFE, 0xFF])
            + (try #require("#EXTM3U\n#EXTINF:-1,Film".data(using: .utf32BigEndian)))

        #expect(DownloadPolicy.rejectsPrefix(littleEndian) == .notMedia)
        #expect(DownloadPolicy.rejectsPrefix(bigEndian) == .unsupportedFormat)
    }

    @Test func aWideTextPayloadIsRecognisedEvenWhenTheHeadEndsMidCharacter() throws {
        // Derselbe Schnitt wie bei Ein-Byte-Text: Der Kopf endet an willkürlicher Stelle. Ein
        // Scheitern hieße auch hier „ist wohl ein Medium".
        let page = Data([0xFF, 0xFE])
            + (try #require("<html>\("😀" as String)\(String(repeating: "x", count: 40))"
                .data(using: .utf16LittleEndian)))

        // 15 Bytes: eine ungerade Anzahl, das letzte Zeichen ist halbiert.
        #expect(DownloadPolicy.rejectsPrefix(page.prefix(15)) == .notMedia)
        // 16 Bytes: gerade — aber mitten in einem Ersatzzeichenpaar, woran die Umwandlung
        // scheitert, bis der Rest weit genug gekürzt ist.
        #expect(DownloadPolicy.rejectsPrefix(page.prefix(16)) == .notMedia)
    }

    @Test func aTextPayloadIsRecognisedEvenWhenTheHeadCutsACharacterInHalf() {
        // Die gelesenen 64 Bytes enden an einer willkürlichen Stelle. Scheiterte die Umwandlung
        // daran, hieße das Ergebnis „ist wohl ein Medium" — bei einer Fehlerseite genau verkehrt.
        let page = Data("<!doctype html>\(String(repeating: "ä", count: 40))".utf8)
        let head = page.prefix(64)
        // Die letzte Umlaut-Sequenz ist zerschnitten.
        #expect(String(bytes: head, encoding: .utf8) == nil)

        #expect(DownloadPolicy.rejectsPrefix(Data(head)) == .notMedia)
    }
}
