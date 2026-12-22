import Foundation

// B-600: Prüfsumme und Datei-Erkennung — was eine Datei IST, getrennt von dem, was mit ihr
// geschieht. Eigene Datei, weil `EPGFeedUnpacker.swift` sonst über SwiftLints
// `file_length`-Schwelle läuft.
extension EPGFeedUnpacker {
    /// CRC-32 nach RFC 1952 (dasselbe Polynom wie zlib), inkrementell über die geschriebenen Bytes.
    ///
    /// **Warum selbst gerechnet:** Foundation bringt kein CRC-32 mit, und `zlib` als
    /// System-Bibliothek einzubinden wäre eine Paket-Änderung für zwanzig Zeilen Tabellencode. Der
    /// Wert ist gegen den Standard-Prüfwert für `"123456789"` (`0xCBF43926`) getestet.
    struct CRC32 {
        private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1 == 1) ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            return value
        }

        private var state: UInt32 = 0xFFFF_FFFF
        var value: UInt32 { state ^ 0xFFFF_FFFF }

        mutating func update(_ bytes: UnsafePointer<UInt8>, count: Int) {
            for offset in 0..<count {
                state = Self.table[Int((state ^ UInt32(bytes[offset])) & 0xFF)] ^ (state >> 8)
            }
        }

        /// Bequemere Variante für Aufrufer, die schon ein `Data` in der Hand haben (Tests, Fixtures)
        /// — spart ihnen die Zeigerarbeit und damit die Versuchung, sie mit `try!` abzukürzen.
        mutating func update(_ data: Data) {
            data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                update(base, count: raw.count)
            }
        }
    }

    /// `true`, wenn die Datei mit der gzip-Kennung beginnt. Auch von der B-599-Diagnose genutzt,
    /// die die **rohe** Ankunftsform meldet und deshalb VOR dem Entpacken läuft.
    static func isGzip(at fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 2), head.count == 2 else { return false }
        return head.first == gzipMagic.0 && head.last == gzipMagic.1
    }

    /// Darf diese Datei überhaupt XMLTV enthalten? `false` **nur** bei positivem Gegenbeweis.
    ///
    /// **Wozu das gut ist (B-600):** Der EPG-Schreibvorgang löscht die alten Sendungen zu Beginn.
    /// Ein Parse-Fehler zerstörte dadurch einen vorher vollständigen Programmführer. Diese Prüfung
    /// läuft VOR dem Löschen und fängt den empirisch häufigsten Zerstörungsfall ab — einen Feed in
    /// einem nicht unterstützten Archivformat, bei XMLTV-Anbietern real verbreitet —, solange der
    /// Bestand noch unangetastet ist. Sie ist bewusst nur die erste Verteidigungslinie; vollständig
    /// gelöst wird die Lücke durch das Staging mit atomarem Umschwenken.
    ///
    /// **Entwurfsregel, zweimal teuer gelernt:** Diese Prüfung
    /// kann ausschließlich Feeds ABLEHNEN, die vorher verarbeitet wurden. Sie kann nichts
    /// verbessern — nur Schaden verhindern oder selbst welchen anrichten. **Jeder Fehlalarm ist
    /// damit eine selbstgebaute Regression**, die einer Quelle ihren Programmführer dauerhaft nimmt.
    ///
    /// Die ersten zwei Fassungen waren Positivlisten („so muss XML aussehen") und haben genau
    /// deshalb je einen Fehlalarm produziert: zuerst UTF-16 (kannte nur die UTF-8-Signatur), dann
    /// ein festes 64-Byte-Fenster (ein Dokument mit mehr führendem Weißraum fiel durch). Das war
    /// die falsche Seite der Asymmetrie: Die Menge legitimer Schreibweisen — Kodierungen,
    /// Signaturen, Weißraum-Längen — ist **offen**, die Menge der Archiv-Signaturen dagegen
    /// **geschlossen und stabil**.
    ///
    /// Deshalb jetzt eine **Negativliste**: abgelehnt wird nur eine leere Datei oder eine bekannte
    /// Archiv-Signatur am byte-genauen Dateianfang. Alles andere gilt als unbestimmt und läuft
    /// durch. Damit sind Fenstergröße und Kodierung per Konstruktion bedeutungslos und die
    /// Fehlerklasse „Fehlalarm" ist strukturell tot.
    ///
    /// **Bewusst hingenommen:** Eine Klartext- oder HTML-Fehlerseite läuft durch und zerstört den
    /// Bestand weiterhin. HTML tat das auch schon unter der Positivliste (es beginnt mit `<`); der
    /// Zusatzverlust ist reiner Klartext-Müll, und den schließt erst das Staging.
    static func mayContainXMLTV(at fileURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return false }
        defer { try? handle.close() }
        // Die längste Signatur ist 6 Bytes; mehr braucht die Entscheidung nicht.
        guard let head = try? handle.read(upToCount: 8), !head.isEmpty else { return false }
        let bytes = Array(head)
        return !unsupportedSignatures.contains { bytes.starts(with: $0.bytes) }
    }

    /// Name der erkannten Archiv-Signatur — nur fürs Protokoll, damit im Feld erkennbar ist, WAS
    /// der Anbieter statt eines Exports geliefert hat.
    static func unsupportedSignatureName(at fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        // Bei einer leeren Datei liefert `read(upToCount:)` nil, nicht leere Daten — beides bedeutet
        // hier dasselbe.
        let bytes = Array((try? handle.read(upToCount: 8)) ?? Data())
        if bytes.isEmpty { return "leer" }
        return unsupportedSignatures.first { bytes.starts(with: $0.bytes) }?.name
    }

    /// Entpackt die Datei, wenn sie gepackt ist, und liefert die **neue** Datei zurück; ist sie
    /// nicht gepackt, `nil` (der Aufrufer arbeitet dann mit dem Original weiter).
    ///
    /// Der Aufrufer verantwortet das Löschen der zurückgegebenen Datei. Entpackt wird chunk-weise
    /// von Datei zu Datei — es entsteht kein vollständiges `Data` im Speicher.
}
