import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Charakterisierung des Namens-Stichentscheids bei **gleicher** `importOrder` (Schritt 6 des
/// Vorhabens „Import und Datenbestand", vor der Lesepfad-Zentralisierung geschrieben).
///
/// **Warum eine eigene Datei und ein roher Insert:** `ChannelGroupSortTests` deckt alle vier
/// Sortierrichtungen ab, kann den Stichentscheid aber nicht erreichen — der Schreibweg
/// (`replaceChannels`) vergibt `importOrder` fortlaufend, gleiche Zähler entstehen dort nie. Die
/// Zusage steht trotzdem im Code (`channelSortDescriptors`: Name aufsteigend als zweiter
/// Schlüssel, in BEIDEN Richtungen) und war bislang unbelegt. Genau so eine unbelegte Zusage
/// verschiebt man beim Zentralisieren am leichtesten aus Versehen mit.
///
/// Gleiche Zähler sind kein Kunstprodukt: Alt-Bestände aus der Zeit vor `importOrder` tragen den
/// Standardwert 0, und die Sortierung muss dort trotzdem stabil sein — sonst springen Zeilen
/// zwischen zwei Seitenabrufen.
@Suite struct ChannelSortTieBreakTests {
    /// Drei Zeilen mit identischer `importOrder`, deren Namen bewusst nicht der Einfügereihenfolge
    /// folgen. Nur der Zweitschlüssel kann die Ordnung dann noch bestimmen.
    private func makeSourceWithEqualImportOrder() throws -> (ModelContainer, UUID) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let context = ModelContext(container)
        for (streamID, name) in [("c", "Charlie"), ("a", "Alpha"), ("b", "Bravo")] {
            context.insert(CachedChannel(
                streamID: streamID, name: name, groupTitle: "Filme", kind: .vod,
                sourceID: sourceID, importOrder: 0
            ))
        }
        try context.save()
        return (container, sourceID)
    }

    @Test func gleicherZaehlerSortiertInBeidenRichtungenNachNamenAufsteigend() async throws {
        let (container, sourceID) = try makeSourceWithEqualImportOrder()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        func names(_ sort: CatalogSortOrder) async throws -> [String] {
            try await repo.channels(
                sourceID: sourceID, kind: .vod, groupTitle: "Filme", limit: 10, sort: sort
            ).map(\.name)
        }
        // Der Zweitschlüssel ist bewusst NICHT gespiegelt: „Neueste zuerst" dreht nur die
        // Playlist-Position um, der Name bleibt aufsteigend. Beide Richtungen liefern deshalb
        // dieselbe Liste, solange alle Zeilen denselben Zähler tragen.
        #expect(try await names(.recentlyAdded) == ["Alpha", "Bravo", "Charlie"])
        #expect(try await names(.oldestAdded) == ["Alpha", "Bravo", "Charlie"])
    }

    /// Die eigentliche Nutzwirkung: Ohne stabilen Zweitschlüssel könnte dieselbe Zeile auf zwei
    /// aufeinanderfolgenden Seiten erscheinen oder ganz ausfallen.
    @Test func gleicherZaehlerBlaettertOhneUeberspringenOderDoppeln() async throws {
        let (container, sourceID) = try makeSourceWithEqualImportOrder()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        var seen: [String] = []
        for offset in 0..<3 {
            seen += try await repo.channels(
                sourceID: sourceID, kind: .vod, groupTitle: "Filme",
                limit: 1, offset: offset, sort: .recentlyAdded
            ).map(\.name)
        }
        #expect(seen == ["Alpha", "Bravo", "Charlie"])
    }
}
