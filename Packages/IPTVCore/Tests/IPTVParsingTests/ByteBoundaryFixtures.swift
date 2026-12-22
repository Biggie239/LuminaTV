import Foundation
import Testing

/// Synthetische Mehrbyte-Bausteine für die Bytegrenze (B-904). Jeder Baustein ist
/// **ein** sichtbares Zeichen (`count == 1`) mit der angegebenen UTF-8-Bytezahl.
enum ByteBoundaryFixtures {
    struct Unit: Sendable, CustomTestStringConvertible {
        let name: String
        let text: String
        let bytes: Int
        var testDescription: String { name }
    }

    static let units: [Unit] = [
        Unit(name: "ASCII (1 Byte)", text: "a", bytes: 1),
        Unit(name: "é (2 Bytes)", text: "\u{00E9}", bytes: 2),
        Unit(name: "e + kombinierender Akut (3 Bytes, 1 Zeichen)", text: "e\u{0301}", bytes: 3),
        Unit(name: "Familien-Emoji (18 Bytes, 1 Zeichen)", text: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", bytes: 18)
    ]
}
