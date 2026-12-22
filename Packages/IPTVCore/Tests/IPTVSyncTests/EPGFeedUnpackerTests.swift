import Testing
import Foundation
@testable import IPTVSync

/// B-600: Der Entpacker für gepackte XMLTV-Feeds und die Plausibilitätsprüfung, die verhindert,
/// dass offensichtlicher Müll einen vollständigen Programmführer löscht.
@Suite struct EPGFeedUnpackerTests {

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

    // MARK: - Erkennung

    @Test func gzipIsDetectedByMagicBytesNotByFileExtension() throws {
        // Ohne Endung — das ist der Regelfall (`xmltv.php`).
        let packed = try write(try gzipped(sampleXML))
        defer { try? FileManager.default.removeItem(at: packed) }
        #expect(EPGFeedUnpacker.isGzip(at: packed))

        let plain = try write(sampleXML)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(!EPGFeedUnpacker.isGzip(at: plain))
    }

    @Test func emptyFileIsNotMistakenForGzip() throws {
        let empty = try write(Data())
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(!EPGFeedUnpacker.isGzip(at: empty))
    }

    // MARK: - Entpacken

    @Test func unpackingRestoresTheOriginalPayload() throws {
        let packed = try write(try gzipped(sampleXML))
        defer { try? FileManager.default.removeItem(at: packed) }

        let unpacked = try #require(try EPGFeedUnpacker.unpackIfNeeded(at: packed))
        defer { try? FileManager.default.removeItem(at: unpacked) }

        #expect(try Data(contentsOf: unpacked) == sampleXML)
    }

    /// Der Kopf trägt optionale Felder. Ein Entpacker, der stur 10 Bytes überspringt, läuft hier in
    /// die Irre — deshalb ein eigener Test je Flag-Kombination.
    @Test func unpackingHandlesOptionalHeaderFields() throws {
        for (name, comment) in [("guide.xml", nil), (nil, "erzeugt von einem Panel"), ("g.xml", "beides")]
            as [(String?, String?)] {
            let packed = try write(try gzipped(sampleXML, fileName: name, comment: comment))
            defer { try? FileManager.default.removeItem(at: packed) }

            let unpacked = try #require(try EPGFeedUnpacker.unpackIfNeeded(at: packed))
            defer { try? FileManager.default.removeItem(at: unpacked) }

            #expect(try Data(contentsOf: unpacked) == sampleXML, "FNAME=\(name ?? "-") FCOMMENT=\(comment ?? "-")")
        }
    }

    /// Große Feeds sind der eigentliche Anwendungsfall — der Strom muss über viele Puffergrenzen
    /// hinweg tragen, nicht nur über eine.
    @Test func unpackingSpansManyBufferBoundaries() throws {
        let body = String(repeating: "<programme channel=\"a\"><title>X</title></programme>", count: 40_000)
        let payload = Data("<tv>\(body)</tv>".utf8)
        #expect(payload.count > 1_000_000) // deutlich mehr als der 64-KiB-Puffer

        let packed = try write(try gzipped(payload))
        defer { try? FileManager.default.removeItem(at: packed) }

        let unpacked = try #require(try EPGFeedUnpacker.unpackIfNeeded(at: packed))
        defer { try? FileManager.default.removeItem(at: unpacked) }

        #expect(try Data(contentsOf: unpacked) == payload)
    }

    @Test func unpackedFileIsNilForPlainXML() throws {
        let plain = try write(sampleXML)
        defer { try? FileManager.default.removeItem(at: plain) }
        #expect(try EPGFeedUnpacker.unpackIfNeeded(at: plain) == nil)
    }

    // MARK: - Fehlerfälle

