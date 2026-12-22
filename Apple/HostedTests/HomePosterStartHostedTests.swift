import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-7c-2b (Fehlerklasse „Ein Aufbau schreibt nur, solange er der aktuelle ist“): **Jeder einzelne Start** eines
/// Poster-Nachschlags besteht die Prüfung des Auftrags unmittelbar davor: nachrückende Jobs des Fensters (`BoundedArtworkRun`) und die
/// Schritte einer Versuchskette. Der Task wird dabei **nicht** abgebrochen: Es zählt allein die Prüfung am Start.
@MainActor
@Suite(.serialized) struct HomePosterStartHostedTests {
    private static let quelle = UUID()

    /// Hält jede Anfrage an, bis `oeffne()`; zählt die angekommenen.
    @MainActor private final class Schranke {
        private var wartende: [CheckedContinuation<Void, Never>] = []
        private var offen = false
        private(set) var angekommen = 0

        func warte() async {
            angekommen += 1
            guard !offen else { return }
            await withCheckedContinuation { wartende.append($0) }
        }

        func oeffne() {
            offen = true
            wartende.forEach { $0.resume() }
            wartende = []
        }
    }

    private func film(_ id: Int) -> CachedChannel {
        CachedChannel(
            streamID: "film-\(id)", name: "Film \(id)", logoURL: nil, kind: .vod, sourceID: Self.quelle, providerTMDBID: id, providerRating: nil
        )
    }

    private func store(_ netz: TMDBHostedFake) throws -> RailArtworkStore {
        RailArtworkStore(
            loader: netz.makeLoader(container: try ModelContainerFactory.makeInMemoryContainer()),
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
    }

    /// Zehn Karten, sechs Plätze im Fenster: Die ersten sechs Anfragen stehen aus, das Tor schließt (der Auftrag gilt nicht mehr), die
    /// Antworten kommen. Die Nachrücker (Job 7 bis 10, darunter eine Karte „nur entfernt“) beginnen **nicht**.
    @Test func aJobMovingUpAfterTheGateClosedNeverStarts() async throws {
        let netz = TMDBHostedFake(.init(1, "Film 1", file: "p.jpg"), .init(2, "Film 2", file: "p.jpg"), .init(3, "Film 3", file: "p.jpg"),
                                  .init(4, "Film 4", file: "p.jpg"), .init(5, "Film 5", file: "p.jpg"), .init(6, "Film 6", file: "p.jpg"),
                                  .init(7, "Film 7", file: "p.jpg"), .init(8, "Film 8", file: "p.jpg"), .init(9, "Film 9", file: "p.jpg"),
                                  .init(10, "Film 10", file: "p.jpg"))
        let schranke = Schranke()
        netz.onRequest { _ in await schranke.warte() }
        let speicher = try store(netz)
        let inhalt = HomeContent(activeSourceID: Self.quelle, sceneID: UUID())
        var gilt = true
        let lauf = Task { @MainActor in
            await inhalt.loadArtwork(
                continueEntries: [], favorites: (1...10).map { .channel(film($0)) },
                discoverTargets: HomeContent.DiscoverArtworkTargets(channels: [], series: []), store: speicher,
                isCurrent: { gilt }, onLookupEnded: { _ in }
            )
        }
        while schranke.angekommen < 6 { await Task.yield() }
        gilt = false
        schranke.oeffne()
        await lauf.value
        #expect(netz.count(prefix: "/3/movie/") == 6, "nur das Fenster aus dem alten Auftrag, keine Nachrücker")
    }

    /// Versuchskette: Der zweite Schritt beginnt nicht, wenn der Auftrag nach dem ersten nicht mehr gilt (der erste findet nichts).
    @Test func theSecondStepOfAChainNeverStartsAfterTheGateClosed() async throws {
        let netz = TMDBHostedFake(.init(1, "Film 1", file: "p.jpg"))
        let speicher = try store(netz)
        let erste = try #require(speicher.posterIdentity(for: film(99)))
        let zweite = try #require(speicher.posterIdentity(for: film(1)))
        var pruefungen = 0
        let key = await HomeContent.resolvedPosterKey(of: [erste, zweite], in: speicher) {
            pruefungen += 1
            return pruefungen == 1
        }
        #expect(key == nil)
        #expect(pruefungen == 2, "vor jedem Schritt eine Prüfung")
        #expect(netz.count(prefix: "/3/movie/") == 1, "nur der erste Schritt wurde gestartet")
    }
}
