import Foundation
import Testing
@testable import IPTVMetadata

/// Der Deckel des Fehltreffer-Memos (B-902 PR 4a): Seit F4 fragt jede sichtbare Kachel —
/// ohne Deckel wüchse das Memo in langen Sitzungen über großen Katalogen ohne Grenze.
@Suite struct CardArtworkLoaderMissMemoCapTests {
    private typealias Bed = TMDBLoaderBed

    /// Viele verschiedene Fehltreffer: Das Memo bleibt am Deckel, und eine eben erfolglose Kachel
    /// fragt beim erneuten Erscheinen trotzdem nicht noch einmal.
    @Test func manyDistinctMissesStayWithinTheCapAndARecentMissIsNotRefetched() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let deckel = 8
        let bed = try Bed.make(router, maxMissMemoEntries: deckel)
        let start = Date()

        for nummer in 0..<40 {
            _ = await bed.loader.posterURL(
                title: "Unbekannt \(nummer)", mediaType: .movie, now: start.addingTimeInterval(Double(nummer))
            )
            #expect(await bed.loader.missMemoCount <= deckel, "Nach \(nummer + 1) Fehltreffern.")
        }
        #expect(router.urls.count == 40)

        // Der jüngste Fehltreffer liegt noch im Memo: kein zweiter Netzversuch.
        _ = await bed.loader.posterURL(title: "Unbekannt 39", mediaType: .movie, now: start.addingTimeInterval(41))
        #expect(router.urls.count == 40)
    }

    /// Abgelaufene Einträge fallen zuerst: Liegt das Memo am Deckel und sind alle Einträge älter als das
    /// Wiederholungsintervall, bleiben nach dem nächsten Fehltreffer nur dessen Schlüssel.
    @Test func expiredEntriesAreDroppedFirst() async throws {
        let router = TMDBRoutedTransport()
        router.respond("/3/search/movie", json: Bed.emptySearch)
        let bed = try Bed.make(router, missRetryInterval: 60, maxMissMemoEntries: 4)
        let start = Date()

        _ = await bed.loader.posterURL(title: "Alt 1", mediaType: .movie, now: start)
        _ = await bed.loader.posterURL(title: "Alt 2", mediaType: .movie, now: start)
        #expect(await bed.loader.missMemoCount == 4, "Zwei Schlüssel je Titel-Fehltreffer.")

        _ = await bed.loader.posterURL(title: "Neu", mediaType: .movie, now: start.addingTimeInterval(120))
        #expect(await bed.loader.missMemoCount == 2)
    }
}
