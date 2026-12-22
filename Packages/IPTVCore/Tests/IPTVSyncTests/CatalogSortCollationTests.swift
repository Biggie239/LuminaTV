import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Die Reihenfolge, auf der die A–Z-Sprungleiste aufbaut** (B-724, gemessen am 2026-08-27).
///
/// `AlphabetJumpIndex` sucht seine Sprungmarken mit einer Binärsuche über die paginierte
/// `nameAsc`-Abfrage. Die Reihenfolge dieser Abfrage legt aber die Datenbank fest, nicht der
/// Index — und die Bucket-Zuordnung der Leiste ist nur so viel wert, wie diese Annahme trägt.
/// Bis hierher war sie in der Typ-Doku behauptet („Standard-String-Vergleich"), nicht belegt.
///
/// Der Test schreibt das aufgezählte Eingabe-Alphabet in einen In-Memory-Speicher, liest es über
/// denselben Weg zurück, den die Sonde nimmt, und hält die gelieferte Reihenfolge gegen
/// `localizedStandardCompare`. Bricht diese Übereinstimmung, ist die Grundannahme der Leiste eine
/// Ebene tiefer falsch — und `JumpIndexAlphabetTests` (das mit demselben Vergleich rechnet) würde
/// es nicht bemerken.
@Suite("Kollation der Katalogsortierung")
struct CatalogSortCollationTests {
    private static let alphabet: [String] = [
        "Alpha", "Bravo", "Charlie", "Mango", "Nordwind", "Sierra", "Tango", "Zulu",
        "avatar klein", "mango klein", "zebra klein",
        "Ärger in Berlin", "Über Berlin", "Östlich", "École", "Ñandú", "Æon Flux", "Øst", "Œuvre",
        "ßeta",
        "300", "9 Songs", "4K-DE - House of the Dragon (2022)",
        "|DE| Zorro", "#Alive", "...And Justice for All", "'71", "(500) Days of Summer",
        "- Testkanal", " Leerzeichen vorn",
        "Экран Раз", "Αθήνα", "العربية", "東京", "\u{1F3AC} Kino"
    ]

    @Test("Die Datenbank sortiert wie localizedStandardCompare")
    func databaseOrderMatchesLocalizedStandard() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = ChannelCacheRepository.make(modelContainer: container)
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await repo.replaceChannels(sourceID: sourceID, kind: .vod, Self.alphabet.enumerated().map {
            CachedChannelDTO(streamID: "s\($0.offset)", name: $0.element, groupTitle: "Filme", kind: .vod)
        })

        let page = try await repo.channels(
            sourceID: sourceID, kind: .vod, groupTitle: "Filme",
            limit: Self.alphabet.count * 2, offset: 0, sort: .nameAsc
        )
        let sortKeys = page.map(\.sortKey)
        let localized = sortKeys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        #expect(sortKeys.count == Self.alphabet.count)
        #expect(sortKeys == localized)
    }
}
