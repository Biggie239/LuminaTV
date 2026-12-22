import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P5b-M, Durchstich K (Plan §29.21.3, Korrektur C1 in §29.22).
///
/// **Was das belegt und was nicht.** Zwei lokale `ModelContext`-Instanzen auf demselben
/// Datei-Store, ohne CloudKit. Gehalten wird, was SwiftData zwischen zwei Kontexten tut, wenn der eine
/// eine Zeile geändert hat, die der andere schon gelesen hat und jetzt löscht. **Nichts hier sagt etwas
/// über die CloudKit-Zustellung**: Der Spiegel schreibt auf eigenem Weg, mit eigener Konfliktlösung.
/// Kein Produktionscode hängt an diesem Test; er hält das beobachtete Verhalten fest. Folge für P5b-M:
/// Der Speicher selbst schützt eine Mitgliedszeile nicht vor einem gleichzeitigen Löschen auf veraltetem
/// Stand — deshalb schließt P5b-M das lokale Fenster über das Nutzerdatentor, nicht über den Speicher.
@MainActor
struct FavoriteStaleContextProbeTests {
    private func makeFileContainer() throws -> (ModelContainer, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("favorite-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configuration = ModelConfiguration(
            "probe", schema: ModelContainerFactory.fullSchema,
            url: directory.appendingPathComponent("probe.store"), cloudKitDatabase: .none
        )
        return (try ModelContainer(for: ModelContainerFactory.fullSchema, configurations: configuration), directory)
    }

    /// Hauptprobe: A liest, B ändert den Anker und speichert, A löscht und speichert.
    @Test func loeschenGewinntGegenFremdGeaenderteAnker() throws {
        let (container, directory) = try makeFileContainer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceID = UUID()
        let seed = ModelContext(container)
        let row = FavoriteChannel(channelStreamID: "e1", sourceID: sourceID, kind: .series)
        let rowID = row.id
        seed.insert(row)
        try seed.save()

        let contextA = ModelContext(container)
        let contextB = ModelContext(container)
        let rowInA = try #require(try contextA.fetch(FetchDescriptor<FavoriteChannel>(predicate: #Predicate { $0.id == rowID })).first)
        let rowInB = try #require(try contextB.fetch(FetchDescriptor<FavoriteChannel>(predicate: #Predicate { $0.id == rowID })).first)
        rowInB.seriesKey = "anker-b"
        rowInB.channelStreamID = ""
        try contextB.save()

        contextA.delete(rowInA)
        // Beobachtet (2026-12-05, iOS-Simulator 27.2): Das Speichern wirft NICHT, und das Löschen
        // gewinnt gegen den fremd geänderten Anker. SwiftData meldet hier keinen Konflikt.
        try contextA.save()
        #expect(try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()).isEmpty)
    }

    /// Gegenprobe: B löscht, A (hat die Zeile gelesen) löscht dieselbe Zeile.
    @Test func doppeltesLoeschenDerselbenZeileWirftNicht() throws {
        let (container, directory) = try makeFileContainer()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceID = UUID()
        let seed = ModelContext(container)
        let row = FavoriteChannel(channelStreamID: "e1", sourceID: sourceID, kind: .series)
        let rowID = row.id
        seed.insert(row)
        try seed.save()

        let contextA = ModelContext(container)
        let contextB = ModelContext(container)
        let rowInA = try #require(try contextA.fetch(FetchDescriptor<FavoriteChannel>(predicate: #Predicate { $0.id == rowID })).first)
        let rowInB = try #require(try contextB.fetch(FetchDescriptor<FavoriteChannel>(predicate: #Predicate { $0.id == rowID })).first)
        contextB.delete(rowInB)
        try contextB.save()

        contextA.delete(rowInA)
        // Beobachtet: Auch das doppelte Löschen derselben Zeile wirft nicht.
        try contextA.save()
        #expect(try ModelContext(container).fetch(FetchDescriptor<FavoriteChannel>()).isEmpty)
    }
}