    /// Ein abgeschnittener Strom ist der Fehlerfall, der in der Praxis vorkommt: Die Verbindung
    /// bricht mitten im Download ab, der Kopf ist längst da, das Archiv aber unvollständig.
    @Test func truncatedArchiveThrowsInsteadOfProducingGarbage() throws {
        var archive = try gzipped(sampleXML)
        archive.removeLast(12) // Prüfsummen-Block plus ein Stück Deflate-Strom
        let packed = try write(archive)
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: (any Error).self) { try EPGFeedUnpacker.unpackIfNeeded(at: packed) }
    }

    /// **Umkehrung einer früher als „bewusste Grenze" dokumentierten Lücke.**
    /// Eine gekippte Bytefolge, die den Deflate-Strom nicht strukturell zerstört, wurde vorher
    /// stillschweigend übernommen: im schlimmen Fall wohlgeformtes XML mit falschen Sendungszeiten,
    /// das einen guten Programmführer ersetzt. Die frühere Begründung („eine Prüfung bräuchte einen
    /// zweiten Lesevorgang") war falsch — die Prüfsumme entsteht beim Schreiben mit.
    @Test func silentByteCorruptionIsDetectedByTheTrailer() throws {
        var archive = try gzipped(sampleXML)
        archive[archive.count - 12] ^= 0xff // im Deflate-Strom, strukturell unkritisch
        let packed = try write(archive)
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: (any Error).self) { try EPGFeedUnpacker.unpackIfNeeded(at: packed) }
    }

    /// Ein manipulierter Abschluss-Block fällt ebenfalls auf — sonst wäre die Prüfung wirkungslos,
    /// sobald jemand Inhalt UND Prüfsumme verändert.
    @Test func tamperedTrailerIsRejected() throws {
        var archive = try gzipped(sampleXML)
        archive[archive.count - 8] ^= 0xff // erstes Byte der Prüfsumme
        let packed = try write(archive)
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: EPGFeedUnpacker.UnpackError.checksumMismatch) {
            try EPGFeedUnpacker.unpackIfNeeded(at: packed)
        }
    }

    /// Eine falsche Größenangabe im Abschluss-Block ist der zweite Teil derselben Zusage.
    @Test func mismatchedUncompressedSizeIsRejected() throws {
        var archive = try gzipped(sampleXML)
        archive[archive.count - 4] ^= 0xff // erstes Byte der Größenangabe
        let packed = try write(archive)
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: EPGFeedUnpacker.UnpackError.checksumMismatch) {
            try EPGFeedUnpacker.unpackIfNeeded(at: packed)
        }
    }

    /// Standard-Prüfwert für CRC-32: `"123456789"` ergibt `0xCBF43926`. Ohne diesen Test wäre die
    /// selbstgeschriebene Tabelle nur „plausibel", und eine falsche Prüfsumme würde ausgerechnet
    /// gültige Feeds abweisen — also genau die Fehlerklasse, die dieser PR schon zweimal hatte.
    @Test func crc32MatchesTheStandardCheckValue() {
        var checksum = EPGFeedUnpacker.CRC32()
        checksum.update(Data("123456789".utf8))
        #expect(checksum.value == 0xCBF4_3926)
    }

    /// Und stückweise gefüttert muss dasselbe herauskommen — sonst wäre die inkrementelle Rechnung
    /// im Entpacker (Häppchen für Häppchen) nicht dieselbe wie die Referenz.
    @Test func crc32IsIdenticalWhenFedInChunks() {
        var whole = EPGFeedUnpacker.CRC32()
        whole.update(Data("123456789".utf8))

        var chunked = EPGFeedUnpacker.CRC32()
        chunked.update(Data("1234".utf8))
        chunked.update(Data("5678".utf8))
        chunked.update(Data("9".utf8))

        #expect(chunked.value == whole.value)
    }

    @Test func headerWithUnknownCompressionMethodIsRejected() throws {
        var archive = try gzipped(sampleXML)
        archive[2] = 0x07 // 8 = Deflate; alles andere kennt das Format nicht
        let packed = try write(archive)
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: (any Error).self) { try EPGFeedUnpacker.unpackIfNeeded(at: packed) }
    }

    /// Setzt ein Archiv das Dateinamen-Flag, lässt aber die abschließende Null
    /// weg, suchte die erste Fassung die **gesamte** Datei durch — bei einem großen Feed Millionen
    /// Lesevorgänge, bevor überhaupt ein Fehler kam. Jetzt greift eine Obergrenze.
    @Test func unterminatedHeaderFieldIsRejectedQuickly() throws {
        // Flag für den Dateinamen gesetzt, danach nur Nicht-Null-Bytes bis zum Dateiende.
        var archive = Data([0x1f, 0x8b, 0x08, 0x08])
        archive.append(contentsOf: [0, 0, 0, 0, 0, 0x03]) // MTIME, XFL, OS
        archive.append(Data(repeating: 0x41, count: 512 * 1024)) // 512 KB "A", keine Null
        let packed = try write(archive)
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: EPGFeedUnpacker.UnpackError.malformedHeader) {
            try EPGFeedUnpacker.unpackIfNeeded(at: packed)
        }
    }

    @Test func truncatedHeaderIsRejected() throws {
        let packed = try write(Data([0x1f, 0x8b, 0x08]))
        defer { try? FileManager.default.removeItem(at: packed) }

        #expect(throws: (any Error).self) { try EPGFeedUnpacker.unpackIfNeeded(at: packed) }
    }
}
