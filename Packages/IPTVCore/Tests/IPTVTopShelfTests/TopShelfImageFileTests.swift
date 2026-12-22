import Foundation
import Testing
@testable import IPTVTopShelf

/// B-868 PR 1: Token-Grammatik, Namensbildung und Pfadbau des Bühnenbildes.
@Suite struct TopShelfImageFileTests {
    private let gueltig = String(repeating: "ab12", count: 16)

    @Test("64 Hex-Zeichen in Kleinschreibung sind gültig")
    func acceptsLowercaseHex() {
        let file = TopShelfImageFile(name: gueltig)
        #expect(file?.name == gueltig)
        #expect(file?.fileName == "\(gueltig).jpg")
    }

    @Test("Alles außerhalb des Alphabets wird abgelehnt", arguments: [
        String(repeating: "AB12", count: 16),
        String(repeating: "a", count: 63),
        String(repeating: "a", count: 65),
        "",
        "../" + String(repeating: "a", count: 61),
        "/" + String(repeating: "a", count: 63),
        String(repeating: "a", count: 60) + ".jpg",
        String(repeating: "a", count: 63) + "ä",
        String(repeating: "a", count: 63) + "g",
        String(repeating: "a", count: 63) + " ",
        String(repeating: "a", count: 63) + "\n",
        String(repeating: "٣", count: 64)
    ])
    func rejectsInvalidNames(name: String) {
        #expect(TopShelfImageFile(name: name) == nil)
    }

    @Test("Der Name zur Adresse ist deterministisch und selbst ein gültiger Token")
    func nameIsDeterministic() {
        let url = URL(string: "http://anbieter.example:8080/cover.jpg?token=geheim")!
        let erster = TopShelfImageFile.name(for: url)
        #expect(erster == TopShelfImageFile.name(for: url))
        #expect(TopShelfImageFile(name: erster) != nil)
        // Einwegfunktion: nichts von der Adresse steht im Namen.
        #expect(!erster.contains("geheim"))
        #expect(!erster.contains("anbieter"))
    }

    @Test("Der SHA-256 stimmt mit dem bekannten Wert überein")
    func nameMatchesKnownDigest() {
        // SHA-256("https://example.test/a.png") gegengerechnet mit `shasum -a 256`.
        let url = URL(string: "https://example.test/a.png")!
        #expect(TopShelfImageFile.name(for: url) == "e96adf8d2380587cbd94ba76100abacb96378cc3dd6732886fc961a51269581f")
    }

    @Test("Zwei Adressen ergeben zwei Namen")
    func differentURLsDifferentNames() {
        let a = TopShelfImageFile.name(for: URL(string: "https://example.test/a.png")!)
        let b = TopShelfImageFile.name(for: URL(string: "https://example.test/b.png")!)
        #expect(a != b)
    }

    @Test("Der Pfad endet exakt auf /Library/Caches/TopShelfImages/<name>.jpg")
    func pathEnding() throws {
        let file = try #require(TopShelfImageFile(name: gueltig))
        let container = URL(filePath: "/tmp/gruppe", directoryHint: .isDirectory)
        let url = TopShelfStage.imageURL(inContainer: container, file: file)
        #expect(url.path(percentEncoded: false).hasSuffix("/Library/Caches/TopShelfImages/\(gueltig).jpg"))
        // Verzeichnis-URLs tragen einen abschließenden Schrägstrich; verglichen werden die Bestandteile.
        #expect(
            TopShelfStage.imageDirectoryURL(inContainer: container).pathComponents.suffix(3)
                == ["Library", "Caches", "TopShelfImages"]
        )
    }

    @Test("Dekodieren läuft durch die Prüfung")
    func decodingValidates() throws {
        let gut = try JSONDecoder().decode([TopShelfImageFile].self, from: Data("[\"\(gueltig)\"]".utf8))
        #expect(gut.first?.name == gueltig)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([TopShelfImageFile].self, from: Data("[\"../etc\"]".utf8))
        }
    }

    @Test("Kodieren und Dekodieren ergeben denselben Wert")
    func roundtrip() throws {
        let file = try #require(TopShelfImageFile(name: gueltig))
        let daten = try JSONEncoder().encode([file])
        #expect(try JSONDecoder().decode([TopShelfImageFile].self, from: daten) == [file])
    }
}
