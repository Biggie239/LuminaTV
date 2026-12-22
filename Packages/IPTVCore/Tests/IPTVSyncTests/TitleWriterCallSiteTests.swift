import Testing
import Foundation

/// B-908 P5a (Plan §29.2, Schritt 6): Zwei Quelltext-Tests halten die Aufrufer fest. Wer eine Datei ergänzt, die den
/// Trichter oder den Abschluss-Schreiber ruft, trägt sie hier bewusst in die geschlossene Liste ein.
@Suite struct TitleWriterCallSiteTests {
    /// Wurzel des Repositories (…/Packages/IPTVCore/Tests/IPTVSyncTests/<Datei>).
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Alle Swift-Dateien der Produktion: die Paketquellen und die App-Ordner (Pfad relativ zur Wurzel).
    private func productionFiles() throws -> [String: String] {
        var result: [String: String] = [:]
        for folder in ["Packages/IPTVCore/Sources", "Apple"] {
            let base = root.appendingPathComponent(folder)
            guard let walker = FileManager.default.enumerator(atPath: base.path) else { continue }
            for case let path as String in walker where path.hasSuffix(".swift") && !path.contains("HostedTests") {
                result["\(folder)/\(path)"] = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
            }
        }
        return result
    }

    @Test func derTrichterWirdNurVomStempelGerufen() throws {
        let files = try productionFiles()
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        let callers = files.filter { $0.value.contains("SyncedTitleFields.fill(") }.keys.sorted()
        // P5b-2a: Der Titel-Favorit füllt die Kennung seiner neuen Zeile über denselben Trichter (Plan §29.17.3).
        // P7-3a-1/-2: Das Nachstempeln füllt Altzeilen über denselben Trichter (Plan §31.3), die M3U-Klassen und (P7-3b-1) die Xtream-Folgen aus ihrer Datei.
        #expect(callers == [
            "Packages/IPTVCore/Sources/IPTVSync/FavoriteRepository+Title.swift",
            "Packages/IPTVCore/Sources/IPTVSync/TitleStamping+M3U.swift",
            "Packages/IPTVCore/Sources/IPTVSync/TitleStamping+Xtream.swift",
            "Packages/IPTVCore/Sources/IPTVSync/TitleStamping.swift",
            "Packages/IPTVCore/Sources/IPTVSync/WatchProgressRepository+TitleStamp.swift"
        ])
    }

    @Test func derAbschlussSchreiberIstDieEineStelleFuerDasRepositoryMarkFinished() throws {
        let files = try productionFiles()
        #expect(files.count > 100, "Quellordner nicht gefunden: \(root.path)")
        let harmless = ["Self.markFinished(", "EpisodeProgressLedger.markFinished(", "WatchProgressWriter.markFinished("]
        var callers: [String] = []
        for (path, text) in files {
            var stripped = text
            for token in harmless { stripped = stripped.replacingOccurrences(of: token, with: "") }
            if stripped.contains(".markFinished(") { callers.append(path) }
        }
        #expect(callers.sorted() == ["Packages/IPTVCore/Sources/IPTVPlayerSession/WatchProgressWriter.swift"])
    }
}
