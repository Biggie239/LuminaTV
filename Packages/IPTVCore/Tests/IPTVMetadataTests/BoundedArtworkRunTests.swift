import Testing
@testable import IPTVMetadata

/// B-775: Das Fenster ist die Zusage — nie mehr gleichzeitig, als die Drossel bedienen kann,
/// **immer so voll wie möglich**, und jedes Ergebnis wird gemeldet, sobald es vorliegt.
@MainActor
struct BoundedArtworkRunTests {
    /// Zählt, wie viele Aufträge gleichzeitig liefen. `@MainActor`, weil `run` seine Aufträge
    /// dort ausführt — ohne Sperre, weil es keine zweite Isolation gibt.
    @MainActor final class Beobachter {
        private(set) var gleichzeitig = 0
        private(set) var hoechstens = 0

        func betreten() {
            gleichzeitig += 1
            hoechstens = max(hoechstens, gleichzeitig)
        }

        func verlassen() { gleichzeitig -= 1 }
    }

    /// **Eine Schranke, die ein Test von Hand öffnet.**
    ///
    /// Ohne sie lässt sich weder „das Fenster bleibt voll" noch „der Abbruch erreicht alle"
    /// zeigen: Mit gleichmäßigem `Task.yield` werden alle Aufträge ungefähr gleich schnell fertig,
    /// und genau der Fall, um den es geht — einer hängt, die anderen sind längst durch —
    /// entsteht nie. Bewusst **nicht** abbruchfähig: Ein festgehaltener Auftrag soll nach dem
    /// Abbruch weiterhängen, damit der Test beweist, dass die Absage die Kinder trotzdem erreicht.
    @MainActor final class Schranke {
        private var wartende: [CheckedContinuation<Void, Never>] = []
        private var offen = false

        func warten() async {
            guard !offen else { return }
            await withCheckedContinuation { wartende.append($0) }
        }

        func oeffnen() {
            offen = true
            let alle = wartende
            wartende = []
            for fortsetzung in alle { fortsetzung.resume() }
        }
    }

    /// Gibt dem Ablauf Gelegenheit weiterzulaufen, ohne endlos zu drehen, wenn etwas klemmt.
    private func laufenLassen(bis bedingung: () -> Bool) async {
        for _ in 0..<2000 where !bedingung() { await Task.yield() }
    }

    /// Ein `await`, das den aktuellen Task wirklich abgibt — sonst liefe jeder Auftrag von Anfang
    /// bis Ende durch und das Fenster wäre nie belegt.
    private func abgeben() async {
        await Task.yield()
        await Task.yield()
    }

    @Test func fensterWirdNieUeberschritten() async {
        let beobachter = Beobachter()
        var gemeldet: [Int] = []
        await BoundedArtworkRun.run(
            Array(0..<20),
            concurrency: 4,
            resolve: { job in
                beobachter.betreten()
                await abgeben()
                beobachter.verlassen()
                return job
            },
            onResult: { gemeldet.append($0) }
        )
        #expect(beobachter.hoechstens <= 4)
        #expect(beobachter.hoechstens > 1, "Ohne echte Nebenläufigkeit misst der Test nichts.")
        #expect(gemeldet.sorted() == Array(0..<20), "Jeder Auftrag meldet genau einmal.")
    }

