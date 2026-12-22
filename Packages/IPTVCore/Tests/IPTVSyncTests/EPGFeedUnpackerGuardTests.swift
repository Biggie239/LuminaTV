import Testing
import Foundation
@testable import IPTVSync

/// B-600: Die Schutzmassnahmen des Entpackers — Groessendeckel, Abbruch, Umgang mit fremden
/// Dateien und die Plausibilitaetspruefung. Eigene Suite, damit `EPGFeedUnpackerTests` unter
/// SwiftLints `type_body_length`-Schwelle bleibt; die Hilfsmittel sind bewusst dupliziert, weil
/// beide Suiten sonst ueber eine gemeinsame Basis aneinander gekoppelt waeren.
@Suite struct EPGFeedUnpackerGuardTests {

    // MARK: - Hilfsmittel

    /// Baut ein gültiges gzip-Archiv (RFC 1952) um einen Rohdeflate-Strom.
    ///
    /// `NSData.compressed(using: .zlib)` liefert **rohes Deflate** — genau das, was zwischen
    /// gzip-Kopf und Prüfsummen-Block steht. Der Kopf wird hier von Hand gesetzt, damit die Tests
    /// auch die optionalen Flags abdecken, an denen ein zu naiver Entpacker scheitern würde.
    private func gzipped(_ payload: Data, fileName: String? = nil, comment: String? = nil) throws -> Data {
        let deflated = try (payload as NSData).compressed(using: .zlib) as Data
        var flags: UInt8 = 0
        if fileName != nil { flags |= 0x08 } // FNAME
        if comment != nil { flags |= 0x10 } // FCOMMENT
        var archive = Data([0x1f, 0x8b, 0x08, flags])
        archive.append(contentsOf: [0, 0, 0, 0]) // MTIME
        archive.append(0) // XFL
        archive.append(0x03) // OS = Unix
        if let fileName { archive.append(contentsOf: Array(fileName.utf8)); archive.append(0) }
        if let comment { archive.append(contentsOf: Array(comment.utf8)); archive.append(0) }
        archive.append(deflated)
        // Echte Prüfsumme und Größe — der Entpacker prüft den Abschluss-Block,
        // eine Attrappe würde jedes Fixture ungültig machen.
        var checksum = EPGFeedUnpacker.CRC32()
        checksum.update(payload)
        var crc = checksum.value.littleEndian
        withUnsafeBytes(of: &crc) { archive.append(contentsOf: $0) }
        var size = UInt32(truncatingIfNeeded: payload.count).littleEndian
        withUnsafeBytes(of: &size) { archive.append(contentsOf: $0) }
        return archive
    }

    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-unpacker-test-\(UUID().uuidString)")
        try data.write(to: url)
        return url
    }

    /// Eigenes Arbeitsverzeichnis je Test. Swift Testing führt Fälle **parallel** aus; ein
    /// gemeinsames Verzeichnis plus Aufräum-Sweep wäre eine eingebaute Flackerquelle — genau der
    /// Fall, den die Produktionsseite schon einmal hatte.
    private func makeWorkingDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-unpacker-work-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var sampleXML: Data {
        Data("""
        <tv><programme start="20260701120000 +0200" channel="a"><title>Tagesschau</title></programme></tv>
        """.utf8)
    }

    // MARK: - Deckel auf die entpackte Größe

    /// Der Feed ist fremdkontrolliert. Ein kleines Archiv mit hoher
    /// Expansionsrate darf den Temp-Speicher nicht füllen. Der Deckel ist injizierbar, damit der
    /// Test ihn ohne ein Zwei-Gigabyte-Fixture prüfen kann.
    @Test func outputLimitAbortsHighlyExpansiveArchives() throws {
        // 2 MB Nullbytes komprimieren auf wenige Kilobyte — genau die Form, gegen die der Deckel steht.
        let bomb = Data(repeating: 0, count: 2 * 1024 * 1024)
        let packed = try write(try gzipped(bomb))
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: EPGFeedUnpacker.UnpackError.outputLimitExceeded) {
            try EPGFeedUnpacker.unpackIfNeeded(at: packed, outputLimit: 64 * 1024)
        }
    }

    @Test func outputWithinLimitIsUnpackedNormally() throws {
        let packed = try write(try gzipped(sampleXML))
        defer { try? FileManager.default.removeItem(at: packed) }

        let unpacked = try #require(try EPGFeedUnpacker.unpackIfNeeded(at: packed, outputLimit: 1024 * 1024))
        defer { try? FileManager.default.removeItem(at: unpacked) }
        #expect(try Data(contentsOf: unpacked) == sampleXML)
    }

    /// Bricht der Lauf am Deckel ab, darf keine halbe Datei zurückbleiben. Prüft im **eigenen**
    /// Arbeitsverzeichnis, damit die Aussage nicht von parallel laufenden Tests abhängt.
    @Test func abortedUnpackingLeavesNoFileBehind() throws {
        let workingDirectory = try makeWorkingDirectory()
        defer { try? FileManager.default.removeItem(at: workingDirectory) }
        let bomb = Data(repeating: 0, count: 2 * 1024 * 1024)
        let packed = try write(try gzipped(bomb))
        defer { try? FileManager.default.removeItem(at: packed) }

        _ = try? EPGFeedUnpacker.unpackIfNeeded(
            at: packed, outputLimit: 64 * 1024, workingDirectory: workingDirectory
        )

        let leftovers = try FileManager.default.contentsOfDirectory(
            at: workingDirectory, includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix(EPGFeedUnpacker.unpackedFilePrefix) }
        #expect(leftovers.isEmpty)
    }

    // MARK: - Abbruch

    /// Ein abgebrochener Import darf nicht bis zum Ende des Stroms oder bis
    /// zum Deckel weiterlaufen. Hier ist der Abbruch sicher, weil nur eine temporäre Datei im Spiel
    /// ist — anders als in der anschließenden Schreib-Stufe, wo er einen halben Programmführer
    /// hinterließe.
    ///
    /// **Bewusst ohne Zeitspiel:** Aufgaben, die einer bereits abgebrochenen Gruppe hinzugefügt
    /// werden, gelten unmittelbar nach dem Anlegen als abgebrochen — das ist zugesichertes
    /// Verhalten. Ein Test, der stattdessen mitten in den Lauf hinein abbricht, wäre zeitabhängig
    /// und damit genau die Art flackernder Prüfung, die hier schon einmal teuer war.
    @Test func unpackingHonoursCancellation() async throws {
        let workingDirectory = try makeWorkingDirectory()
        defer { try? FileManager.default.removeItem(at: workingDirectory) }
        // Groß genug, dass die Schleife ohne Abbruch mehrere Häppchen bräuchte.
        let packed = try write(try gzipped(Data(repeating: 0, count: 4 * 1024 * 1024)))
        defer { try? FileManager.default.removeItem(at: packed) }

        await withTaskGroup(of: Void.self) { group in
            group.cancelAll()
            group.addTask {
                #expect(throws: CancellationError.self) {
                    try EPGFeedUnpacker.unpackIfNeeded(at: packed, workingDirectory: workingDirectory)
                }
            }
            await group.waitForAll()
        }

        // Und die abgebrochene Teil-Datei bleibt nicht liegen — der eigene Fehlerpfad räumt sie weg.
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: workingDirectory, includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix(EPGFeedUnpacker.unpackedFilePrefix) }
        #expect(leftovers.isEmpty)
    }

    // MARK: - Fremde Dateien

    /// Die Zusage, die nach drei Fehlversuchen übrig bleibt (PR #231): Der Entpacker fasst
    /// **ausschließlich seine eigene** Datei an. Zwei Versuche, fremde Reste mit aufzuräumen, haben
    /// je einen neuen Fehler eingebaut — erst wurde die Datei eines überlappenden Laufs gelöscht,
    /// dann sah ein fertiger, auf den Cache wartender Lauf durch sein unverändertes Änderungsdatum
    /// „aufgegeben" aus. Dieser Test hält fest, dass jetzt nichts Fremdes mehr angefasst wird; das
    /// Aufräumen von Resten überlässt die App dem System.
    @Test func unpackingNeverTouchesFilesItDoesNotOwn() throws {
        let workingDirectory = try makeWorkingDirectory()
        defer { try? FileManager.default.removeItem(at: workingDirectory) }

        // Eine Datei eines überlappenden Laufs — und ein alter Rest, den frühere Fassungen gelöscht
        // hätten. Beide müssen den Lauf überleben.
        let concurrent = workingDirectory.appendingPathComponent("\(EPGFeedUnpacker.unpackedFilePrefix)parallel")
        try Data("gehoert einem anderen Lauf".utf8).write(to: concurrent)
        let oldLeftover = workingDirectory.appendingPathComponent("\(EPGFeedUnpacker.unpackedFilePrefix)alt")
        try Data("Rest nach einem Absturz".utf8).write(to: oldLeftover)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-24 * 3_600)], ofItemAtPath: oldLeftover.path
        )

        let packed = try write(try gzipped(sampleXML))
        defer { try? FileManager.default.removeItem(at: packed) }
        let unpacked = try #require(
            try EPGFeedUnpacker.unpackIfNeeded(at: packed, workingDirectory: workingDirectory)
        )
        defer { try? FileManager.default.removeItem(at: unpacked) }

        #expect(FileManager.default.fileExists(atPath: concurrent.path), "Datei eines parallelen Laufs bleibt")
        #expect(FileManager.default.fileExists(atPath: oldLeftover.path), "alter Rest wird nicht angefasst")
        #expect(try Data(contentsOf: unpacked) == sampleXML)
    }

    // MARK: - Plausibilitätsprüfung (Negativliste)

    /// Die Kern-Zusage der Umkehrung auf eine Negativliste: **Unbestimmtes läuft durch.** Jede der
    /// hier gelisteten Formen wurde von einer der beiden früheren Positivlisten-Fassungen abgelehnt
    /// oder wäre es beinahe geworden — jeder dieser Fehlalarme hätte einer Quelle dauerhaft ihren
    /// Programmführer genommen.
    @Test func anythingNotProvablyAnArchivePassesThrough() throws {
        let xml = "<tv><programme channel=\"a\"><title>T</title></programme></tv>"
        let littleEndian = try #require(xml.data(using: .utf16LittleEndian))
        let bigEndian = try #require(xml.data(using: .utf16BigEndian))
        let variants: [(String, Data)] = [
            ("schlichtes XML", Data(xml.utf8)),
            ("UTF-8 mit Markierung und Weißraum", Data([0xef, 0xbb, 0xbf]) + Data("\n\t  \(xml)".utf8)),
            ("UTF-16LE mit Markierung", Data([0xff, 0xfe]) + littleEndian),
            ("UTF-16BE mit Markierung", Data([0xfe, 0xff]) + bigEndian),
            ("UTF-16LE ohne Markierung", littleEndian),
            ("UTF-16BE ohne Markierung", bigEndian),
            // Der zweite gemeldete Fehlalarm: mehr führender Weißraum als jedes feste Fenster.
            ("200 Bytes Weißraum vor <tv>", Data(String(repeating: " ", count: 200).utf8) + Data(xml.utf8)),
            // Und die bewusst hingenommene Grenze: Müll ohne Archiv-Signatur läuft durch.
            ("Klartext-Fehlerseite", Data("Fehler 403: Zugriff verweigert".utf8)),
            ("HTML-Fehlerseite", Data("<html><body>Access denied</body></html>".utf8))
        ]
        for (label, payload) in variants {
            let url = try write(payload)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(EPGFeedUnpacker.mayContainXMLTV(at: url), "\(label)")
        }
    }

    /// Was die Prüfung tatsächlich abfängt — der empirisch häufigste Zerstörungsfall: Der Anbieter
    /// liefert ein Archivformat, das wir nicht auspacken, statt eines Exports.
    @Test func knownArchiveSignaturesAreRejected() throws {
        let archives: [(String, Data)] = [
            ("ZIP", Data([0x50, 0x4b, 0x03, 0x04]) + Data(repeating: 0, count: 8)),
            ("ZIP leer", Data([0x50, 0x4b, 0x05, 0x06]) + Data(repeating: 0, count: 8)),
            ("bzip2", Data("BZh9".utf8) + Data(repeating: 0, count: 8)),
            ("xz", Data([0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00]) + Data(repeating: 0, count: 8)),
            ("7z", Data([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) + Data(repeating: 0, count: 8)),
            ("RAR", Data("Rar!".utf8) + Data(repeating: 0, count: 8)),
            ("doppelt gepackt", Data([0x1f, 0x8b, 0x08, 0x00]) + Data(repeating: 0, count: 8)),
            ("leer", Data())
        ]
        for (label, payload) in archives {
            let url = try write(payload)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(!EPGFeedUnpacker.mayContainXMLTV(at: url), "\(label)")
            #expect(EPGFeedUnpacker.unsupportedSignatureName(at: url) != nil, "\(label) — Name fürs Protokoll")
        }
    }
}
