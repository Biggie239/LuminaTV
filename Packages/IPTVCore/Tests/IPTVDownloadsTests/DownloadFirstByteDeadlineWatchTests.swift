import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Erste-Byte-Frist und ihr sichtbarer Rückfall (B-676, PR A).
///
/// **Was hier bewiesen werden muss, und warum genau das:** Am Gerät ist belegt, dass der
/// Hintergrunddienst im NAT64-Mobilfunknetz eine IPv4-Literal-Adresse nie verbindet — kein Paket
/// erreicht die Gegenstelle, kein Ereignis erreicht die App, und ohne Frist steht die Zeile bis zur
/// 24-Stunden-Grenze aus B-682 auf „lädt". Die Frist macht daraus nach rund einer Minute eine
/// ehrliche Auskunft.
///
/// Die drei Zusagen, die jede für sich schiefgehen können: Die Überwachung hängt am **Versuch**
/// (nicht an „läuft gerade etwas?"), sie gilt **nur** der Mobilfunk-Sitzung unter teurer Netzlage,
/// und ihr Ablauf darf die Zeile nicht in eine Schleife aus sofortigem Neustart schicken.
///
/// **Die negativen Zusagen sind hier beweisbar, nicht nur wahrscheinlich:** `deadlines.fire()`
/// kehrt erst zurück, wenn die Behandlung der abgelaufenen Frist vollständig durch ist. Ein
/// zeitbasiertes Abwarten war in diesem Projekt schon einmal eine teure Flackerquelle (B-610).
///
/// Die Regelseite — Übergänge, Marke, Auswahl — steht in `DownloadFirstByteDeadlineRuleTests`.
@Suite struct DownloadFirstByteDeadlineWatchTests {

    @Test func theDeadlineTurnsAStalledCellularTransferIntoAVisibleWait() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        #expect(harness.deadlines.armedCount == 1)

        await harness.deadlines.fire()

