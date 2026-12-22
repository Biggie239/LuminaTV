import Testing
import Foundation
@testable import IPTVSync

/// Die Ablage der MetricKit-Diagnoseberichte (B-769).
///
/// Wie bei `PlaylistStagingStoreTests`: Jeder Testfall stellt seine Zeitpunkte selbst her, statt
/// sich auf die Dateisystem-Uhr zu verlassen — `store(_:now:)` nimmt den Zeitpunkt bewusst
/// entgegen, damit die Reihenfolge im Test genauso deterministisch ist wie die Sortierung selbst
/// (lexikografisch über den Dateinamen, siehe Typ-Kommentar in `DiagnosticReportStore`).
@Suite("DiagnosticReportStore")
struct DiagnosticReportStoreTests {
    private let jetzt = Date()

    private func makeRoot() throws -> URL {
        let root = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diagnostic-reports-\(UUID().uuidString)", directoryHint: .isDirectory)
        return root
    }

    private func report(_ text: String = "diagnose") -> Data {
        Data(text.utf8)
    }

    @Test("Leeres Verzeichnis: Anzahl 0, kein jüngster Bericht, keine URLs")
    func emptyDirectoryReportsNothing() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        #expect(store.count() == 0)
        #expect(store.latestReportDate() == nil)
        #expect(store.allReportURLs().isEmpty)
    }

    @Test("Ein abgelegter Bericht zählt und trägt seinen Zeitpunkt")
    func singleReportIsCountedAndDated() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        try store.store(report(), now: jetzt)
        #expect(store.count() == 1)
        // Der Dateiname trägt nur Millisekunden-Genauigkeit — der Rückvergleich toleriert das.
        let datum = try #require(store.latestReportDate())
        #expect(abs(datum.timeIntervalSince(jetzt)) < 1)
    }

    @Test("Deckel bei 20: der 21. Bericht verdrängt den ältesten")
    func capacityEvictsOldestFirst() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        for offset in 0..<25 {
            try store.store(report("bericht-\(offset)"), now: jetzt.addingTimeInterval(TimeInterval(offset)))
        }
        #expect(store.count() == DiagnosticReportStore.capacity)

        // Die 5 ältesten (offset 0...4) müssen weg sein, die 5 jüngsten (offset 20...24) da.
        let inhalte = try store.allReportURLs().map { try String(contentsOf: $0, encoding: .utf8) }
        for offset in 0..<5 {
            #expect(!inhalte.contains("bericht-\(offset)"))
        }
        for offset in 20..<25 {
            #expect(inhalte.contains("bericht-\(offset)"))
        }
    }

    @Test("allReportURLs liefert älteste zuerst")
    func allReportURLsAreOldestFirst() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        try store.store(report("erster"), now: jetzt)
        try store.store(report("zweiter"), now: jetzt.addingTimeInterval(5))
        try store.store(report("dritter"), now: jetzt.addingTimeInterval(10))

        let inhalte = try store.allReportURLs().map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(inhalte == ["erster", "zweiter", "dritter"])
    }

    @Test("latestReportDate spiegelt den jüngsten, nicht den zuletzt geschriebenen Bericht")
    func latestReportDateTracksNewestTimestampRegardlessOfWriteOrder() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        try store.store(report("neu"), now: jetzt.addingTimeInterval(100))
        try store.store(report("alt"), now: jetzt)
        let datum = try #require(store.latestReportDate())
        #expect(abs(datum.timeIntervalSince(jetzt.addingTimeInterval(100))) < 1)
    }

    @Test("removeAll räumt die gesamte Ablage")
    func removeAllClearsEverything() throws {
        let root = try makeRoot()
        let store = DiagnosticReportStore(root: root)
        try store.store(report(), now: jetzt)
        #expect(store.count() == 1)

        try store.removeAll()
        #expect(store.count() == 0)
        #expect(!FileManager.default.fileExists(atPath: root.path(percentEncoded: false)))
    }

    @Test("removeAll auf einer nie beschriebenen Ablage wirft nicht")
    func removeAllOnMissingDirectoryDoesNotThrow() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        try store.removeAll()
    }

    @Test("exportZipURL liefert ein gültiges Zip-Archiv")
    func exportZipURLProducesAValidZipArchive() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        try store.store(report("eins"), now: jetzt)
        try store.store(report("zwei"), now: jetzt.addingTimeInterval(1))

        let destinationDirectory = URL(filePath: NSTemporaryDirectory())
            .appending(path: "diagnostic-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let zipURL = try store.exportZipURL(destinationDirectory: destinationDirectory)
        #expect(FileManager.default.fileExists(atPath: zipURL.path(percentEncoded: false)))

        let bytes = try Data(contentsOf: zipURL)
        #expect(bytes.count > 0)
        // ZIP-Magic „PK" (lokaler Dateikopf 0x504B0304, oder bei leerem Archiv 0x504B0506).
        #expect(bytes.count >= 2 && bytes[0] == 0x50 && bytes[1] == 0x4B)
    }

    @Test("exportZipURL auf einer nie beschriebenen Ablage wirft")
    func exportZipURLOnMissingDirectoryThrows() throws {
        let store = DiagnosticReportStore(root: try makeRoot())
        let destinationDirectory = URL(filePath: NSTemporaryDirectory())
        #expect(throws: DiagnosticReportStoreError.self) {
            try store.exportZipURL(destinationDirectory: destinationDirectory)
        }
    }
}
