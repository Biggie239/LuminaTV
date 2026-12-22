import CryptoKit
import Foundation

/// Der Verweis auf ein lokales Bühnenbild — B-868 PR 1.
///
/// **Die Bühnen-Datei trägt künftig keine Adresse mehr, nur diesen Namen.** Er ist der SHA-256
/// (hex, klein) der Quelladresse — eine Einwegfunktion: Aus dem Namen lässt sich weder Host
/// noch Pfad noch ein Token zurückgewinnen, und gleiche Adressen teilen sich eine Datei.
///
/// **Strukturelle Garantie statt Heuristik:** Der Typ akzeptiert genau 64 Zeichen aus
/// `[0-9a-f]`. Ein Schrägstrich, ein Punkt oder ein `..` sind darin nicht darstellbar, ein
/// Ausbruch aus dem Bildverzeichnis ist damit ausgeschlossen. Alle Felder sind `let`, und auch
/// das Dekodieren läuft durch den prüfenden Initializer (Muster `TopShelfDeepLink`).
public struct TopShelfImageFile: Sendable, Hashable {
    /// Unterordner im geteilten Bereich, relativ zur Container-Wurzel.
    public static let directoryName = "Library/Caches/TopShelfImages"
    /// Längste Kante des abgelegten Bildes. Vorschlag; endgültig am Fernseher zu beurteilen.
    public static let maxPixelSize = 1200
    public static let compressionQuality = 0.8
    /// SHA-256 in Hex.
    static let nameLength = 64

    public let name: String

    /// `nil`, wenn `name` nicht genau 64 Zeichen `[0-9a-f]` ist.
    public init?(name: String) {
        guard Self.isValid(name) else { return nil }
        self.name = name
    }

    /// Dateiname im Bildverzeichnis.
    public var fileName: String { "\(name).jpg" }

    /// Der Name zu einer Quelladresse: SHA-256 über die vollständige Adresse, hex, klein.
    public static func name(for remoteURL: URL) -> String {
        SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Bewusst über Bytes statt `Character`: Unicode-Ziffern oder zusammengesetzte Zeichen
    /// zählen nicht als Hex.
    private static func isValid(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard bytes.count == nameLength else { return false }
        return bytes.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

extension TopShelfImageFile: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let file = TopShelfImageFile(name: name) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Kein gültiger Bilddatei-Name."
            )
        }
        self = file
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}
