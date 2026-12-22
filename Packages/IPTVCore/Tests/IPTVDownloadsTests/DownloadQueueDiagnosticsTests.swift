import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-679 ②: Warum kein Transfer startet.
///
/// **Das ist der PR, dessen Auskunft man tatsächlich prüfen kann** — anders als die
/// Protokollausgabe selbst. Der Grund entsteht als Nachbedingung von `claimNextRunnable`, also als
/// Rückgabewert, und der ist assertierbar. Genau deshalb wurde er so entworfen: Eine zweite,
/// daneben gepflegte Ableitung hätte nach der nächsten Regeländerung etwas anderes behauptet als
/// die Regel selbst.
@Suite struct DownloadQueueDiagnosticsTests {

    private func makeQueued(
        _ registry: DownloadRegistry, streamID: String = "movie-1", allowsCellular: Bool = false
    ) async throws -> DownloadSnapshot {
        try await registry.enqueue(
            streamID: streamID, sourceID: UUID(), kind: .vod, displayTitle: "Film",
            allowsCellular: allowsCellular
        )
    }

    /// Eine leere Warteschlange sagt das auch — vorher war sie von jedem anderen Grund
    /// ununterscheidbar.
    @Test func anEmptyQueueSaysSo() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())

        let outcome = try await registry.claimNextRunnable(networkClass: .unrestricted)

        #expect(outcome.idleReason == .noneQueued)
        let shape = try #require(outcome.idleShape)
        #expect(shape.queued == 0)
        #expect(shape.runnable == 0)
        #expect(shape.occupied == nil)
    }

    /// **Der wichtigste Fall für B-676 und den Alltag:** Es wartet etwas, aber unter dieser
    /// Netzlage darf nichts starten. Ohne Protokoll sieht das aus wie ein Stillstand.
    @Test func waitingButNotRunnableIsNamedApartFromAnEmptyQueue() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        _ = try await makeQueued(registry, streamID: "movie-1", allowsCellular: false)
        _ = try await makeQueued(registry, streamID: "movie-2", allowsCellular: false)

        // Teure Lage, beide Zeilen nur für WLAN freigegeben.
        let outcome = try await registry.claimNextRunnable(networkClass: .expensive)

        #expect(outcome.idleReason == .noneRunnable)
        let shape = try #require(outcome.idleShape)
        #expect(shape.queued == 2)
        #expect(shape.runnable == 0)
        #expect(shape.occupied == nil)
    }

    /// Dieselbe Warteschlange unter unbeschränkter Lage: Beide zählen als startbar, und eine wird
    /// beansprucht. Die Zahlen kommen aus derselben Schleife wie die Auswahl — sie können ihr
    /// deshalb nicht widersprechen.
    @Test func theSameQueueBecomesRunnableUnderAnUnrestrictedPath() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        _ = try await makeQueued(registry, streamID: "movie-1", allowsCellular: false)
        _ = try await makeQueued(registry, streamID: "movie-2", allowsCellular: false)

        let outcome = try await registry.claimNextRunnable(networkClass: .unrestricted)

        #expect(outcome.idleReason == nil)
        #expect(outcome.claimedRow?.status == .preparing)
    }

    /// Eine für Mobilfunk freigegebene Zeile ist unter teurer Lage startbar, eine andere nicht —
    /// `runnable` zählt genau die, die es wirklich könnte.
    @Test func runnableCountsOnlyWhatCouldActuallyStart() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        _ = try await makeQueued(registry, streamID: "wifi-only", allowsCellular: false)
        _ = try await makeQueued(registry, streamID: "cellular-ok", allowsCellular: true)

        let outcome = try await registry.claimNextRunnable(networkClass: .expensive)

        // Die mobilfunkfähige Zeile wird beansprucht — der Ausgang ist kein Leerlauf.
        let claimed = try #require(outcome.claimedRow)
        #expect(claimed.allowsCellular)
    }

    /// **Der belegte Platz nennt den Zustand, der ihn hält.** „Es läuft schon etwas" und „es gibt
    /// nichts zu tun" sahen bisher gleich aus.
    @Test func anOccupiedSlotNamesTheStatusHoldingIt() async throws {
        let registry = DownloadRegistry(modelContainer: try makeDownloadContainer())
        _ = try await makeQueued(registry, streamID: "movie-1")
        let second = try await makeQueued(registry, streamID: "movie-2")
        let first = try #require(
            try await registry.claimNextRunnable(networkClass: .unrestricted).claimedRow
        )

        let outcome = try await registry.claimNextRunnable(networkClass: .unrestricted)

        #expect(outcome.idleReason == .slotOccupied)
        let shape = try #require(outcome.idleShape)
        // Die Zeile selbst hält den Platz, nicht ein gehaltener Altversuch.
        #expect(shape.occupied == .row(.preparing))
        // Die zweite Zeile wartet weiterhin und wird auch so gezählt.
        #expect(shape.queued == 1)
        #expect(shape.runnable == 1)
        #expect(try await registry.download(id: second.id)?.status == .queued)

        // Und in `downloading` nennt die Auskunft eben diesen Zustand.
        let attempt = try #require(first.currentAttemptID)
        _ = try await registry.apply(
            .taskStarted(attemptID: attempt, expectedByteCount: nil), to: first.id
        )
        let running = try await registry.claimNextRunnable(networkClass: .unrestricted)
        #expect(running.idleShape?.occupied == .row(.downloading))
    }

    /// Eine wartende Zeile ohne Quelle zählt als wartend, aber **nicht** als startbar — sie ist
    /// gerade dabei, sichtbar zu scheitern. `runnable` soll sagen, was tatsächlich starten könnte.
    @Test func aSourcelessRowCountsAsQueuedButNotAsRunnable() async throws {
        let container = try makeDownloadContainer()
        let context = ModelContext(container)
        // Die Quelle fällt nachträglich weg — genau der Fall, den die Auswahl abfangen muss.
        let orphan = insertOfflineDownload(in: context, streamID: "orphan", sourceID: nil)
        try context.save()
        let registry = DownloadRegistry(modelContainer: container)

        let outcome = try await registry.claimNextRunnable(networkClass: .unrestricted)

        #expect(outcome.idleReason == .noneRunnable)
        let shape = try #require(outcome.idleShape)
        #expect(shape.queued == 1)
        #expect(shape.runnable == 0)
        // Und sie ist im selben Durchlauf sichtbar gescheitert, statt die Auswahl erneut zu
        // beschäftigen.
        #expect(try await registry.download(id: orphan.id)?.status == .failed)
    }

    /// **`claimThrew` behauptet kein gescheitertes Lesen**. Die Auswahl wirft beim
    /// Lesen ebenso wie beim Schreiben; ein Name, der sich auf eine der beiden festlegt, widerspräche
    /// der `dl-writeFailed`-Zeile, die ein Schreibfehler im selben Moment hinterlässt.
    @Test func theThrowingOutcomeDoesNotClaimAReadFailure() {
        #expect(DownloadQueueIdleReason.claimThrew.rawValue == "claimThrew")
        #expect(!DownloadQueueIdleReason.claimThrew.rawValue.lowercased().contains("read"))
        #expect(!DownloadQueueIdleReason.claimThrew.rawValue.lowercased().contains("write"))
    }

    /// Jeder Grund trägt eine eigene, feldstrukturtaugliche Kennung — sonst wären sie am Gerät
    /// nicht auseinanderzuhalten.
    @Test func everyReasonHasItsOwnUsableToken() {
        let reasons: [DownloadQueueIdleReason] = [
            .notReady, .netUnknown, .slotOccupied, .noneQueued, .noneRunnable,
            .claimThrew, .claimRejected
        ]
        #expect(Set(reasons.map(\.rawValue)).count == reasons.count)
        for reason in reasons {
            #expect(!reason.rawValue.isEmpty)
            #expect(!reason.rawValue.contains(" "))
            #expect(!reason.rawValue.contains("="))
        }
    }
}
