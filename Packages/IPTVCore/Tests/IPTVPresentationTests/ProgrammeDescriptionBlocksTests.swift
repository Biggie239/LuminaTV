import Testing
import Foundation
@testable import IPTVPresentation

/// Leseblöcke der Sendungsbeschreibung (B-890).
@Suite struct ProgrammeDescriptionBlocksTests {
    /// Alle sichtbaren Zeichen, ohne Leerraum — die Zusage „kein Zeichen verloren".
    private func visible(_ text: String) -> String { text.filter { !$0.isWhitespace } }
    private func assertLossless(_ text: String, _ blocks: [String], limit: Int) {
        #expect(visible(blocks.joined()) == visible(text))
        #expect(blocks.allSatisfy { $0.count <= limit })
    }

    @Test func emptyAndBlankTextYieldNoBlocks() {
        #expect(ProgrammeDescriptionBlocks.split("").isEmpty)
        #expect(ProgrammeDescriptionBlocks.split(" \n \n").isEmpty)
    }

    @Test func shortTextIsOneBlock() {
        #expect(ProgrammeDescriptionBlocks.split("  Kurz und gut.  ") == ["Kurz und gut."])
    }

    @Test func lineBreaksSeparateParagraphs() {
        #expect(ProgrammeDescriptionBlocks.split("Eins.\n\nZwei.\r\nDrei.") == ["Eins.", "Zwei.", "Drei."])
    }

    @Test func aLongParagraphIsPackedAtSentenceBoundaries() {
        let sentence = "Dies ist ein Satz mit etwas Länge. "
        let text = String(repeating: sentence, count: 30)
        let blocks = ProgrammeDescriptionBlocks.split(text, maxLength: 100)
        #expect(blocks.count > 1)
        #expect(blocks.allSatisfy { $0.hasSuffix(".") })
        assertLossless(text, blocks, limit: 100)
    }

    @Test func threeThousandCharactersInOnePieceStayReadable() {
        let text = String(repeating: "wort ", count: 600)
        let blocks = ProgrammeDescriptionBlocks.split(text)
        #expect(blocks.count >= 8)
        assertLossless(text, blocks, limit: 400)
    }

    @Test func anOverlongSentenceSplitsAtWordBoundaries() {
        let text = (1...200).map { "Wort\($0)" }.joined(separator: " ") + "."
        let blocks = ProgrammeDescriptionBlocks.split(text, maxLength: 120)
        #expect(blocks.count > 1)
        #expect(blocks.dropLast().allSatisfy { !$0.hasSuffix("Wort") })
        assertLossless(text, blocks, limit: 120)
    }

    @Test func anOverlongWordIsCutByCharacters() {
        let text = String(repeating: "a", count: 1_000)
        let blocks = ProgrammeDescriptionBlocks.split(text, maxLength: 400)
        #expect(blocks.map(\.count) == [400, 400, 200])
        assertLossless(text, blocks, limit: 400)
    }

    @Test func umlautsAndEmojiAreNeverTorn() {
        let text = String(repeating: "Größe 👨‍👩‍👧‍👦 Überraschung ", count: 40)
        let blocks = ProgrammeDescriptionBlocks.split(text, maxLength: 50)
        assertLossless(text, blocks, limit: 50)
        let emojiCluster = "👨‍👩‍👧‍👦"
        #expect(blocks.joined().filter { $0 == Character(emojiCluster) }.count == 40)
        let cut = String(repeating: "😀", count: 130)
        let cutBlocks = ProgrammeDescriptionBlocks.split(cut, maxLength: 50)
        #expect(cutBlocks.map(\.count) == [50, 50, 30])
    }
}
