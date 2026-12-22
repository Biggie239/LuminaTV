import Foundation

/// **Vorprüfung eines externen Feeds auf übergroße CDATA-Abschnitte** (B-905).
///
/// `XMLParser` (libxml2) übergibt einen CDATA-Abschnitt als **einen** `Data`-Block — ein Abschnitt von
/// mehreren hundert Megabyte läge damit vollständig im Speicher, bevor der Textdeckel der App greift.
/// Ein eigener Parser wäre die große Lösung; diese Vorprüfung ist die kleine: Sie liest die Datei in
/// festen Stücken, misst jeden CDATA-Abschnitt und meldet, ob einer die Grenze überschreitet. Dann
/// wird der Feed abgelehnt (`tooLarge`), bevor der Parser ihn sieht. Bestanden heißt: Kein Block, den
/// der Parser übergibt, ist größer als `limit`.
///
/// Erkannt werden die Zustände, in denen `<![CDATA[` kein Abschnitt ist: Kommentare (`<!-- … -->`)
/// und Verarbeitungsanweisungen (`<? … ?>`). In Attributwerten ist `<` in XML verboten. Eine falsche
/// Erkennung kann nur zu einer Ablehnung führen, nie dazu, dass ein großer Abschnitt durchrutscht —
/// außer in kaputtem XML, das der Parser danach ohnehin als `notXMLTV` verwirft.
///
/// Speicher: ein Stück (`chunkSize`) und eine Handvoll Zustandswerte. Nur für externe Quellen.
enum EPGFeedCDATAScan {
    private enum State { case text, comment, instruction, cdata, doctype }

    /// Zustand innerhalb der Dokumenttyp-Deklaration.
    private struct DTDContext {
        var quote: UInt8?
        var depth = 0
        var inComment = false
        var inInstruction = false
    }

    /// Das Ergebnis der Vorprüfung eines externen Feeds.
    enum Verdict: Equatable {
        case passes
        /// Ein CDATA-Abschnitt wäre nach UTF-8 größer als der Deckel → `tooLarge`.
        case sectionTooLarge
        /// UTF-16/UTF-32 oder eine andere nicht ASCII-kompatible bzw. unbekannte Kodierung → `notXMLTV`.
        case unsupportedEncoding
    }

    /// Die Kodierung, soweit der Rohbyte-Deckel von ihr abhängt.
    enum Encoding: Equatable {
        /// ASCII-kompatibel; ein Rohbyte wird nach UTF-8 zu höchstens `factor` Bytes.
        case asciiCompatible(factor: Int)
        case unsupported
    }

    /// **Der Eingang für externe Feeds:** Kodierung prüfen, dann jeden CDATA-Abschnitt gegen den
    /// Deckel messen — in Rohbytes `limit / factor`, damit auch die UTF-8-Ausgabe, die `XMLParser`
    /// übergibt, höchstens `limit` Bytes hat (ISO-8859-x und windows-125x: ein Byte wird zu
    /// höchstens drei).
    static func check(_ url: URL, limit: Int, chunkSize: Int = 64 * 1024) throws -> Verdict {
        guard case .asciiCompatible(let factor) = try encoding(of: url) else { return .unsupportedEncoding }
        return try hasSectionLongerThan(limit / factor, in: url, chunkSize: chunkSize) ? .sectionTooLarge : .passes
    }

    static func encoding(of url: URL) throws -> Encoding {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return encoding(ofHead: try handle.read(upToCount: 1_024) ?? Data())
    }

