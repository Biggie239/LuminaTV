import Testing
import Foundation

/// B-908 P5d-2 (Plan §29.29.4, QT-R1, G-32): Der Folgenstand-Leser **schreibt nie**. Die Leserdateien enthalten weder
/// `save`, `insert(`, `delete(` noch `fill(`, und sie rufen weder den Zähler der Folgenlisten noch das Signal auf.
@Suite struct EpisodeStandReaderSourceTextTests {
    private var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/IPTVSync")
    }

    private static let readerFiles = [
        "ChannelCacheRepository+TitleEpisodeStand.swift", "ChannelCacheRepository+TitleEpisodeAttribution.swift",
    ]

    /// Codezeilen ohne Kommentare.
    private func codeLines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw in
            var line = String(raw)
            if let range = line.range(of: "//") { line = String(line[..<range.lowerBound]) }
            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
    }

    @Test func qtR1DieLeserdateienSchreibenNie() throws {
        for name in Self.readerFiles {
            let text = try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
            let code = codeLines(text)
            #expect(code.count > 40, "\(name): Quelle nicht gefunden")
            for forbidden in ["save", "insert(", "delete(", "fill(", "bump(", "noteStored", "SeriesEpisodeListSignal"] {
                #expect(!code.contains { $0.contains(forbidden) }, "\(name) enthält „\(forbidden)“")
            }
        }
    }

    @Test func qtR1DieLeserdateienFuehrenNurFesteSignpostNamen() throws {
        let text = try String(contentsOf: sources.appendingPathComponent(Self.readerFiles[0]), encoding: .utf8)
        let calls = codeLines(text).filter { $0.contains("TitleStandSignpost.begin(") }
        #expect(calls == ["let interval = TitleStandSignpost.begin(\"EpisodeStandRead\")"])
    }
}
