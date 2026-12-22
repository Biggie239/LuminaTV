import Testing
import Foundation

/// B-908 G2 (Plan §30.r.5 „Wächter“, ÜV9): Quelltext-Wächter für die App-Seite der Gruppenlesung. Wer in `Apple/` die Gruppenlesung
/// ohne die gemeinsame Übernahme (`TitleFavoriteSettle`) ruft, fällt hier durch und entscheidet bewusst.
@Suite struct TitleFavoriteSettleSourceTextTests {
    /// Wurzel des Repositories (…/Packages/IPTVCore/Tests/IPTVSyncTests/<Datei>).
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Alle Quelldateien der App (ohne gehostete Tests): Pfad → Codezeilen ohne Kommentare.
    private func appCode() throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        let base = root.appendingPathComponent("Apple")
        guard let walker = FileManager.default.enumerator(atPath: base.path) else { return result }
        for case let path as String in walker where path.hasSuffix(".swift") && !path.contains("HostedTests") {
            let text = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
            result[path] = text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw in
                var line = String(raw)
                if let range = line.range(of: "//") { line = String(line[..<range.lowerBound]) }
                line = line.trimmingCharacters(in: .whitespaces)
                return line.isEmpty ? nil : line
            }
        }
        return result
    }

    /// ÜV9a: Jede Datei der App, die `titleFavoriteGroup` ruft, übernimmt die Antwort über `TitleFavoriteSettle`; keine ruft sie mit `try?`,
    /// und keine Datei der App klammert selbst (`LockedRead`).
    @Test func uv9EveryCallOfTheGroupReadingGoesThroughTheSettleContract() throws {
        let files = try appCode()
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        let callers = files.filter { $0.value.contains { $0.contains("titleFavoriteGroup(") } }
        #expect(!callers.isEmpty, "mindestens der Tab ruft die Gruppenlesung")
        for (path, lines) in callers {
            #expect(lines.contains { $0.contains("TitleFavoriteSettle.settle(") }, "\(path): Die Antwort der Gruppenlesung geht durch `settle`")
            #expect(!lines.contains { $0.contains("titleFavoriteGroup(") && $0.contains("try?") }, "\(path): kein `try?` auf der Gruppenlesung")
        }
        let clamping = files.filter { $0.value.contains { $0.contains("LockedRead") } }.keys.sorted()
        #expect(clamping.isEmpty, "keine Fläche der App baut eine eigene Klammer: \(clamping)")
    }

    /// ÜV9b: Keine Verwerfungsfunktion außerhalb von `TitleFavoriteSettle` für Gone-Werte und kein loser Parameter `includeGone`.
    @Test func uv9ThereIsNoSecondDiscardFunctionAndNoLooseIncludeGone() throws {
        let files = try appCode()
        for forbidden in ["func discardReason", "func discardAndReload", "includeGone"] {
            let found = files.filter { $0.value.contains { $0.contains(forbidden) } }.keys.sorted()
            #expect(found.isEmpty, "\(forbidden) darf es in der App nicht mehr geben: \(found)")
        }
    }
}