        await waitUntil("Zeile wartet sichtbar auf WLAN") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .queued && snapshot.cellularStalled
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        #expect(waiting.currentAttemptID != nil)
        #expect(await harness.transport.cancelledAttempts == [attemptID])
        // **Kein Neustart-Karussell:** Die Zeile ist auf dem teuren Pfad nicht mehr startbar, der
        // Scheduler läuft nach dem Abbruch also ins Leere statt in den nächsten Versuch.
        #expect(await harness.transport.begunAttempts == [attemptID])
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func theWiFiSessionCarriesNoFirstByteDeadline() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: false)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("WLAN-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        // Im WLAN gilt die 24-Stunden-Frist aus B-682, nicht diese hier: Ein großer Film über eine
        // schwache Leitung darf lange brauchen, ohne nach einer Minute abgeschnitten zu werden.
        #expect(harness.deadlines.armedCount == 0)
    }

    @Test func aCellularSessionOnAnUnrestrictedPathCarriesNoDeadline() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Transfer läuft im WLAN") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        // Die Freigabe für Mobilfunk allein begründet die Frist nicht — die Netzlage tut es.
        #expect(harness.deadlines.armedCount == 0)
    }

    @Test func theFirstProgressReportDisarmsTheDeadline() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        harness.transport.emit(
            .progressed(attemptID: attemptID, byteCount: 1_000, expectedByteCount: 8_000)
        )
        await waitUntil("Erstes Byte ist verbucht") {
            (try? await harness.snapshot(row.id))?.byteCount == 1_000
        }
        // **Die Erste-Byte-Frist selbst ist mit der ersten Meldung erloschen** — aber ihr
        // Zuschnitt (`pool == .allowsCellular`, `networkClass == .expensive`) ist genau der
        // Zuschnitt, unter dem seit B-735 PR 2 die Fortschritts-Frist übernimmt: Sie schärft mit
        // der Meldung als Basislinie neu. `armedCount` zählt kumulativ und sieht deshalb beide
        // Schärfungen — die gelöschte UND ihre Nachfolgerin.
        #expect(harness.deadlines.armedCount == 2)
        // **Und die eigentliche Zusage dieses Tests bleibt geprüft:** `armedCount` zählt
        // kumulativ und könnte eine gelöschte Frist nicht von einer laufenden unterscheiden.
        // Genau EINE noch scharfe Frist beweist, dass die Erste-Byte-Frist wirklich erloschen ist
        // — ohne diese Zeile bestünde der Test auch, wenn sie stehen geblieben wäre.
        #expect(harness.deadlines.pendingCount == 1)
        // Der Transfer liefert weiter: Die Fortschritts-Frist sieht beim Ablauf gewachsene Bytes
        // und rearmiert, statt zurückzustellen — dieselbe Zusage wie zuvor, nur durch die neue
        // Wache getragen.
        await harness.transport.setReceivedByteCount(2_000, for: attemptID)
        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.status == .downloading)
        #expect(running.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    @Test func aTransferThatHasReceivedBytesSurvivesItsExpiredDeadline() async throws {
        // **Der Suspendierungsfall**: Der Systemdienst lädt weiter, während die App
        // schläft. Beim Fortsetzen liegen die Fortschrittsmeldungen noch unverarbeitet im Strom,
        // und die Frist läuft sofort ab — sie darf daraus nicht „kein Byte" folgern. Hier ist die
        // Meldung bewusst NICHT eingespeist: Nur die Rückfrage beim Transport rettet den Transfer.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        await harness.transport.setReceivedByteCount(4_096, for: attemptID)

        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.status == .downloading)
        #expect(running.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    @Test func aByteArrivingBetweenTheCheckAndTheCancellationWithdrawsTheStall() async throws {
        // **Das Rennen, das kein Vorab-Check schließen kann:** Zwischen der Prüfung und dem
        // Abbruch liegen zwei Registry-Aufrufe. Trifft das erste Byte dort ein, darf der Transfer
        // nicht sterben — deshalb liest der Transport den Byte-Stand und bricht im selben Zug ab.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let attemptID = try #require(try await harness.snapshot(row.id)?.currentAttemptID)
        // Die Vorprüfung sieht null, der Abbruch sieht Bytes.
        await harness.transport.setBytesArrivingAfterFirstQuery(2_048, for: attemptID)

        await harness.deadlines.fire()

        await waitUntil("Der Transfer ist wiederbelebt") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.currentAttemptID == attemptID)
        // Die Marke ist widerlegt — Bytes auf dem teuren Pfad sind genau ihr Gegenbeweis.
        #expect(running.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }

    @Test func aNetworkFlipWhileTheTaskIsBeingCreatedStillArmsTheDeadline() async throws {
        // **Das Fenster auf der Scharfstell-Seite:** Zwischen der geplanten Netzklasse am Kopf des
        // Durchlaufs und dem erzeugten Systemauftrag liegt der echte Netzaufruf des Resolvers.
        // Wechselt die Nutzerin in dieser Zeit vom WLAN ins Mobilfunknetz, wäre eine Frist auf der
        // geplanten Klasse nie geschärft worden — und der Transfer liefe genau in den stummen
        // Hänger, für den es sie gibt.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        let gate = TestSignal()
        await harness.transport.setBeginGate(gate)

        async let starting: Void = harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Der Systemauftrag wird gerade erzeugt") {
            await harness.transport.begunAttempts.count == 1
        }
        await harness.coordinator.networkClassChanged(.expensive)
        await gate.open()
        _ = await starting

        await waitUntil("Die Frist ist trotz des Wechsels scharf") {
            harness.deadlines.armedCount >= 1
        }
        let started = try #require(try await harness.snapshot(row.id))
        #expect(
            started.currentAttemptID != nil,
            "Der Versuch muss die Zeile weiter tragen, Zustand war \(started.status.rawValue)"
        )
    }

    @Test func switchingToAnExpensivePathArmsTheDeadlineForTheRunningTransfer() async throws {
        // **Der zweite Anlass**: Der Transfer beginnt im WLAN auf der
        // Mobilfunk-Sitzung und wechselt vor seinem ersten Byte auf Mobilfunk. Die Sitzung darf
        // beides, also läuft er weiter — und trifft dabei genau die Netzlage, für die es die Frist
        // gibt.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Transfer läuft im WLAN") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        #expect(harness.deadlines.armedCount == 0)

        await harness.coordinator.networkClassChanged(.expensive)
        #expect(harness.deadlines.armedCount == 1)

        await harness.deadlines.fire()
        await waitUntil("Zeile wartet sichtbar auf WLAN") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .queued && snapshot.cellularStalled
        }
        try await harness.expectNoStalledOccupiedRows()
    }

    @Test func theDeadlineSparesATransferOnceTheNetworkIsNoLongerExpensive() async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        await waitUntil("Mobilfunk-Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        // Der Auftrag liegt auf der mobilfunkfähigen Sitzung und darf im WLAN weiterlaufen. Ihn
        // jetzt abzubrechen verwürfe einen Transfer, der auf dem neuen Pfad sehr wohl anlaufen kann.
        await harness.coordinator.networkClassChanged(.unrestricted)
        await harness.deadlines.fire()

        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.status == .downloading)
        #expect(running.cellularStalled == false)
        #expect(await harness.transport.cancelledAttempts.isEmpty)
    }
}
