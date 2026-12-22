import Compression
import Foundation

/// Entpackt gepackte XMLTV-Feeds (B-600) und beantwortet die Frage, ob eine heruntergeladene Datei
/// überhaupt nach XMLTV aussieht.
///
/// **Warum das hier liegt und nicht im Transport:** `HTTPTransport` ist generisch; das Wissen „das
/// ist ein XMLTV-Feed, möglicherweise gepackt" ist EPG-spezifisch. Läge das Entpacken im Transport,
/// müssten alle Test-Transports es nachbilden. `IPTVParsing` scheidet aus — das Modul ist bewusst
/// I/O-frei.
///
/// **Warum es überhaupt nötig ist:** XMLTV wird häufig als `.xml.gz` ausgeliefert. `URLSession`
/// entpackt nur, wenn der Server `Content-Encoding` setzt; ein als `application/octet-stream`
/// geliefertes Archiv kommt roh an und ließ den Parser bisher am ersten Byte scheitern. Betrifft
/// M3U und Xtream gleichermaßen, weil beide durch `SourceImporter.runEPGStage` laufen.
enum EPGFeedUnpacker {
    /// gzip-Kennung (RFC 1952). Bewusst über die **Magic Bytes** statt über die Dateiendung: Der
    /// häufigste Fall ist `xmltv.php`, hat also gar keine Endung, und ein `.xml` mit gepacktem
    /// Inhalt wäre andernfalls unentdeckt.
    /// Nicht `private` (SE-0169): `isGzip(at:)` lebt in `EPGFeedUnpacker+Inspection.swift`, und
    /// Swifts `private` ist datei-scoped. Bleibt modulintern.
    static let gzipMagic: (UInt8, UInt8) = (0x1f, 0x8b)

    /// Puffergröße für das Streaming — Ein- und Ausgabepuffer. 64 KiB ist die Größenordnung, in der
    /// auch der übrige Import arbeitet; entscheidend ist nur, dass die Datei NIE vollständig im
    /// Speicher liegt (das Streaming-Versprechen der EPG-Stufe gilt weiter).
    private static let bufferSize = 64 * 1024

    /// Obergrenze für die **entpackte** Größe.
    ///
    /// Der Feed ist fremdkontrolliert: Ein kleines Archiv mit hoher Expansionsrate könnte sonst den
    /// knappen Temp-Speicher füllen und den Import beschäftigen. Gedeckelt wird bewusst **nur die
    /// Ausgabe und absolut** — die komprimierte Datei ist zu diesem Zeitpunkt längst
    /// heruntergeladen, ein Deckel dort gewinnt nichts mehr, und eine Expansionsraten-Grenze wäre
    /// neben einem absoluten Deckel redundant.
    ///
    /// 2 GiB: Große legitime XMLTV-Exporte (tausende Sender, zwei Wochen Vorlauf) liegen entpackt bei
    /// hunderten Megabyte bis knapp über einem Gigabyte. Der Wert lässt dafür Luft und stoppt eine
    /// Bombe trotzdem, bevor sie den Speicher eines Apple TV ernsthaft füllt. Reine Konstante,
    /// jederzeit anpassbar; eine Überschreitung wird protokolliert, damit ein echter Riesen-Feed im
    /// Feld erkennbar wäre.
    static let defaultOutputLimit = 2 * 1024 * 1024 * 1024

    /// Signaturen, die ein Feed **niemals** haben kann, wenn er XMLTV enthält — die Grundlage der
    /// Ablehnung in `mayContainXMLTV(at:)`. Bewusst byte-genau am Dateianfang geprüft: Archive
    /// beginnen exakt mit ihrer Kennung, es gibt keinen führenden Weißraum.
    /// Nicht `private` (SE-0169, wie `gzipMagic`) — gelesen aus `EPGFeedUnpacker+Inspection.swift`.
    static let unsupportedSignatures: [(name: String, bytes: [UInt8])] = [
        ("ZIP", [0x50, 0x4b, 0x03, 0x04]),
        ("ZIP (leer)", [0x50, 0x4b, 0x05, 0x06]),
        ("gzip", [0x1f, 0x8b]), // nach dem Entpacken: mehrfach gepackt, nicht unterstützt
        ("bzip2", [0x42, 0x5a, 0x68]),
        ("xz", [0xfd, 0x37, 0x7a, 0x58, 0x5a, 0x00]),
        ("7z", [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]),
        ("RAR", [0x52, 0x61, 0x72, 0x21])
    ]

