import Foundation
import Testing
@testable import IPTVMetadata

/// Der Zusammenschluss gleichzeitiger Nachschläge (B-660).
///
/// Zwei Zusagen tragen diese Suite, und sie ziehen in verschiedene Richtungen. Erstens: **Nach
/// `await run(...)` ist die Arbeit für diesen Schlüssel getan** — sonst läse der Download-Weg ein
/// leeres Ergebnis und brennte das Anbieterbild dauerhaft ein. Zweitens: **Ein abgebrochener
/// Aufrufer bricht seine Arbeit wirklich ab** — sonst liefen weggescrollte Raster-Felder weiter und
/// belegten Plätze der TMDB-Drossel.
@Suite @MainActor struct ArtworkSingleFlightTests {

    /// Ein Tor, das einen Durchgang anhält, bis der Test ihn freigibt. Mit Fortsetzung statt mit
    /// Warten auf Zeit — ein zeitbasierter Ersatz war in diesem Projekt schon einmal eine teure
    /// Flackerquelle.
    @MainActor
    private final class Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            let pending = waiters
            waiters = []
            for waiter in pending { waiter.resume() }
        }
    }

    /// **Der Prüfhebel ist, dass der zweite Aufrufer NICHT zurückkehrt, solange der erste hängt.**
    ///
    /// Die naheliegende Fassung — hinterher schauen, ob das Ergebnis da ist — prüft nichts: Wer
    /// zuvor auf den ersten Durchgang wartet, sieht das Ergebnis auch dann, wenn der zweite Aufruf
    /// längst leer zurückgekehrt war. Sie lief an der kaputten Variante grün; diese hier fällt
    /// (beides nachgemessen).
    @Test func theSecondCallerDoesNotReturnWhileTheFirstIsStillRunning() async {
        let flight = ArtworkSingleFlight<String>()
        let gate = Gate()
        var ergebnis: String?
        var laeufe = 0
        var zweiterKehrteZurueck = false

        var eigentuemerErgebnis: ArtworkSingleFlightResult?
        var mitwartenderErgebnis: ArtworkSingleFlightResult?
        let erster = Task { @MainActor in
            eigentuemerErgebnis = await flight.run("film|a") {
                laeufe += 1
                await gate.wait()
                ergebnis = "/a.jpg"
            }
        }
        // Warten, bis der erste Durchgang wirklich im Tor steht — sonst prüfte der Test ein Rennen.
        while flight.runningCount == 0 { await Task.yield() }

        let zweiter = Task { @MainActor in
            mitwartenderErgebnis = await flight.run("film|a") { laeufe += 1 }
            zweiterKehrteZurueck = true
        }
        for _ in 0..<200 { await Task.yield() }

        #expect(
            !zweiterKehrteZurueck,
            "Der zweite Aufrufer kehrte zurück, während der erste noch lief — er läse ein leeres Ergebnis."
        )

        gate.open()
        await erster.value
        await zweiter.value

        #expect(laeufe == 1, "Die Arbeit lief zweimal statt einmal.")
        #expect(ergebnis == "/a.jpg")
        #expect(eigentuemerErgebnis == ArtworkSingleFlightResult(didWork: true, didWait: false))
        #expect(mitwartenderErgebnis?.didWork == false)
        #expect(mitwartenderErgebnis?.didWait == true)
        #expect(mitwartenderErgebnis?.waitEnded != nil)
    }

    /// **Der Abbruch des Aufrufers erreicht die Arbeit**.
    ///
    /// Vorher lief sie in einem eigenen, unstrukturierten Auftrag — der erbt keinen Abbruch. Ein
    /// weggescrolltes Raster-Feld hätte seinen Nachschlag weiterlaufen lassen und dabei einen Platz
    /// der TMDB-Drossel belegt, obwohl niemand mehr auf das Bild wartet.
    @Test func cancellingTheCallerCancelsTheWork() async {
        let flight = ArtworkSingleFlight<String>()
        let gate = Gate()
        var sahAbbruch = false

        let laufend = Task { @MainActor in
            _ = await flight.run("film|a") {
                await gate.wait()
                sahAbbruch = Task.isCancelled
            }
        }
        while flight.runningCount == 0 { await Task.yield() }

        laufend.cancel()
        gate.open()
        await laufend.value

        #expect(sahAbbruch, "Die Arbeit hat den Abbruch ihres Aufrufers nicht gesehen.")
    }

    /// **Ein abgebrochener Eigentümer lässt die Wartenden nicht mit leeren Händen stehen.**
    ///
    /// Er kehrt genauso zurück wie ein erfolgreicher — ohne die Auskunft, dass er nichts getan hat,
    /// glaubte ihm der Wartende und läse `nil`. Genau der Fall, den die erste Runde behoben hat,
    /// nur eben über den Abbruch statt über die frühe Rückkehr.
    @Test func aWaiterRedoesTheWorkWhenTheOwnerWasCancelled() async throws {
        let flight = ArtworkSingleFlight<String>()
        let gate = Gate()
        var ergebnis: String?
        var laeufe = 0
        var uebernahmeBegann: ContinuousClock.Instant?
        var wartenderErgebnis: ArtworkSingleFlightResult?

        let eigentuemer = Task { @MainActor in
            _ = await flight.run("film|a") {
                laeufe += 1
                await gate.wait()
                guard !Task.isCancelled else { return }
                ergebnis = "/vom-eigentuemer.jpg"
            }
        }
        while flight.runningCount == 0 { await Task.yield() }

        let wartender = Task { @MainActor in
            wartenderErgebnis = await flight.run("film|a") {
                uebernahmeBegann = ContinuousClock().now
                laeufe += 1
                ergebnis = "/vom-wartenden.jpg"
            }
        }
        for _ in 0..<200 { await Task.yield() }

        eigentuemer.cancel()
        gate.open()
        await eigentuemer.value
        await wartender.value

        #expect(laeufe == 2, "Der Wartende hat die Arbeit nicht selbst übernommen.")
        #expect(
            ergebnis == "/vom-wartenden.jpg",
            "Der Wartende glaubte dem abgebrochenen Eigentümer und ging leer aus."
        )
        #expect(wartenderErgebnis?.didWork == true)
        #expect(wartenderErgebnis?.didWait == true)
        // Die Wartemarke liegt VOR dem Beginn der Ersatzarbeit: Nur bis dorthin
        // darf der Aufrufer seine Single-Flight-Wartezeit zählen — die Ersatzarbeit misst der
        // Loader bereits selbst, sonst zählte dieselbe Zeit doppelt.
        let wartemarke = try #require(wartenderErgebnis?.waitEnded)
        let arbeitsbeginn = try #require(uebernahmeBegann)
        #expect(wartemarke <= arbeitsbeginn)
    }

    /// **Ein abgebrochener Wartender kommt sofort frei — und wird nicht Eigentümer**.
    ///
    /// Vorher hing sein Zettel in der Warteschlange, bis der fremde Durchgang endete: Ein
    /// weggescrolltes Raster-Feld blieb also am Leben, obwohl niemand mehr auf sein Bild wartet.
    /// Schlimmer noch — endete der Eigentümer ohne Ergebnis, konnte ausgerechnet dieser
    /// Abgebrochene der nächste Eigentümer werden und einen noch lebenden Wartenden aufhalten.
    @Test func aCancelledWaiterIsReleasedAtOnceAndNeverTakesOver() async {
        let flight = ArtworkSingleFlight<String>()
        let gate = Gate()
        var laeufe = 0
        var wartenderKehrteZurueck = false

        let eigentuemer = Task { @MainActor in
            _ = await flight.run("film|a") {
                laeufe += 1
                await gate.wait()
            }
        }
        while flight.runningCount == 0 { await Task.yield() }

        let wartender = Task { @MainActor in
            _ = await flight.run("film|a") { laeufe += 1 }
            wartenderKehrteZurueck = true
        }
        for _ in 0..<200 { await Task.yield() }
        #expect(!wartenderKehrteZurueck, "Der Wartende wartet noch gar nicht.")

        wartender.cancel()
        for _ in 0..<200 { await Task.yield() }

        #expect(
            wartenderKehrteZurueck,
            "Der abgebrochene Wartende hing weiter, obwohl niemand mehr auf sein Bild wartet."
        )
        #expect(laeufe == 1, "Der abgebrochene Wartende hat die Arbeit trotzdem angefasst.")

        gate.open()
        await eigentuemer.value
        await wartender.value
    }

    /// Gegenprobe: Verschiedene Schlüssel blockieren einander nicht — sonst wäre aus dem
    /// Zusammenschluss eine Warteschlange geworden.
    @Test func differentKeysRunSideBySide() async {
        let flight = ArtworkSingleFlight<String>()
        let gate = Gate()
        var zweiterFertig = false

        let erster = Task { @MainActor in
            _ = await flight.run("film|a") { await gate.wait() }
        }
        while flight.runningCount == 0 { await Task.yield() }

        _ = await flight.run("film|b") { zweiterFertig = true }
        #expect(zweiterFertig, "Ein fremder Schlüssel musste auf den ersten warten.")

        gate.open()
        await erster.value
    }

    /// Nach getaner Arbeit ist der Schlüssel wieder frei — sonst liefe ein Nachschlag genau
    /// einmal und danach nie wieder, etwa nach einem Fehlversuch.
    @Test func theKeyIsFreeAgainAfterwards() async {
        let flight = ArtworkSingleFlight<String>()
        var laeufe = 0

        _ = await flight.run("film|a") { laeufe += 1 }
        _ = await flight.run("film|a") { laeufe += 1 }

        #expect(laeufe == 2)
        #expect(flight.runningCount == 0)
    }
}
