import Foundation
import Testing

/// **Kein Logger mit Adresse, IMDb-Nummer oder Titel** (B-907, Plan 3.3 und Grenzliste 5): Die Quelltexte von
/// Client, Transport, Zugang und Dienst enthalten weder `Logger`/`OSLog`/`os_log`/`print`/`NSLog` noch `dump`.
/// Der Test liest die Dateien — eine Zusage gegen Quelltext, nicht gegen Verhalten.
@Suite struct IntroDBNoLoggerTests {
    private static let files = [
        "IntroDBClient.swift", "IntroDBTransport.swift", "IntroDBDTOs.swift", "IntroDBError.swift",
        "IntroDBGateDecision.swift", "EpisodeSegmentsTable.swift",
        "EpisodeSegmentService.swift", "EpisodeSegmentService+Access.swift", "EpisodeSegmentService+Gate.swift",
        "IntroDBLiveCollector.swift", "EpisodeSegmentClearance.swift", "EpisodeSegmentDownloadPrefetch.swift"
    ]

    /// Dateien, die für PR 3 ins Grundmodul `IPTVModels` gewandert sind; sie werden dort weiter gelesen.
    private static let modelFiles = [
        "EpisodeSegmentFetchPermit.swift", "EpisodeSegmentRequest.swift", "EpisodeSegmentProviding.swift"
    ]

    private static var sourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
    }

    private static var sourceDirectory: URL { sourcesDirectory.appending(path: "IPTVMetadata") }
    private static var modelsDirectory: URL { sourcesDirectory.appending(path: "IPTVModels") }

    private static var checkedURLs: [(name: String, url: URL)] {
        files.map { ($0, sourceDirectory.appending(path: $0)) }
            + modelFiles.map { ($0, modelsDirectory.appending(path: $0)) }
    }

    @Test func theSourcesCarryNoLogging() throws {
        let forbidden = ["Logger(", "OSLog", "os_log", "import os", "print(", "NSLog", "dump(", "debugPrint", "Log."]
        for (name, url) in Self.checkedURLs {
            let text = try String(contentsOf: url, encoding: .utf8)
            // Kommentare zählen nicht: Zeilen, die mit `//` beginnen, fallen heraus.
            let code = text.split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for token in forbidden {
                #expect(!code.contains(token), "\(name) enthält \(token)")
            }
        }
    }

    @Test func theCheckedFileListIsComplete() throws {
        // Jede Datei, die der Abschnittsdienst neu anlegt, muss in der Liste stehen — sonst bliebe ein
        // später ergänzter Logger unbemerkt.
        let all = try FileManager.default.contentsOfDirectory(atPath: Self.sourceDirectory.path)
            .filter { $0.hasPrefix("IntroDB") || $0.hasPrefix("EpisodeSegment") }
        #expect(Set(all) == Set(Self.files))
        for name in Self.modelFiles {
            #expect(FileManager.default.fileExists(atPath: Self.modelsDirectory.appending(path: name).path), "\(name) fehlt in IPTVModels")
        }
    }
}
