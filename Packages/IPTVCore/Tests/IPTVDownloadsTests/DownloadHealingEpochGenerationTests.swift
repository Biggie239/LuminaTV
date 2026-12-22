import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// **Die Epoche über Wartepunkte hinweg** (B-676 PR B).
///
/// Dreimal in Folge trat hier dieselbe Fehlerklasse auf: Ein Vermerk entsteht aus einer
/// Beobachtung, zwischen beiden liegt ein Wartepunkt, und die Welt, über die der Vermerk etwas
/// behauptet, gibt es dann nicht mehr. Diese Suite prüft die beiden Antworten darauf — die
/// generationsprüfende Tür und die Regel, dass ein Fakt erst am Punkt seines Beweises entsteht.
///
/// Eigener Typschnitt neben `DownloadHealingBudgetTests`: Dort geht es um den Deckel, hier um die
/// Zeit.
@Suite struct DownloadHealingEpochGenerationTests {

    private let redirectTarget = "http://203.0.113.7:15001/stream/1.mkv"
    private let synthesizedHost = "64:ff9b::cb00:7107"

    @Test func aNetworkFlipDuringSynthesisDiscardsTheResultAndStartsRaw() async throws {
        // **Der Fall, den die Netzklasse allein nicht sieht**: `teuer → frei → teuer`.
        // Am Ende steht wieder dieselbe Klasse, und jede Prüfung, die nur sie vergleicht, winkt
        // durch — obwohl die synthetisierte Adresse aus dem verlassenen Netz stammt und dort tot
        // ist. Sie zu starten hieße, den stummen Hänger neu zu erzeugen, gegen den dieser ganze
        // Weg gebaut wurde.
        //
        // **Seit B-719 PR 1 ohne rohen Vorlauf:** Der erste Start selbst nimmt schon den Heilweg —
        // der Netzwechsel passiert also mitten in diesem ersten Versuch, nicht mehr nach einem
        // vorausgegangenen Fristablauf.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)
        let coordinator = harness.coordinator
        await harness.synthesizer.setDuringCall {
            await coordinator.networkClassChanged(.unrestricted)
            await coordinator.networkClassChanged(.expensive)
        }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Der Heilweg ist gelaufen") {
            await harness.synthesizer.requestedLiterals.isEmpty == false
        }

        // Die Zeile läuft — aber **roh**. Das ist die richtige Auskunft: Das rohe Ziel gilt in
        // jedem Netz, und die neue Epoche hat für diese Zeile noch nichts bezahlt.
        await waitUntil("Die Zeile läuft mit ihrem Rohversuch") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.cellularSynthesized == false)
        #expect(running.cellularStalled == false)
        // Und die neue Epoche ist unbelastet: Kein Vermerk aus dem alten Netz hat sie erreicht.
        #expect(await harness.coordinator.healingEpochTrackedRows == 0)
    }

    @Test func bytesThatDisproveTheDeadlineLeaveNoHealingMarker() async throws {
        // **Ein Fakt entsteht am Punkt seines Beweises**. Kommt das erste Byte
        // zwischen der Vorprüfung und dem Abbruch, ist die Zurückstellung widerlegt und der
        // Rohversuch dieser Zeile hat sehr wohl geliefert. Ein Vermerk „Rohversuch verbraucht"
        // wäre dann schlicht falsch: Ein späterer Anlauf in derselben Epoche überspränge seinen
        // Rohversuch und könnte fälschlich im Warten auf WLAN landen.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Roher Mobilfunk-Versuch läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        // Die Vorprüfung sieht null, der Abbruch sieht Bytes — genau das Rennen, um das es geht.
        await harness.transport.setBytesArrivingAfterFirstQuery(4_096, for: attemptID)
        await harness.deadlines.fire()

        await waitUntil("Die Zurückstellung ist zurückgenommen") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.currentAttemptID == attemptID)
        #expect(running.cellularStalled == false)
        // Der Beleg: Die Epoche führt diese Zeile überhaupt nicht. Nichts zurückzurollen ist
        // besser als etwas zurückzurollen — die drei widerlegenden Zweige müssten sonst jeder für
        // sich daran denken, und zwei von ihnen hatten es vergessen.
        #expect(await harness.coordinator.healingEpochTrackedRows == 0)
    }
}
