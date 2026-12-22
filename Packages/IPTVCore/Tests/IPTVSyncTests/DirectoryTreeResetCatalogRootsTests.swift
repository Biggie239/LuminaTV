import Foundation
import Testing
@testable import IPTVSync

/// `catalogRoots` ist die Teilmenge der Wurzeln, die auch der Aufräum-Weg (`remoteCleanup`) räumt
/// — der Plakat-Kopf gehört dazu, Downloads und Trendliste nicht.
@Suite("DirectoryTreeReset · catalogRoots")
struct DirectoryTreeResetCatalogRootsTests {
    @Test func derAufraeumWegRaeumtNurDieKatalogWurzelnUndZaehltSie() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "reset-catalog-roots-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let head = base.appending(path: "CatalogHero", directoryHint: .isDirectory)
        let downloads = base.appending(path: "Downloads", directoryHint: .isDirectory)
        let trending = base.appending(path: "TrendingList", directoryHint: .isDirectory)
        let marker = base.appending(path: "marker/state.json")
        for directory in [head, downloads, trending] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: directory.appending(path: "datei"))
        }
        let cleaner = try DirectoryTreeReset(
            roots: [head, downloads, trending], catalogRoots: [head], protectedURLs: [marker]
        )
        #expect(cleaner.remainingCatalogCount() == 1)

        try cleaner.removeCatalogFiles()

        #expect(cleaner.remainingCatalogCount() == 0)
        #expect(!FileManager.default.fileExists(atPath: head.path))
        #expect(FileManager.default.fileExists(atPath: downloads.path))
        #expect(FileManager.default.fileExists(atPath: trending.path))
        // Der volle Reset räumt weiterhin alles.
        try cleaner.removeResetFiles()
        #expect(cleaner.remainingCount() == 0)
    }
}