    /// **Der Fall aus PR #456.** Die erste Fassung wartete der Reihe nach: Hing
    /// Auftrag 0, rückte niemand nach, obwohl Auftrag 1 längst fertig war.
    @Test func einLangsamerErsterAuftragHaeltDasFensterNichtAuf() async {
        let schranke = Schranke()
        var gestartet: [Int] = []
        let lauf = Task { @MainActor in
            await BoundedArtworkRun.run(
                Array(0..<10),
                concurrency: 2,
                resolve: { job in
                    gestartet.append(job)
                    if job == 0 { await schranke.warten() }
                    return job
                },
                onResult: { _ in }
            )
        }
        await laufenLassen { gestartet.count >= 3 }
        #expect(
            gestartet.contains(2),
            "Auftrag 1 ist fertig — sein Platz muss nachbesetzt werden, während 0 noch hängt."
        )
        schranke.oeffnen()
        await lauf.value
    }

    /// **Kein Ergebnisstau hinter einem langsamen Auftrag**.
    ///
    /// Die Vorgängerfassung sortierte die Ergebnisse in Auftragsreihenfolge zurück und hielt
    /// dafür alles zurück, was auf einen hängenden Vorgänger wartete — der Zwischenspeicher
    /// wuchs also genau dann unbegrenzt, wenn das Fenster ihn begrenzen sollte. Gemeldet wird
    /// jetzt sofort; begrenzt bleibt nur, was wirklich läuft.
    @Test func einGehaltenerErsterAuftragStautKeineErgebnisseAuf() async {
        let schranke = Schranke()
        let beobachter = Beobachter()
        var gemeldet: [Int] = []
        let lauf = Task { @MainActor in
            await BoundedArtworkRun.run(
                Array(0..<30),
                concurrency: 3,
                resolve: { job in
                    beobachter.betreten()
                    if job == 0 { await schranke.warten() } else { await abgeben() }
                    beobachter.verlassen()
                    return job
                },
                onResult: { gemeldet.append($0) }
            )
        }
        await laufenLassen { gemeldet.count >= 20 }
        #expect(gemeldet.count >= 20, "Spätere Ergebnisse dürfen nicht auf Auftrag 0 warten.")
        #expect(!gemeldet.contains(0), "Auftrag 0 hängt noch — sein Ergebnis kann nicht da sein.")
        #expect(beobachter.hoechstens <= 3, "Begrenzt bleibt, was läuft.")
        schranke.oeffnen()
        await lauf.value
        #expect(gemeldet.sorted() == Array(0..<30))
    }

    /// **Der zweite Fall.** Unstrukturierte `Task`s erbten den Abbruch nicht —
    /// bis zu sechs überholte TMDB-Suchen liefen weiter, auf dem geteilten Schlüssel.
    @Test func abbruchErreichtJedenBereitsGestartetenAuftrag() async {
        let schranke = Schranke()
        var gestartet = 0
        var abgebrochen = 0
        var gemeldet = 0
        let lauf = Task { @MainActor in
            await BoundedArtworkRun.run(
                Array(0..<20),
                concurrency: 3,
                resolve: { job -> Int? in
                    gestartet += 1
                    await schranke.warten()
                    if Task.isCancelled {
                        abgebrochen += 1
                        return nil
                    }
                    return job
                },
                onResult: { _ in gemeldet += 1 }
            )
        }
        await laufenLassen { gestartet >= 3 }
        #expect(gestartet == 3, "Vor dem Abbruch darf nur das Fenster laufen.")
        lauf.cancel()
        schranke.oeffnen()
        await lauf.value
        #expect(abgebrochen == 3, "Jedes bereits gestartete Kind muss den Abbruch sehen.")
        #expect(gestartet == 3, "Nach dem Abbruch darf kein Auftrag mehr nachrücken.")
        #expect(gemeldet == 0, "Ein abgebrochener Lauf meldet nichts.")
    }

    /// `nil` heißt „nichts Neues" und wird nicht gemeldet.
    @Test func leereErgebnisseWerdenNichtGemeldet() async {
        var gemeldet: [Int] = []
        await BoundedArtworkRun.run(
            Array(0..<10),
            concurrency: 3,
            resolve: { job in
                await abgeben()
                return job.isMultiple(of: 2) ? job : nil
            },
            onResult: { gemeldet.append($0) }
        )
        #expect(gemeldet.sorted() == [0, 2, 4, 6, 8])
    }

    @Test func jederAuftragLaeuftGenauEinmal() async {
        let beobachter = Beobachter()
        var laeufe = 0
        await BoundedArtworkRun.run(
            Array(0..<7),
            concurrency: 100,
            resolve: { _ in
                beobachter.betreten()
                laeufe += 1
                beobachter.verlassen()
                return 1
            },
            onResult: { _ in }
        )
        #expect(laeufe == 7)
        #expect(beobachter.hoechstens <= 7, "Das Fenster darf nie größer sein als die Auftragsliste.")
    }

    /// Ein Fenster unter 1 wäre ein Stillstand — deshalb gilt es als 1, nicht als Fehler.
    @Test func fensterUnterEinsLaeuftTrotzdem() async {
        var gemeldet: [Int] = []
        await BoundedArtworkRun.run(
            [1, 2, 3],
            concurrency: 0,
            resolve: { $0 },
            onResult: { gemeldet.append($0) }
        )
        #expect(gemeldet == [1, 2, 3])
    }

    @Test func leereListeTutNichts() async {
        var aufrufe = 0
        await BoundedArtworkRun.run(
            [Int](),
            concurrency: 6,
            resolve: { _ in aufrufe += 1; return 1 },
            onResult: { _ in aufrufe += 1 }
        )
        #expect(aufrufe == 0)
    }
}
