import Foundation
import Testing
@testable import IPTVKeyVending

/// **Gemeinsamer Testvektor mit der Dienstseite**.
///
/// Beide Seiten binden den Nachweis an denselben Abdruck der Challenge. Ob sie
/// dabei die ZEICHEN oder die dekodierten BYTES hashen, ist die eigentliche
/// Vereinbarung — und sie ist verwechselbar, weil die Challenge eine gültige
/// base64url-Zeichenkette ist.
///
/// Am 2026-08-30 liefen die beiden Seiten genau hier auseinander: Die App hashte
/// die Zeichenkette, der Dienst die dekodierten Bytes. **Jede** echte
/// Bescheinigung wurde abgelehnt, während 2977 App-Tests und 58 Dienst-Tests
/// grün waren — beide Seiten rechneten für sich korrekt, nur über Verschiedenes.
///
/// Dieser Test und sein Gegenstück auf der Dienstseite prüfen denselben festen
/// Wert. Läuft eine Seite bei einem künftigen Umbau weg, fällt sie hier auf und
/// nicht erst auf einem echten Gerät.
@Suite struct MetadataKeyVendorHashTests {
    private static let challenge = "dGVzdC1jaGFsbGVuZ2UtMDEyMzQ1Njc4OS1hYmNkZWZnaGk"
    private static let erwartetUTF8 = "ff88ffff3d5f6c7f5cfb415e5d3e880d8376856324034995b83f05ab0db4e5ca"
    /// Derselbe Wert über die dekodierten Bytes — was er NICHT sein darf.
    private static let falschBytes = "59d06f47ee58a97b31114b83d3cc351d472b0b1ee648024f58ece151686b02c6"

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    @Test func hashesTheChallengeStringAndNotItsDecodedBytes() {
        let digest = hex(MetadataKeyVendor.hash(Self.challenge))

        #expect(digest == Self.erwartetUTF8)
        #expect(digest != Self.falschBytes, "die beiden Lesarten sind wirklich verschieden")
    }

    @Test func aDifferentChallengeYieldsADifferentDigest() {
        #expect(MetadataKeyVendor.hash(Self.challenge) != MetadataKeyVendor.hash(Self.challenge + "x"))
    }
}
