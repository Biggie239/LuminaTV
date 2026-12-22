import Testing
import Foundation
@testable import IPTVSync

/// B-600 PR 2 — die Wiederholungs-Politik der konsistenten Lesung, isoliert geprüft.
///
/// Eigene Suite, damit `EPGStagingTests` unter SwiftLints `type_body_length`-Schwelle bleibt. Die
/// Trennung passt inhaltlich: Hier geht es um die Politik allein, ohne Store und ohne Import.
@Suite struct ProgrammeFetchPolicyTests {
    // MARK: - Wiederholungs-Politik der konsistenten Lesung

    /// Marker und Sendungszeilen sind zwei getrennte Abfragen. Schwenkt ein
    /// Import dazwischen um, filtert die Zeilen-Abfrage auf eine gerade geräumte Generation.
    ///
    /// Das Verschränken zweier Aktoren mitten im Aufruf lässt sich **nicht** deterministisch
    /// erzwingen — ein Test, der es über Zeit versucht, wäre die bekannte Flackerquelle. Geprüft wird
    /// deshalb die Politik selbst mit einer geskripteten Marker-Folge.
    @Test func generationChangeDuringAReadTriggersExactlyOneRetry() throws {
        let first = UUID()
        let second = UUID()
        var markerSequence = [first, second] // vor dem Lesen: A, nach dem Lesen: B
        var seenGenerations: [UUID?] = []

        let result = try ProgrammeFetch.retryingOnGenerationChange(
            readGeneration: { markerSequence.isEmpty ? second : markerSequence.removeFirst() },
            read: { generation in
                seenGenerations.append(generation)
                return generation == second ? "neuer Stand" : "alter Stand"
            }
        )

        #expect(result == "neuer Stand", "das Ergebnis der Wiederholung gewinnt")
        #expect(seenGenerations == [first, second], "zwei Lesungen — nach dem stabilen Paar ist Schluss")
    }

    /// Die Wiederholung muss gegen den **frischesten** Marker lesen, nicht gegen den, der beim ersten
    /// Versuch als „danach" beobachtet wurde. Sonst arbeitete Versuch 2 schon beim Start gegen einen
    /// veralteten Wert — genau diese Fehlerklasse gab es schon.
    @Test func theRetryReadsAgainstTheFreshestGeneration() throws {
        let observedBefore = UUID()
        let observedAfter = UUID()
        let freshest = UUID()
        // Ablauf: A gelesen → Zeilen → B beobachtet (Wechsel) → Versuch 2 liest C, danach stabil C.
        var markerSequence = [observedBefore, observedAfter, freshest]
        var seenGenerations: [UUID?] = []

        _ = try ProgrammeFetch.retryingOnGenerationChange(
            readGeneration: { markerSequence.isEmpty ? freshest : markerSequence.removeFirst() },
            read: { generation in
                seenGenerations.append(generation)
                return generation
            }
        )

        #expect(
            seenGenerations == [observedBefore, freshest],
            "Versuch 2 liest gegen C, nicht gegen das beim ersten Versuch beobachtete B"
        )
    }

    @Test func stableGenerationReadsOnlyOnce() throws {
        let generation = UUID()
        var reads = 0

        let result = try ProgrammeFetch.retryingOnGenerationChange(
            readGeneration: { generation },
            read: { _ in
                reads += 1
                return reads
            }
        )

        #expect(result == 1)
        #expect(reads == 1, "ohne Wechsel keine Wiederholung")
    }

    /// Ein zweiter Wechsel direkt nach dem ersten muss noch aufgeholt werden — das ist die Folge
    /// „Umschwenk A→B, unmittelbar danach Skip-Pfad B→nil", und sie ist real,
    /// weil der Skip-Pfad ein einzelnes Bulk-Delete ist und keinen vollständigen Import braucht.
    @Test func aSecondChangeRightAfterTheFirstIsStillCaughtUp() throws {
        let first = UUID()
        let second = UUID()
        // A gelesen → Wechsel auf B → beim zweiten Versuch ist nil stabil (Skip-Pfad).
        var markerSequence: [UUID?] = [first, second, nil, nil]
        var seenGenerations: [UUID?] = []

        let result = try ProgrammeFetch.retryingOnGenerationChange(
            readGeneration: { markerSequence.isEmpty ? nil : markerSequence.removeFirst() },
            read: { generation in
                seenGenerations.append(generation)
                return generation
            }
        )

        #expect(result == nil, "der Stand nach dem Skip-Pfad gewinnt")
        #expect(seenGenerations == [first, nil], "zwei Lesungen genügen, sobald das Paar stabil ist")
    }

    /// **Der Deckel ist eine Abbruchbedingung, keine stille Kürzung.** Wechselt der Marker dauernd,
    /// wird nach `maxReadAttempts` geworfen statt ein ungeprüftes Ergebnis zurückgegeben — ein leeres
    /// oder halb gefülltes Ergebnis wäre von einer echten Programmlücke nicht unterscheidbar und
    /// würde als solche zwischengespeichert.
    @Test func permanentGenerationChurnThrowsInsteadOfAcceptingAnUncheckedResult() {
        var reads = 0

        #expect(throws: ChannelCacheError.self) {
            try ProgrammeFetch.retryingOnGenerationChange(
                readGeneration: { UUID() }, // jede Lesung ein neuer Wert — nie stabil
                read: { _ in
                    reads += 1
                    return reads
                }
            )
        }

        #expect(
            reads == ProgrammeFetch.maxReadAttempts,
            "gedeckelt bei \(ProgrammeFetch.maxReadAttempts) Lesungen, keine unbegrenzte Schleife"
        )
    }

    /// Ein Fehler beim Marker-Lesen muss durchpropagieren und darf nicht als „kein Marker" — also
    /// als leerer Programmführer — erscheinen.
    @Test func markerReadFailurePropagates() {
        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try ProgrammeFetch.retryingOnGenerationChange(
                readGeneration: { throw Boom() }, read: { _ in "nie erreicht" }
            )
        }
    }
}
