import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Wie lange eine Warte-Marke gelten darf** (B-739, Abnahme 2026-08-26 durchgefallen).
///
/// Eigener Typschnitt neben `DownloadHealingDrosselTests`: Dort steht, **wann** eine Zeile ihr
/// Budget verbraucht — hier, **wann sie es zurückbekommt**. Beides an einer Stelle hätte die Datei
/// über die Längenschwelle getragen, und die zweite Frage ist ohnehin die jüngere.
///
/// **Der gemessene Anlass** (iPhone, Telekom 5G, 2026-08-26): Von drei eingereihten Staffelfolgen
/// blieb genau eine auf „Wartet auf anderes Netz" stehen, während die nächste auf demselben
/// Bildschirm 241,4 von 352,6 MB über dieselbe Mobilfunkverbindung lud. Die Marke war nach den
/// Regeln von B-676/B-719 **verdient** — die Zeile hatte ihren Heilweg und ihren Rohversuch
/// verbraucht. Falsch war nicht ihre Entstehung, sondern ihre Lebensdauer: Zurückgesetzt wird das
/// Budget ausschließlich beim Wechsel der Netzklasse, eine markierte Zeile ist auf dem teuren Pfad
/// nicht wählbar, und gelöscht wird die Marke erst durch einen Start — den es dort nicht mehr geben
/// kann. Auf einem Gerät, das den Abend über im Mobilfunk bleibt, ist das eine Sackgasse.
///
/// **Die entschiedene Regel** (Nutzerentscheid 2026-08-28): *Beweis durch die Nachbarzeile.*
/// Überträgt eine andere Zeile derselben Quelle in derselben Netz-Epoche nachweislich Bytes, ist
/// widerlegt, dass dieses Netz für diese Quelle nichts hergibt — und die wartende Zeile bekommt ihr
/// Budget zurück. Kein Timer und keine geratene Frist: Die Freigabe hängt an einem echten
/// Messwert, nicht an einer Annahme über das Netz.
@Suite struct DownloadStallLifetimeTests {

    private let redirectTarget = "http://203.0.113.7:15001/stream/1.mkv"
    private let synthesizedHost = "64:ff9b::cb00:7107"

    /// Ein Aufbau, in dem der Heilweg für **jede** Zeile glückt — der gemessene Normalfall im
    /// Telekom-Netz: Am 2026-08-28 hat die Synthese in fünf von fünf Starts angeschlagen.
    private func healingHarness() async throws -> DownloadHarness {
        let harness = try DownloadHarness()
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers(
            [DownloadRedirectProbe(statusCode: 302, location: redirectTarget)],
            fallback: DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        )
        await harness.synthesizer.setResult(synthesizedHost)
        return harness
    }

    /// Reicht eine Zeile **mitten im Lauf** nach — über den Produktionsweg, nicht am Koordinator
    /// vorbei. `registry.enqueue` allein weckt den Scheduler nicht; im Betrieb tut das
    /// `requestDownload`, und genau diesen Weg nimmt eine Nutzerin, die die nächste Folge antippt.
    @discardableResult
    private func request(
        _ harness: DownloadHarness, streamID: String, sourceID: UUID
    ) async throws -> DownloadSnapshot {
        await harness.sources.register(sourceID)
        return try await harness.coordinator.requestDownload(
            DownloadRequest(
                streamID: streamID, sourceID: sourceID, kind: .vod, displayTitle: streamID,
                containerExtension: "mp4", allowsCellular: true
            )
        )
    }

    /// Fährt eine Zeile durch ihr volles Budget: geheilter Anlauf stumm, Rohversuch stumm — danach
    /// wartet sie sichtbar. Das ist der Zustand, den die Abnahme am Gerät gezeigt hat.
    private func spendBudget(
        _ harness: DownloadHarness, row: DownloadSnapshot,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        await waitUntil("Der geheilte Anlauf läuft", sourceLocation: sourceLocation) {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.cellularSynthesized && snapshot.status == .downloading
        }
        await harness.deadlines.fire()

        await waitUntil("Der Rohversuch läuft", sourceLocation: sourceLocation) {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .downloading && snapshot.cellularSynthesized == false
        }
        // Zwischenprüfung, ohne die der Test zu wenig verspräche: Nach dem stummen Heilweg allein
        // darf noch KEINE Marke stehen — das ist die Zusage aus B-739 PR 1, und sie gilt weiter.
        #expect(
            try await harness.snapshot(row.id)?.cellularStalled == false,
            sourceLocation: sourceLocation
        )
        await harness.deadlines.fire()