    /// Erkennt die Kodierung am Dateianfang: Byte-Order-Mark, Nullbyte-Muster und `encoding=` in der
    /// XML-Deklaration. Ohne Deklaration gilt UTF-8 (XML-Vorgabe).
    static func encoding(ofHead head: Data) -> Encoding {
        let bytes = [UInt8](head)
        if bytes.starts(with: [0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE])
            || bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) { return .unsupported }
        let body = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? Array(bytes.dropFirst(3)) : bytes
        if body.prefix(4).contains(0) { return .unsupported }
        // Latin-1 dekodiert jedes Byte; die Deklaration selbst ist ASCII.
        guard body.starts(with: Array("<?xml".utf8)),
              let head = String(bytes: body, encoding: .isoLatin1),
              let end = head.range(of: "?>") else { return .asciiCompatible(factor: 1) }
        let declaration = head[..<end.lowerBound].lowercased()
        guard let name = declaredEncodingName(in: declaration) else { return .asciiCompatible(factor: 1) }
        if ["utf-8", "utf8", "us-ascii", "ascii"].contains(name) { return .asciiCompatible(factor: 1) }
        if name.hasPrefix("iso-8859-") || name.hasPrefix("windows-125") { return .asciiCompatible(factor: 3) }
        return .unsupported
    }

    /// Der Wert von `encoding="…"` bzw. `encoding='…'` in einer (kleingeschriebenen) Deklaration.
    private static func declaredEncodingName(in declaration: String) -> String? {
        guard let key = declaration.range(of: "encoding") else { return nil }
        let rest = declaration[key.upperBound...].drop { $0 == " " || $0 == "=" || $0 == "\t" }
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        let value = rest.dropFirst().prefix { $0 != quote }
        return value.trimmingCharacters(in: .whitespaces)
    }

    /// `true`, wenn ein CDATA-Abschnitt mehr als `limit` Inhaltsbytes hat. Wirft bei Lesefehlern und
    /// bei Abbruch der Task (`CancellationError`).
    static func hasSectionLongerThan(_ limit: Int, in url: URL, chunkSize: Int = 64 * 1024) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var scanner = Scanner(limit: limit)
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            for byte in chunk where scanner.feed(byte) { return true }
        }
        return false
    }

    /// Der Zustandsautomat, Byte für Byte; die letzten acht Bytes liegen in `recent`, das neunte davor
    /// in `older` — so überstehen die Erkennungsmuster jede Stückgrenze.
    struct Scanner {
        let limit: Int
        private var state = State.text
        private var recent: UInt64 = 0
        private var older: UInt8 = 0
        private var sectionBytes = 0
        /// Innerhalb von `<!DOCTYPE … >`: offenes Anführungszeichen, Tiefe der
        /// internen Teilmenge `[ … ]`, Kommentar bzw. Anweisung darin. Werte in Anführungszeichen —
        /// etwa ein Entity-Wert mit wörtlichem `<![CDATA[` — sind kein Abschnitt.
        private var dtd = DTDContext()

        init(limit: Int) { self.limit = limit }

        private static let commentOpen: UInt64 = 0x3C21_2D2D      // <!--
        private static let commentClose: UInt64 = 0x2D2D3E        // -->
        private static let cdataOpenTail: UInt64 = 0x215B_4344_4154_415B // ![CDATA[ (davor '<')
        private static let cdataClose: UInt64 = 0x5D5D3E          // ]]>
        private static let instructionOpen: UInt64 = 0x3C3F       // <?
        private static let instructionClose: UInt64 = 0x3F3E      // ?>
        private static let doctypeOpenTail: UInt64 = 0x2144_4F43_5459_5045 // !DOCTYPE (davor '<')

        /// Nimmt ein Byte auf; `true`, sobald ein Abschnitt die Grenze überschreitet.
        mutating func feed(_ byte: UInt8) -> Bool {
            older = UInt8(truncatingIfNeeded: recent >> 56)
            recent = (recent << 8) | UInt64(byte)
            switch state {
            case .text:
                if let next = openedState() { enter(next) }
            case .comment:
                if recent & 0xFF_FFFF == Self.commentClose { enter(.text) }
            case .instruction:
                if recent & 0xFFFF == Self.instructionClose { enter(.text) }
            case .doctype:
                feedDoctype(byte)
            case .cdata:
                if recent & 0xFF_FFFF == Self.cdataClose {
                    enter(.text)
                } else {
                    sectionBytes += 1
                    // Die zwei `]` eines späteren `]]>` sind mitgezählt; zwei Bytes Spielraum.
                    if sectionBytes > limit + 2 { return true }
                }
            }
            return false
        }

        /// Beginnt mit dem eben gelesenen Byte ein Abschnitt, ein Kommentar oder eine Anweisung?
        private func openedState() -> State? {
            if recent == Self.cdataOpenTail, older == 0x3C { return .cdata }
            if recent == Self.doctypeOpenTail, older == 0x3C { return .doctype }
            if recent & 0xFFFF_FFFF == Self.commentOpen { return .comment }
            if recent & 0xFFFF == Self.instructionOpen { return .instruction }
            return nil
        }

        /// Die Dokumenttyp-Deklaration endet am ersten `>` außerhalb von Anführungszeichen, Kommentaren,
        /// Anweisungen und der internen Teilmenge. Darin beginnt nie ein CDATA-Abschnitt.
        private mutating func feedDoctype(_ byte: UInt8) {
            guard !consumedByDTDContext(byte) else { return }
            switch byte {
            case 0x22, 0x27: dtd.quote = byte           // " '
            case 0x5B: dtd.depth += 1                   // [
            case 0x5D: dtd.depth = max(0, dtd.depth - 1) // ]
            case 0x3E where dtd.depth == 0: enter(.text) // >
            default: break
            }
        }

        /// Kommentar, Anweisung oder Wert in Anführungszeichen innerhalb der DTD: Das Byte gehört dazu
        /// (oder beendet bzw. beginnt ihn) und hat keine Struktur-Bedeutung.
        private mutating func consumedByDTDContext(_ byte: UInt8) -> Bool {
            if dtd.inComment {
                if recent & 0xFF_FFFF == Self.commentClose { dtd.inComment = false }
                return true
            }
            if dtd.inInstruction {
                if recent & 0xFFFF == Self.instructionClose { dtd.inInstruction = false }
                return true
            }
            if let quote = dtd.quote {
                if byte == quote { dtd.quote = nil }
                return true
            }
            if recent & 0xFFFF_FFFF == Self.commentOpen { dtd.inComment = true; return true }
            if recent & 0xFFFF == Self.instructionOpen { dtd.inInstruction = true; return true }
            return false
        }

        private mutating func enter(_ next: State) {
            state = next
            dtd = DTDContext()
            sectionBytes = 0
            recent = 0
            older = 0
        }
    }
}
