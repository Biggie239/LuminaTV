import Foundation
import Testing
@testable import IPTVDownloads
@testable import IPTVSync

/// Der Download-Anteil des Nachfegens. Aus `IPTVSyncTests/AppResetResidueTests` herausgelöst
/// (B-771), weil der Dateiname der Retry-Diagnose im Download-Modul liegt; die übrigen vier
/// Speicher prüft die Suite im Kern weiter.
@Suite struct DownloadResetResidueTests {
    @Test("B-721: Reset entfernt auch die Retry-Diagnose aus der Downloads-Wurzel")
    func directoryResetRemovesRetryDiagnostics() throws {
        let downloadsRoot = FileManager.default.temporaryDirectory
            .appending(path: "downloads-\(UUID().uuidString)", directoryHint: .isDirectory)
        let marker = FileManager.default.temporaryDirectory
            .appending(path: "marker-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: downloadsRoot) }

        let traceURL = FileDownloadRetryTraceStore.fileURL(in: downloadsRoot)
        try FileManager.default.createDirectory(
            at: traceURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("diagnostic".utf8).write(to: traceURL)

        let reset = try DirectoryTreeReset(roots: [downloadsRoot], protectedURL: marker)
        try reset.removeResetFiles()

        #expect(FileManager.default.fileExists(atPath: traceURL.path(percentEncoded: false)) == false)
    }
}
