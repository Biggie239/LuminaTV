import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Drosselschutz vor der Anbieter-Kette und seine End-zu-Ende-Nachweise (B-719 PR 1).
///
/// **Warum ein eigener Typschnitt** (SwiftLint-Schwelle für Datei- und Typlänge, dasselbe Muster
/// wie `DownloadHealingEpochGenerationTests` neben `DownloadHealingBudgetTests`): Dort stehen die
/// reinen `DownloadHealingEpoch`-Einheitstests ohne Harness — hier die Ende-zu-Ende-Nachweise, die
/// einen echten Coordinator-Lauf brauchen: der B-739-Requeue (Test 3 aus dem Plan), die
/// Fähigkeitsprüfung vor der Kette (Test 5) und die Epochen-Rotation (Test 6).
@Suite struct DownloadHealingDrosselTests {

    private let redirectTarget = "http://203.0.113.7:15001/stream/1.mkv"
    private let synthesizedHost = "64:ff9b::cb00:7107"

    @Test func aSilentSynthesizedAttemptRequeuesIntoADirectSecondStart() async throws {
        // **B-739 bleibt gültig.** Der erste, geheilte Versuch bleibt stumm; die Zeile bekommt in
        // dieser Epoche keinen zweiten Heilweg (Deckel ①) und startet stattdessen direkt.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers(
            [DownloadRedirectProbe(statusCode: 302, location: redirectTarget)],
            fallback: DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        )
        await harness.synthesizer.setResult(synthesizedHost)

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Der erste Start läuft übersetzt") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.cellularSynthesized && snapshot.status == .downloading
        }
        let synthesizedAttempt = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        await harness.deadlines.fire()

        await waitUntil("Der zweite Start läuft direkt") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .downloading
                && snapshot.currentAttemptID != synthesizedAttempt
                && snapshot.cellularSynthesized == false
        }
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.contains(synthesizedAttempt))
        #expect(await harness.transport.begunAttempts.count == 2)
        // Nur EIN Prehop — die zweite (direkte) Zeile hat keine zweite Kette ausgelöst, weil ihr
        // eigener Heilversuch (Deckel ①) schon verbraucht ist, bevor sie erneut fragen könnte.
        #expect(await harness.redirects.probedURLs.count == 1)
    }

    // MARK: - Test 5 (Plan): Der Drosselschutz vor der Kette

    @Test func rowsOfASourceWithoutNAT64NeverReachTheProvider() async throws {
        // **N Zeilen einer Quelle ohne NAT64 → die Fähigkeitsprüfung fragt genau EINMAL je Epoche,
        // die Anbieterkette NIE.** Das ist der eigentliche Ersatz für den Sofort-Widerruf des
        // Merkers (B-664): Ein Netz ohne NAT64-Präfix kostet die ganze Warteschlange zusammen genau
        // eine lokale Auflösung.
        let harness = try DownloadHarness()
        await harness.synthesizer.setNAT64Capable(false)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        await harness.coordinator.networkClassChanged(.expensive)

        var previous: UUID?
        for index in 0..<3 {
            let row = try await harness.enqueue(
                streamID: "row-\(index)", sourceID: sourceID, allowsCellular: true
            )
            // **Erst den Platz freigeben, dann auf den nächsten Start warten** — in dieser
            // Reihenfolge, nicht umgekehrt: Es läuft nur ein Transfer gleichzeitig, und solange die
            // vorherige Zeile ihn hält, KANN die neue nicht anlaufen. Umgekehrt wartete der Test
            // auf einen Start, den er selbst blockiert. Ein Inhaltsproblem beendet terminal, ohne
            // ins Warten zu führen.
            if let previous {
                let attempt = try #require(try await harness.snapshot(previous)?.currentAttemptID)
                harness.transport.emit(.transferFailed(attemptID: attempt, reason: .notMedia))
                await waitUntil("Vorherige Zeile ist beendet") {
                    (try? await harness.snapshot(previous))?.status == .failed
                }
            }
            await harness.coordinator.schedulePass()
            await waitUntil("Zeile \(index) läuft direkt") {
                (try? await harness.snapshot(row.id))?.status == .downloading
            }
            #expect(try await harness.snapshot(row.id)?.cellularSynthesized == false)
            previous = row.id
        }

        #expect(await harness.synthesizer.capabilityQueries == 1)
        #expect(await harness.redirects.probedURLs.isEmpty)
    }

    @Test func aSourceSpecificFailureCapsFurtherChainsForThatSourceInThisEpoch() async throws {
        // **Mit NAT64 und quellenspezifischem Fehlausgang → höchstens EINE Kette je (Quelle,
        // Epoche).** Der Anbieter leitet gar nicht weiter — kein NAT64-Problem, sondern eine
        // Eigenschaft der Quelle. Eine zweite Zeile derselben Quelle darf davon nicht neu lernen
        // müssen: Sie startet ohne eigene Kette direkt.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers(
            [], fallback: DownloadRedirectProbe(statusCode: 200, location: nil)
        )
        let first = try await harness.enqueue(
            streamID: "eins", sourceID: sourceID, allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Die erste Zeile läuft direkt") {
            (try? await harness.snapshot(first.id))?.status == .downloading
        }
        #expect(await harness.redirects.probedURLs.count == 1)

        let firstAttempt = try #require(try await harness.snapshot(first.id)?.currentAttemptID)
        harness.transport.emit(.transferFailed(attemptID: firstAttempt, reason: .notMedia))
        await waitUntil("Die erste Zeile ist beendet") {
            (try? await harness.snapshot(first.id))?.status == .failed
        }

        let second = try await harness.enqueue(
            streamID: "zwei", sourceID: sourceID, allowsCellular: true
        )
        await harness.coordinator.schedulePass()
        await waitUntil("Die zweite Zeile läuft ohne eigene Kette direkt") {
            (try? await harness.snapshot(second.id))?.status == .downloading
        }
        #expect(try await harness.snapshot(second.id)?.cellularSynthesized == false)
        // Keine zweite Vorauflösung — das Negativ-Urteil aus der ersten Kette hat die zweite
        // verhindert.
        #expect(await harness.redirects.probedURLs.count == 1)
    }

    // MARK: - Test 6 (Plan): Die Epochen-Rotation verwirft beide neuen Urteile

    @Test func aNetworkChangeDiscardsTheCapabilityCache() async throws {
        let harness = try DownloadHarness()
        await harness.synthesizer.setNAT64Capable(false)
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Die Zeile läuft direkt — keine Fähigkeit in dieser Epoche") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        #expect(await harness.synthesizer.capabilityQueries == 1)

        // **Den Transfer-Platz freigeben, bevor die zweite Zeile erwartet wird** — es läuft nur
        // ein Transfer gleichzeitig; solange die erste Zeile ihn hält, kann die zweite gar nicht
        // anlaufen, und der Test wartete auf einen Start, den er selbst blockiert.
        let ersterVersuch = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        harness.transport.emit(.transferFailed(attemptID: ersterVersuch, reason: .notMedia))
        await waitUntil("Die erste Zeile ist beendet") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }

        // Die Netzklasse wechselt zweimal — eine neue Epoche entsteht, das alte Urteil fällt an
        // ihrer Tür.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)

        let second = try await harness.enqueue(streamID: "zwei", allowsCellular: true)
        await harness.coordinator.schedulePass()
        await waitUntil("Die neue Epoche ermittelt die Fähigkeit frisch und heilt") {
            (try? await harness.snapshot(second.id))?.cellularSynthesized == true
        }
        // Zwei Ermittlungen insgesamt — eine je Epoche, nicht eine für den ganzen Lauf.
        #expect(await harness.synthesizer.capabilityQueries == 2)
    }

    @Test func aNetworkChangeDiscardsTheNegativeVerdict() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let sourceID = UUID()
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers(
            [], fallback: DownloadRedirectProbe(statusCode: 200, location: nil)
        )
        let first = try await harness.enqueue(
            streamID: "eins", sourceID: sourceID, allowsCellular: true
        )
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Die erste Zeile läuft direkt — Negativ-Urteil entsteht") {
            (try? await harness.snapshot(first.id))?.status == .downloading
        }
        #expect(await harness.redirects.probedURLs.count == 1)

        let firstAttempt = try #require(try await harness.snapshot(first.id)?.currentAttemptID)
        harness.transport.emit(.transferFailed(attemptID: firstAttempt, reason: .notMedia))
        await waitUntil("Die erste Zeile ist beendet") {
            (try? await harness.snapshot(first.id))?.status == .failed
        }

        // Die Netzklasse wechselt zweimal — die neue Epoche kennt das Negativ-Urteil der alten
        // Quelle nicht mehr und lässt eine frische Kette zu.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.coordinator.networkClassChanged(.expensive)
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)

        let second = try await harness.enqueue(
            streamID: "zwei", sourceID: sourceID, allowsCellular: true
        )
        await harness.coordinator.schedulePass()
        await waitUntil("Die zweite Zeile heilt in der neuen Epoche") {
            (try? await harness.snapshot(second.id))?.cellularSynthesized == true
        }
        // Zwei Ketten insgesamt — eine je Epoche für dieselbe Quelle.
        #expect(await harness.redirects.probedURLs.count == 2)
    }
}