    enum UnpackError: Error {
        /// Der gzip-Kopf ist unvollständig oder nennt ein anderes Verfahren als Deflate.
        case malformedHeader
        /// Der Deflate-Strom ist beschädigt oder bricht ab.
        case corruptArchive
        /// Quell- oder Zieldatei nicht lesbar/schreibbar.
        case unreadable
        /// Die entpackte Größe hat die Obergrenze überschritten — s. `defaultOutputLimit`.
        case outputLimitExceeded
        /// Prüfsumme oder Größenangabe des Archiv-Abschlusses passen nicht zum entpackten Inhalt.
        case checksumMismatch
    }

    /// `workingDirectory` ist injizierbar, damit Tests sich nicht gegenseitig in die Quere kommen —
    /// Swift Testing führt Fälle **parallel** aus.
    ///
    /// **Bewusst KEIN Aufräumen fremder Reste — dreimal versucht, dreimal falsch (PR #231):**
    /// Beendet das System die App mitten im Entpacken, läuft das `defer` des Aufrufers nicht und die
    /// halbfertige Datei bleibt liegen (bei einem großen Feed hunderte Megabyte). Zwei Versuche, das
    /// von hier aus zu bereinigen, haben je einen neuen Fehler eingebaut: Erst löschte der Sweep
    /// **jede** `epg-unpacked-*`-Datei und damit auch die eines überlappenden Laufs; dann sollte das
    /// Änderungsdatum „aufgegeben" von „in Arbeit" trennen — aber das Datum wächst nur **während**
    /// des Entpackens, nicht während der anschließenden Wartezeit auf den Cache-Aktor. Ein
    /// fertiger, wartender Lauf sah dadurch alt aus und konnte von einem dritten Lauf gelöscht
    /// werden; sein Import hätte danach eine nicht existierende Datei bekommen und wäre in den
    /// Aufräumpfad gelaufen, der den bestehenden Programmführer leert.
    ///
    /// Korrekt wäre nur echte **Besitzverfolgung** über den ganzen `runEPGStage`-Lauf — mehr
    /// Maschinerie, als der Nutzen trägt, und jede Zwischenlösung war schlimmer als das Problem.
    /// Deshalb ausdrücklich verzichtet: Apple leert `tmp/` von sich aus, wenn die App nicht läuft
    /// (der Zeitpunkt ist nicht zugesichert — das ist die hingenommene Grenze). Der Rest ist
    /// unsichtbar, betrifft nur einen Absturz mitten im Entpacken und kostet nichts als Platz auf
    /// Zeit. Ein Aufräumen, das laufende Arbeit zerstören kann, ist der schlechtere Tausch.
    static func unpackIfNeeded(
        at fileURL: URL,
        outputLimit: Int = defaultOutputLimit,
        workingDirectory: URL = FileManager.default.temporaryDirectory
    ) throws -> URL? {
        guard isGzip(at: fileURL) else { return nil }
        let destination = workingDirectory
            .appendingPathComponent("\(unpackedFilePrefix)\(UUID().uuidString)")
        do {
            try unpackGzip(from: fileURL, to: destination, outputLimit: outputLimit)
        } catch {
            // Der EIGENE Fehlerpfad räumt sehr wohl auf — hier ist der Besitz eindeutig.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }

    static let unpackedFilePrefix = "epg-unpacked-"

    // MARK: - gzip

    /// Streaming-gunzip mit dem System-Framework `Compression` — **keine neue Dependency.**
    ///
    /// `Compression` kennt kein gzip, sondern nur rohes Deflate (`COMPRESSION_ZLIB`). Der
    /// gzip-Rahmen wird deshalb selbst behandelt: Der Kopf wird übersprungen, der Deflate-Strom
    /// entpackt, und am Ende der Abschluss-Block gegen das Entpackte geprüft (`verifyTrailer`).
    ///
    /// **Frühere Fassungen prüften den Abschluss-Block NICHT** und begründeten das damit, eine
    /// Prüfung erfordere einen zweiten vollständigen Lesevorgang. Diese Begründung war falsch: Die
    /// Prüfsumme entsteht beim Schreiben mit. Eine gekippte Bytefolge, die den Deflate-Strom nicht
    /// strukturell zerstört, wäre sonst stillschweigend als gültiger Programmführer übernommen
    /// worden.
    /// Mehrteilige (aneinandergehängte) Archive sind bewusst nicht unterstützt; sie kommen bei
    /// XMLTV-Exporten nicht vor, und ein zweiter Teil würde schlicht ignoriert.
    private static func unpackGzip(from source: URL, to destination: URL, outputLimit: Int) throws {
        guard let input = try? FileHandle(forReadingFrom: source) else { throw UnpackError.unreadable }
        defer { try? input.close() }
        try input.seek(toOffset: try gzipPayloadOffset(in: input))

        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else {
            throw UnpackError.unreadable
        }
        defer { try? output.close() }

        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            == COMPRESSION_STATUS_OK else { throw UnpackError.corruptArchive }
        defer { compression_stream_destroy(streamPointer) }

        let sourceBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { sourceBuffer.deallocate() }
        let destinationBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { destinationBuffer.deallocate() }

        streamPointer.pointee.src_ptr = UnsafePointer(sourceBuffer)
        streamPointer.pointee.src_size = 0
        streamPointer.pointee.dst_ptr = destinationBuffer
        streamPointer.pointee.dst_size = bufferSize

        try runDecodeLoop(
            streamPointer: streamPointer, input: input, output: output,
            buffers: Buffers(source: sourceBuffer, destination: destinationBuffer),
            outputLimit: outputLimit
        )
    }

    /// Die beiden Arbeitspuffer als Paar — hält die Signatur der Schleife schlank.
    private struct Buffers {
        let source: UnsafeMutablePointer<UInt8>
        let destination: UnsafeMutablePointer<UInt8>
    }

    /// Die eigentliche Entpack-Schleife — als eigene Funktion, damit `unpackGzip` bei der Einrichtung
    /// von Handles, Strom und Puffern bleibt und beide Teile für sich lesbar sind.
    private static func runDecodeLoop(
        streamPointer: UnsafeMutablePointer<compression_stream>,
        input: FileHandle,
        output: FileHandle,
        buffers: Buffers,
        outputLimit: Int
    ) throws {
        let sourceBuffer = buffers.source
        let destinationBuffer = buffers.destination
        var flags: Int32 = 0
        var written = 0
        var checksum = CRC32()
        while true {
            // Abbruch je Häppchen. Hier ist das **sicher und richtig**,
            // weil diese Phase ausschließlich eine temporäre Datei besitzt und den Cache noch nicht
            // angefasst hat: Der Aufrufer räumt sie weg, der bestehende Programmführer bleibt
            // unberührt. Ohne die Prüfung liefe ein abgebrochener Import bis zum Ende des Stroms
            // oder bis zum 2-GiB-Deckel weiter — die Oberfläche ist längst zu, ein erneuter Versuch
            // wartet hinter diesem Lauf, und der Platzbedarf wächst weiter.
            //
            // **Abgrenzung, die wichtig ist:** In der anschließenden SCHREIB-Stufe wäre eine solche
            // Prüfung gerade falsch — dort sind die alten Sendungen bereits gelöscht, ein Abbruch
            // hinterließe einen halben Programmführer. Genau darum geht es in B-612/B-613.
            try Task.checkCancellation()

            // Nachschieben, sobald der Eingabepuffer leer ist. Eine leere Lesung bedeutet
            // Dateiende → dem Entpacker mit FINALIZE mitteilen, dass nichts mehr nachkommt.
            if streamPointer.pointee.src_size == 0, flags == 0 {
                if let chunk = (try? input.read(upToCount: bufferSize)) ?? nil, !chunk.isEmpty {
                    chunk.copyBytes(to: sourceBuffer, count: chunk.count)
                    streamPointer.pointee.src_ptr = UnsafePointer(sourceBuffer)
                    streamPointer.pointee.src_size = chunk.count
                } else {
                    flags = Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                }
            }

            let status = compression_stream_process(streamPointer, flags)

            // Erzeugte Bytes wegschreiben und den Ausgabepuffer wieder freigeben.
            let produced = bufferSize - streamPointer.pointee.dst_size
            if produced > 0 {
                // Der Deckel sitzt AM SCHREIBEN, nicht am Auslöser — nur hier ist die entpackte
                // Größe überhaupt bekannt, und nur hier entsteht der Schaden.
                written += produced
                guard written <= outputLimit else { throw UnpackError.outputLimitExceeded }
                // Prüfsumme im Vorbeigehen mitrechnen — kein zusätzlicher Lesevorgang.
                checksum.update(destinationBuffer, count: produced)
                try output.write(contentsOf: Data(bytes: destinationBuffer, count: produced))
                streamPointer.pointee.dst_ptr = destinationBuffer
                streamPointer.pointee.dst_size = bufferSize
            }

            switch status {
            case COMPRESSION_STATUS_OK: continue
            case COMPRESSION_STATUS_END:
                try verifyTrailer(in: input, checksum: checksum.value, uncompressedSize: written)
                return
            default: throw UnpackError.corruptArchive
            }
        }
    }

    /// Prüft den Abschluss-Block des Archivs: vier Byte CRC-32, vier Byte entpackte Größe, beide
    /// Little Endian (RFC 1952).
    ///
    /// **Warum das nötig ist:** Eine gekippte Bytefolge, die den
    /// Deflate-Strom nicht strukturell zerstört, liefert stillschweigend verfälschten Inhalt — im
    /// schlimmen Fall wohlgeformtes XML mit falschen Sendungstiteln oder -zeiten. Ohne diese Prüfung
    /// hätte der Import damit einen guten Programmführer durch einen stillschweigend falschen
    /// ersetzt.
    ///
    /// **Korrektur einer früheren Fehlbegründung:** Ich hatte das als bewusste Grenze dokumentiert
    /// und behauptet, eine Prüfung erfordere einen zweiten vollständigen Lesevorgang. Das ist falsch
    /// — die Prüfsumme entsteht beim Schreiben mit, es kostet nichts als diese acht Bytes.
    ///
    /// Die Größe wird modulo 2³² verglichen, so wie das Format sie ablegt. Bei einem mehrteiligen
    /// Archiv (ausdrücklich nicht unterstützt) gehört dieser Abschluss zum LETZTEN Teil und passt
    /// nicht — ein solches Archiv wird damit abgelehnt statt halb übernommen. Das ist gewollt.
    private static func verifyTrailer(in handle: FileHandle, checksum: UInt32, uncompressedSize: Int) throws {
        let end = try handle.seekToEnd()
        guard end >= 8 else { throw UnpackError.checksumMismatch }
        try handle.seek(toOffset: end - 8)
        guard let trailer = try handle.read(upToCount: 8), trailer.count == 8 else {
            throw UnpackError.checksumMismatch
        }
        let bytes = Array(trailer)
        let expectedChecksum = littleEndianUInt32(bytes, at: 0)
        let expectedSize = littleEndianUInt32(bytes, at: 4)
        guard expectedChecksum == checksum,
              expectedSize == UInt32(truncatingIfNeeded: uncompressedSize) else {
            throw UnpackError.checksumMismatch
        }
    }

    private static func littleEndianUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    /// Länge des gzip-Kopfes (RFC 1952) — der Lesezeiger steht danach auf dem Deflate-Strom.
    ///
    /// Fester Teil: 10 Bytes (Kennung, Verfahren, Flags, Zeitstempel, Extra-Flags, System). Danach
    /// je nach Flags optional ein Zusatzfeld, ein Dateiname, ein Kommentar und eine Kopf-Prüfsumme.
    private static func gzipPayloadOffset(in handle: FileHandle) throws -> UInt64 {
        try handle.seek(toOffset: 0)
        guard let fixed = try handle.read(upToCount: 10), fixed.count == 10 else {
            throw UnpackError.malformedHeader
        }
        let bytes = Array(fixed)
        guard bytes[0] == gzipMagic.0, bytes[1] == gzipMagic.1 else { throw UnpackError.malformedHeader }
        guard bytes[2] == 8 else { throw UnpackError.malformedHeader } // 8 = Deflate, alles andere unbekannt
        let flags = bytes[3]
        var offset: UInt64 = 10

        if flags & 0x04 != 0 { // FEXTRA: zwei Längen-Bytes, dann so viele Nutzbytes
            try handle.seek(toOffset: offset)
            guard let lengthBytes = try handle.read(upToCount: 2), lengthBytes.count == 2 else {
                throw UnpackError.malformedHeader
            }
            let length = UInt64(lengthBytes[0]) | (UInt64(lengthBytes[1]) << 8) // Little Endian
            offset += 2 + length
        }
        if flags & 0x08 != 0 { offset = try skipZeroTerminated(in: handle, from: offset) } // FNAME
        if flags & 0x10 != 0 { offset = try skipZeroTerminated(in: handle, from: offset) } // FCOMMENT
        if flags & 0x02 != 0 { offset += 2 } // FHCRC
        return offset
    }

    /// Obergrenze für ein optionales Kopffeld (Dateiname, Kommentar).
    ///
    /// RFC 1952 nennt keine Grenze, aber ein Dateiname oder Kommentar jenseits einiger Kilobyte ist
    /// Unsinn. **Warum es eine Grenze braucht:** Setzt ein fremdkontrolliertes Archiv das Flag für
    /// eines dieser Felder, lässt aber die abschließende Null weg, suchte die erste Fassung die
    /// **gesamte** Datei in 256-Byte-Schritten durch — bei einem Feed von hunderten Megabyte
    /// Millionen Lesevorgänge, bevor überhaupt ein Fehler gemeldet wurde. Eine Abbruchprüfung hätte
    /// das nur erträglicher gemacht; die Grenze beseitigt es.
    private static let maximumOptionalHeaderField = 4 * 1024

    /// Überspringt eine mit einer Null abgeschlossene Zeichenkette und liefert den Versatz dahinter.
    /// Bricht nach `maximumOptionalHeaderField` Bytes mit `malformedHeader` ab — damit sind es
    /// höchstens 16 Lesevorgänge statt beliebig vieler.
    private static func skipZeroTerminated(in handle: FileHandle, from offset: UInt64) throws -> UInt64 {
        var cursor = offset
        var scanned = 0
        try handle.seek(toOffset: cursor)
        while scanned < maximumOptionalHeaderField {
            guard let chunk = try handle.read(upToCount: 256), !chunk.isEmpty else {
                throw UnpackError.malformedHeader
            }
            if let index = chunk.firstIndex(of: 0) {
                return cursor + UInt64(chunk.distance(from: chunk.startIndex, to: index)) + 1
            }
            cursor += UInt64(chunk.count)
            scanned += chunk.count
        }
        // Keine Null innerhalb der Grenze → der Kopf ist kaputt, nicht bloß lang.
        throw UnpackError.malformedHeader
    }
}