        await waitUntil("Die Zeile wartet sichtbar", sourceLocation: sourceLocation) {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .queued && snapshot.cellularStalled
        }
    }

    /// Lässt eine Zeile im selben Netz nachweislich Bytes übertragen und gibt danach den einen
    /// Transfer-Platz wieder frei — sonst käme die wartende Zeile nie an die Reihe.
    private func proveNetworkThenFreeTheSlot(
        _ harness: DownloadHarness, row: DownloadSnapshot,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        await waitUntil("Die Nachbarzeile lädt", sourceLocation: sourceLocation) {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attempt = try #require(
            try await harness.snapshot(row.id)?.currentAttemptID, sourceLocation: sourceLocation
        )
        harness.transport.emit(.progressed(
            attemptID: attempt, byteCount: DownloadPolicy.progressDisplayDelta,
            expectedByteCount: 352_600_000
        ))
        await waitUntil("Die Bytes sind verbucht", sourceLocation: sourceLocation) {
            (try? await harness.snapshot(row.id))?.byteCount ?? 0 > 0
        }
        _ = await harness.coordinator.cancel(id: row.id)
        await waitUntil("Der Transfer-Platz ist frei", sourceLocation: sourceLocation) {
            (try? await harness.snapshot(row.id))?.status != .downloading
        }
    }

    // MARK: - Der gemessene Fall

    @Test func aSiblingThatTransfersBytesGivesTheWaitingRowItsBudgetBack() async throws {
        let harness = try await healingHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // Eine Quelle, zwei Folgen — genau der Aufbau der durchgefallenen Abnahme.
        let source = UUID()
        let wartende = try await harness.enqueue(
            streamID: "folge-5", sourceID: source, allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        try await spendBudget(harness, row: wartende)

        // Die Nachbarzeile kommt erst jetzt dazu: So ist sicher, dass die Auswahl sie nimmt und
        // nicht die wartende — und der Beweis entsteht nach der Marke, nicht vor ihr.
        let nachbarin = try await request(harness, streamID: "folge-6", sourceID: source)
        try await proveNetworkThenFreeTheSlot(harness, row: nachbarin)

        // **Der Kern:** Dieselbe Quelle überträgt in derselben Netz-Epoche. Damit ist die Annahme
        // widerlegt, dieses Netz gebe für diese Zeile nichts her.
        await waitUntil("Die wartende Zeile bekommt ihr Budget zurück") {
            (try? await harness.snapshot(wartende.id))?.cellularStalled == false
        }
        let befreit = try #require(try await harness.snapshot(wartende.id))
        #expect(befreit.cellularStalled == false)
        #expect(
            DownloadPolicy.isRunnable(
                allowsCellular: befreit.allowsCellular, cellularStalled: befreit.cellularStalled,
                on: .expensive
            )
        )
    }

    // MARK: - Die andere Reihenfolge: Beweis zuerst, Marke danach

    @Test func aProofThatArrivedFirstDropsTheMarkAtTheMomentItLands() async throws {
        // **Die zweite der beiden Reihenfolgen, und die am Gerät beobachtete.** Am 2026-08-26 lud
        // Folge 4 zuerst durch — der Beweis lag also längst vor, als Folge 5 ihre Marke bekam.
        // Diesen Fall trägt nicht die Freigabe am Beweis, sondern die Nachbedingung beider
        // Schreibtüren: Die Marke fällt im selben Zug, in dem sie landet. Ohne diesen Test wäre die
        // Hälfte der Regel unbelegt — und eine spätere Vereinfachung der Nachbedingung ließe den
        // Fix stillschweigend auf die andere Reihenfolge zusammenschrumpfen.
        let harness = try await healingHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let source = UUID()
        // ① Zuerst der Beweis: die erste Folge derselben Quelle liefert Bytes.
        let beweisende = try await harness.enqueue(
            streamID: "folge-4", sourceID: source, allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        try await proveNetworkThenFreeTheSlot(harness, row: beweisende)

        // ② Erst danach reiht die Nutzerin die nächste Folge ein.
        let wartende = try await request(harness, streamID: "folge-5", sourceID: source)

        // Ihr geheilter Anlauf bleibt stumm …
        await waitUntil("Der geheilte Anlauf läuft") {
            guard let snapshot = try? await harness.snapshot(wartende.id) else { return false }
            return snapshot.cellularSynthesized && snapshot.status == .downloading
        }
        await harness.deadlines.fire()

        // … und ihr Rohversuch ebenfalls. Damit ist ihr Budget verbraucht und die Marke **verdient**.
        await waitUntil("Der Rohversuch läuft") {
            guard let snapshot = try? await harness.snapshot(wartende.id) else { return false }
            return snapshot.status == .downloading && snapshot.cellularSynthesized == false
        }
        let roherVersuch = try #require(try await harness.snapshot(wartende.id)?.currentAttemptID)
        await harness.deadlines.fire()

        // ③ Sie bleibt trotzdem nicht sichtbar wartend: Der Beweis lag vor, die Marke fällt beim
        // Landen, und die Zeile läuft direkt wieder an — mit einem NEUEN, rohen Versuch.
        await waitUntil("Die verdiente Marke ist beim Landen zurückgenommen worden") {
            guard let snapshot = try? await harness.snapshot(wartende.id) else { return false }
            return snapshot.cellularStalled == false
                && snapshot.status == .downloading
                && snapshot.cellularSynthesized == false
                && snapshot.currentAttemptID != roherVersuch
        }
        let neugestartet = try #require(try await harness.snapshot(wartende.id))
        #expect(neugestartet.cellularStalled == false)
        #expect(neugestartet.cellularSynthesized == false)

        // **Und der Wiedereinstieg kostet den Anbieter nichts** (B-664): genau zwei
        // Vorauflösungen — je eine für den ersten Heilweg der beiden Zeilen. Der rohe Neustart hat
        // keine dritte ausgelöst.
        #expect(await harness.redirects.probedURLs.count == 2)
        // **Bewusst OHNE `expectNoStalledOccupiedRows`:** Diese Prüfung verlangt, dass zu jeder
        // belegenden Zeile ein LEBENDER Auftrag in der Auftragsliste des Transports steht — und
        // die füllt im Test nur, wer sie ausdrücklich setzt. Dieser Test endet absichtlich mit
        // einem laufenden Transfer; die Prüfung schlüge hier also aus einem Aufbaugrund an und
        // nicht wegen des Verhaltens. Sie gehört ans Ende von Tests, die den Koordinator zur Ruhe
        // kommen lassen.
    }

    // MARK: - Die Gegenprobe: keine Schleife

    @Test func theProofReleasesAWaitingRowOnlyOncePerEpoch() async throws {
        // **Ohne diese Grenze wäre die Regel ein Karussell** (die Fehlerklasse aus B-664): In einer
        // Staffel beweist jede weitere Folge das Netz erneut. Würde jeder dieser Beweise die Marke
        // lösen, liefe die wartende Zeile in eine Endlosreihe stummer Minuten — und jede davon
        // kostet eine Anbieterkette. Ein Beweis je Zeile und Netz-Epoche, mehr nicht.
        let harness = try await healingHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let source = UUID()
        let wartende = try await harness.enqueue(
            streamID: "folge-5", sourceID: source, allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        try await spendBudget(harness, row: wartende)

        let ersteNachbarin = try await request(harness, streamID: "folge-6", sourceID: source)
        try await proveNetworkThenFreeTheSlot(harness, row: ersteNachbarin)
        await waitUntil("Die wartende Zeile ist einmal befreit") {
            (try? await harness.snapshot(wartende.id))?.cellularStalled == false
        }

        // **Der Wiedereinstieg ist ROH** — der Heilweg bleibt verbraucht. Das ist die dritte
        // Grenze der Regel und der Grund, warum ein Beweis den Anbieter nichts kostet.
        await waitUntil("Der zurückgegebene Start läuft, und zwar direkt") {
            guard let snapshot = try? await harness.snapshot(wartende.id) else { return false }
            return snapshot.status == .downloading && snapshot.cellularSynthesized == false
        }
        // Auch dieser Anlauf bleibt stumm — die Zeile wartet wieder, jetzt endgültig für diese
        // Epoche.
        await harness.deadlines.fire()
        await waitUntil("Sie wartet wieder") {
            guard let snapshot = try? await harness.snapshot(wartende.id) else { return false }
            return snapshot.status == .queued && snapshot.cellularStalled
        }

        // Eine zweite Nachbarzeile beweist das Netz erneut. Das darf jetzt NICHTS mehr bewirken.
        let zweiteNachbarin = try await request(harness, streamID: "folge-7", sourceID: source)
        try await proveNetworkThenFreeTheSlot(harness, row: zweiteNachbarin)

        #expect(try await harness.snapshot(wartende.id)?.cellularStalled == true)
        // **Null zusätzliche Anbieteranfragen durch den Wiedereinstieg** (B-664): genau drei
        // Vorauflösungen — je eine für den ersten Heilweg der wartenden Zeile und der beiden
        // Nachbarinnen. Der rohe Wiedereinstieg hat keine vierte ausgelöst.
        #expect(await harness.redirects.probedURLs.count == 3)
    }

    // MARK: - Die zweite Gegenprobe: der Beweis gehört seiner Quelle

    @Test func aProofFromAnotherSourceLeavesTheWaitingRowAlone() async throws {
        // **Der Beweis ist eine Aussage über (Netz, Quelle), nicht über das Netz allein.** Ein
        // Anbieter kann im selben Mobilfunknetz erreichbar sein, während ein zweiter klemmt — die
        // Synthese ist genau deshalb je Quelle gedeckelt (B-719 PR 1, ②). Eine fremde Quelle als
        // Freibrief zu nehmen, schickte die wartende Zeile in dieselbe stumme Minute zurück, gegen
        // die die Marke angetreten ist.
        let harness = try await healingHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let wartende = try await harness.enqueue(
            streamID: "folge-5", sourceID: UUID(), allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        try await spendBudget(harness, row: wartende)

        let fremde = try await request(harness, streamID: "anderer-film", sourceID: UUID())
        try await proveNetworkThenFreeTheSlot(harness, row: fremde)

        #expect(try await harness.snapshot(wartende.id)?.cellularStalled == true)
    }
}
