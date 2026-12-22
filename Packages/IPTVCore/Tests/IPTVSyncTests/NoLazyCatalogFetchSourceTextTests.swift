import Foundation
import Testing

/// B-999, die Klasse statt des Einzelfalls: Ein gebatchter Abruf lädt Zeilen nach dem Abruf nach
/// und stürzt ab, wenn ein Import sie inzwischen per Massenlöschung geräumt hat. Der Ersatz ist
/// `ModelContext.forEachRowEagerly`; das Verhalten prüft `CatalogBulkDeleteDuringScanTests`.
@Suite struct NoLazyCatalogFetchSourceTextTests {

    /// Die Klasse statt des Einzelfalls: Kein Paketcode ruft `fetch(_:batchSize:)` oder
    /// `enumerate(_:)` auf — beide laden Zeilen nach dem Abruf nach. Der Test liest die Quelltexte,
    /// eine Zusage gegen Quelltext, nicht gegen Verhalten (Muster `IntroDBNoLoggerTests`).
    @Test func keinPaketcodeLaedtZeilenNachDemAbrufNach() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let enumerator = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let lazyCall = try NSRegularExpression(
            pattern: #"\.fetch\((?:[^()]|\([^()]*\))*batchSize:|\.enumerate\("#
        )
        var checked = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let code = try String(contentsOf: url, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: " ")
            let range = NSRange(code.startIndex..., in: code)
            #expect(lazyCall.firstMatch(in: code, range: range) == nil, "\(url.lastPathComponent) lädt Zeilen nach dem Abruf nach")
            checked += 1
        }
        #expect(checked > 100, "die Quelltexte wurden gefunden")
    }
}
