import Testing
import Foundation
@testable import IPTVSync

/// Die Zuordnung, die einen Prozess-Tod überlebt (B-744).
///
/// **Warum das streng sein muss:** Ein falsch verstandener Text ordnete eine Playlist der falschen
/// Quelle zu — der Katalog einer Quelle würde stillschweigend aus der Playlist einer anderen
/// gefüllt. Lieber ein Auftrag, der als herrenlos gilt, als einer, dessen Ziel geraten wurde.
@Suite("PlaylistTaskMetadata")
struct PlaylistTaskMetadataTests {
    private let quelle = UUID()

    @Test("Geschriebenes wird unverändert zurückgelesen")
    func rundreise() throws {
        let original = PlaylistTaskMetadata(sourceID: quelle, playlistDigest: "abc123")

        let gelesen = try #require(PlaylistTaskMetadata.parse(original.taskDescription))

        #expect(gelesen == original)
    }

    /// Der Abdruck ist im Produktionspfad ein SHA-256-Hex — 64 Zeichen. Die Zerlegung darf daran
    /// nicht scheitern.
    @Test("Ein echter Abdruck kommt vollständig durch")
    func echterAbdruck() throws {
        let abdruck = ImportMapping.stableDigest("https://anbieter.example/playlist.m3u")
        let original = PlaylistTaskMetadata(sourceID: quelle, playlistDigest: abdruck)

        let gelesen = try #require(PlaylistTaskMetadata.parse(original.taskDescription))

        #expect(gelesen.playlistDigest == abdruck)
        #expect(gelesen.playlistDigest.count == 64)
    }

    @Test("Fehlender Text ergibt keine Zuordnung")
    func fehlenderText() {
        #expect(PlaylistTaskMetadata.parse(nil) == nil)
        #expect(PlaylistTaskMetadata.parse("") == nil)
    }

    /// Ein Auftrag ohne Trenner, mit falscher Kennung oder ohne Abdruck hat kein bestimmbares
    /// Ziel. Geraten wird nicht.
    @Test("Unvollständige oder verfälschte Beschreibungen werden abgelehnt")
    func verfaelschteBeschreibungen() {
        let gültig = PlaylistTaskMetadata(sourceID: quelle, playlistDigest: "abc").taskDescription

        for kaputt in [
            quelle.uuidString,                    // ohne Trenner und Abdruck
            "\(quelle.uuidString)|",              // leerer Abdruck
            "keine-uuid|abc",                     // keine gültige Kennung
            "|abc",                               // gar keine Kennung
            String(gültig.dropLast(gültig.count - 20)),  // abgeschnitten
            gültig.replacingOccurrences(of: "|", with: "-"),  // falscher Trenner
        ] {
            #expect(PlaylistTaskMetadata.parse(kaputt) == nil, "Beschreibung \(kaputt) wurde akzeptiert.")
        }
    }

    /// **ADR 0002 an der Auftragsbeschreibung.** Sie überlebt in Systemstrukturen, auf die die App
    /// keinen Einfluss hat — dort darf nie eine Adresse landen.
    @Test("Die Beschreibung trägt keine Adressbestandteile")
    func keineAdresseInDerBeschreibung() {
        let adresse = "http://anbieter.example/live/nutzer/geheim123/playlist.m3u"
        let text = PlaylistTaskMetadata(
            sourceID: quelle, playlistDigest: ImportMapping.stableDigest(adresse)
        ).taskDescription

        #expect(!text.contains("anbieter.example"))
        #expect(!text.contains("geheim123"))
        #expect(text.hasPrefix(quelle.uuidString))
    }
}
