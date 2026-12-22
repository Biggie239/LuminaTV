import Foundation
import Testing
import IPTVModels
@testable import IPTVTopShelf

/// B-868: Fassung 2 der Bühnen-Datei und das Aufräumen der Fassung 1.
@Suite struct TopShelfStageVersionTests {
    private let quelle = UUID()
    private let bild = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/cover.jpg")!)
    )!

    private func ziel() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-\(UUID().uuidString).json", isDirectory: false)
    }

    private func eintrag(_ streamID: String) -> TopShelfStageEntry {
        TopShelfStageEntry(
            section: .continueWatching,
            title: "Backrooms",
            imageFile: bild,
            progress: 0.4,
            link: TopShelfDeepLink(kind: .vod, sourceID: quelle, streamID: streamID)!
        )!
    }

    @Test func theFileNameCarriesVersionTwo() {
        #expect(TopShelfStage.fileName == "topshelf-stage-v2.json")
        #expect(TopShelfStage.legacyFileNames == ["topshelf-stage-v1.json"])
        #expect(TopShelfStageFile.currentVersion == 2)
    }

    /// Eine Datei der Fassung 1 am Ort der neuen — etwa von einer alten App geschrieben — ist
    /// für den Leser ein Defekt wie jeder andere: `nil`, statisches Bild.
    @Test func aVersionOneFileYieldsNoContent() throws {
        let url = ziel()
        defer { try? FileManager.default.removeItem(at: url) }
        let jetzt = ISO8601DateFormatter().string(from: .now)
        try Data("""
        {"version":1,"generatedAt":"\(jetzt)","entries":[
        {"section":"continue","title":"X","image":"https://artworks.thetvdb.com/p.jpg",
         "progress":0.5,"kind":"vod","source":"\(quelle.uuidString)","stream":"1"}]}
        """.utf8).write(to: url)
        #expect(TopShelfStageReader.read(from: url) == nil)
    }

    private func neuerOrdner() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-alt-\(UUID().uuidString)", isDirectory: true)
    }

    private func legeAltdateiAn(in ordner: URL) throws -> URL {
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        let alt = ordner.appendingPathComponent(
            TopShelfStage.legacyFileNames[0], isDirectory: false
        )
        try Data("{}".utf8).write(to: alt)
        return alt
    }

    @Test func writingRemovesTheLegacyFile() async throws {
        let ordner = neuerOrdner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let alt = try legeAltdateiAn(in: ordner)
        let fremd = ordner.appendingPathComponent("andere.json", isDirectory: false)
        try Data("{}".utf8).write(to: fremd)

        let schreiber = TopShelfStageWriter(
            fileURL: ordner.appendingPathComponent(TopShelfStage.fileName, isDirectory: false)
        )
        try await schreiber.write(TopShelfStageFile(generatedAt: .now, entries: [eintrag("1")]))

        #expect(!FileManager.default.fileExists(atPath: alt.path))
        #expect(FileManager.default.fileExists(atPath: fremd.path), "Fremdes bleibt unangetastet.")
    }

    @Test func writingEmptyRemovesTheLegacyFileToo() async throws {
        let ordner = neuerOrdner()
        defer { try? FileManager.default.removeItem(at: ordner) }
        let alt = try legeAltdateiAn(in: ordner)

        let schreiber = TopShelfStageWriter(
            fileURL: ordner.appendingPathComponent(TopShelfStage.fileName, isDirectory: false)
        )
        try await schreiber.writeEmpty(generatedAt: .now)

        #expect(!FileManager.default.fileExists(atPath: alt.path))
    }
}
