import Foundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// B-930 D2-1 (V1.3): das 4.x-Urteil über das Ende eines Laufs. A1: RST, verkürzte Antwort und
/// vollständiger Titel werden über Soll-Laufzeit und Neuansatz getrennt.
@Suite("Ende-Urteil 4.x (Lauf-Ende, Neuansatz, Deckel)")
struct PlaybackEndDecisionRunEndTests {
    private func decide(_ facts: RunEndFacts, max: Int = 3) -> RunEndVerdict {
        PlaybackEndDecision.decideRunEnd(facts, maxRetries: max)
    }

    private func movie(
        expected: TimeInterval? = nil, own: TimeInterval? = nil, time: TimeInterval? = nil,
        position: Double? = nil, retries: Int = 0, followUp: RunEndFacts.FollowUp? = nil
    ) -> RunEndFacts {
        RunEndFacts(
            kind: .onDemand, expectedDuration: expected, ownLength: own, lastCredibleTime: time,
            lastPosition: position, retriesWithoutProgress: retries, followUp: followUp
        )
    }

    @Test("Archiv und Live ohne Archiv: immer .ended, auch mit Soll-Laufzeit und voller Neuansatz-Zahl")
    func archiveAndLive() {
        for retries in [0, 3, 9] {
            #expect(decide(RunEndFacts(kind: .live, isArchive: true, expectedDuration: 100, lastCredibleTime: 1, retriesWithoutProgress: retries)) == .ended)
            #expect(decide(RunEndFacts(kind: .live, lastCredibleTime: 1, retriesWithoutProgress: retries)) == .ended)
            // Auch ein Archiv-Medium mit anderer Art zählt als Archiv.
            #expect(decide(RunEndFacts(kind: .onDemand, isArchive: true, expectedDuration: 100, lastCredibleTime: 1)) == .ended)
        }
    }

    @Test("Soll-Laufzeit 2 h: Toleranz ist 3 % (216 s) — Grenze eingeschlossen, eine Sekunde davor nicht")
    func toleranceIsThreePercentForLongTitles() {
        let expected = 7_200.0
        let tolerance = PlaybackEndDecision.endTolerance(forExpectedDuration: expected)
        #expect(abs(tolerance - 216) < 1e-9)
        #expect(decide(movie(expected: expected, time: expected - tolerance)) == .ended)
        #expect(decide(movie(expected: expected, time: expected - tolerance - 1)) == .retry(at: .fraction((expected - tolerance - 1) / expected)))
    }

    @Test("Kurzer Titel: Mindesttoleranz 30 s (3 % von 600 s wären nur 18 s)")
    func minimumToleranceForShortTitles() {
        #expect(PlaybackEndDecision.endTolerance(forExpectedDuration: 600) == 30)
        #expect(decide(movie(expected: 600, time: 570)) == .ended)
        #expect(decide(movie(expected: 600, time: 569.9)) != .ended)
        // Die Konstanten sind benannt, nicht verstreut.
        #expect(PlaybackEndDecision.minimumEndTolerance == 30)
        #expect(PlaybackEndDecision.endToleranceFraction == 0.03)
    }

    @Test("Nur Position: ab 0,97 Ende, darunter Neuansatz; die Zeit hat Vorrang vor der Position")
    func positionOnlyThreshold() {
        #expect(PlaybackEndDecision.positionEndThreshold == 0.97)
        #expect(decide(movie(expected: 6_000, position: 0.97)) == .ended)
        #expect(decide(movie(expected: 6_000, position: 0.969)) == .retry(at: .fraction(0.969)))
        // FIN mit verkürzter Antwort (D0b): Position 1, aber Zeit weit vor dem Ende → Zeit gilt.
        #expect(decide(movie(expected: 6_000, time: 100, position: 1)) == .retry(at: .fraction(100 / 6_000)))
    }

    @Test("Ohne Soll-Laufzeit: der erste Abriss ist ein Neuansatz an der zuletzt gelesenen Position")
    func firstDropWithoutExpectedDuration() {
        #expect(decide(movie(position: 0.42)) == .retry(at: .fraction(0.42)))
        #expect(decide(movie(time: 300, position: 0.42)) == .retry(at: .fraction(0.42)))
    }

    @Test("Ohne Soll-Laufzeit: zweiter Abriss ohne Fortschritt über Ansatzstelle + 5 s ist das Ende")
    func secondDropWithoutProgressEnds() {
        let followUp = RunEndFacts.FollowUp(anchorTime: 100)
        #expect(decide(movie(time: 105, position: 0.4, retries: 1, followUp: followUp)) == .ended)
        #expect(decide(movie(time: nil, position: 0.4, retries: 1, followUp: followUp)) == .ended)
        // Mehr als 5 s Fortschritt: ein neuer Abriss, wieder ein Neuansatz.
        #expect(decide(movie(time: 105.1, position: 0.4, retries: 1, followUp: followUp)) == .retry(at: .fraction(0.4)))
        // Ansatzstelle unbekannt: Fortschritt ist nicht belegbar.
        #expect(decide(movie(time: 900, position: 0.4, retries: 1, followUp: .init(anchorTime: nil))) == .ended)
    }

    @Test("Mit Soll-Laufzeit entscheidet die Laufzeit, nicht die Folge-Epoche")
    func expectedDurationBeatsFollowUp() {
        let followUp = RunEndFacts.FollowUp(anchorTime: 100)
        #expect(decide(movie(expected: 6_000, time: 101, position: 0.1, retries: 1, followUp: followUp)) == .retry(at: .fraction(101 / 6_000)))
        #expect(decide(movie(expected: 6_000, time: 5_990, retries: 1, followUp: followUp)) == .ended)
    }

    @Test("Soll-Laufzeit ohne jeden Ortsbeleg: nie .ended — Neuansatz, bei erschöpftem Deckel .failed (G2)")
    func noEvidenceFallsBack() {
        #expect(decide(movie(expected: 6_000)) == .retry(at: .startWithoutSeek))
        #expect(decide(movie(expected: 6_000, retries: 1, followUp: .init(anchorTime: 0))) == .retry(at: .startWithoutSeek))
        #expect(decide(movie(expected: 6_000, retries: 3, followUp: .init(anchorTime: 0))) == .failed)
    }

    @Test("Deckel: Bei erreichter Obergrenze folgt .failed; das Ende geht vor, der Deckel hängt an PlaybackStallWatch")
    func retryCap() {
        #expect(PlaybackStallWatch.maxRecoveriesWithoutProgress == 3)
        #expect(decide(movie(expected: 6_000, time: 100, retries: 2), max: 3) == .retry(at: .fraction(100 / 6_000)))
        #expect(decide(movie(expected: 6_000, time: 100, retries: 3), max: 3) == .failed)
        #expect(decide(movie(position: 0.5, retries: 3), max: 3) == .failed)
        // Ein echtes Ende wird nie zum Fehler.
        #expect(decide(movie(expected: 6_000, time: 5_999, retries: 3), max: 3) == .ended)
        // Standardwert = Obergrenze der Stillstandsüberwachung.
        #expect(PlaybackEndDecision.decideRunEnd(movie(position: 0.5, retries: 3)) == .failed)
        #expect(PlaybackEndDecision.decideRunEnd(movie(position: 0.5, retries: 2)) == .retry(at: .fraction(0.5)))
    }

    @Test("Ansatzstelle: eigene Länge → Sekunden; Soll-Laufzeit → Anteil; sonst die gelesene Position")
    func retryPointKinds() {
        #expect(decide(movie(expected: 6_000, own: 6_000, time: 1_200, position: 0.2)) == .retry(at: .seconds(1_200)))
        #expect(decide(movie(expected: 6_000, time: 1_500, position: 0.9)) == .retry(at: .fraction(0.25)))
        #expect(decide(movie(position: 0.7)) == .retry(at: .fraction(0.7)))
        // Ohne Positions- und Längendaten: nie ein Zeitsprung (bei TS trifft er nicht, M3), sondern Start ohne Sprung.
        #expect(decide(movie(time: 12)) == .retry(at: .startWithoutSeek))
        #expect(decide(movie()) == .retry(at: .startWithoutSeek))
        // Position 0 ist ein gültiger Wert und wird nicht mit „fehlt" verwechselt.
        #expect(decide(movie(time: 12, position: 0)) == .retry(at: .fraction(0)))
        #expect(decide(movie(expected: 6_000, position: 0)) == .retry(at: .fraction(0)))
        // Eigene Länge ohne Zeit: nicht `.seconds`, sondern die Position bzw. Start ohne Sprung.
        #expect(decide(movie(own: 6_000, position: 0.3)) == .retry(at: .fraction(0.3)))
        #expect(decide(movie(own: 6_000)) == .retry(at: .startWithoutSeek))
    }

    @Test("Unbrauchbare Eingaben (NaN, negativ, unendlich) zählen als fehlend")
    func garbageInputs() {
        #expect(decide(movie(expected: .nan, position: 0.4)) == .retry(at: .fraction(0.4)))
        #expect(decide(movie(expected: -5, time: 10)) == .retry(at: .startWithoutSeek))
        #expect(decide(movie(expected: 6_000, time: -3, position: 0.99)) == .ended)
        #expect(decide(movie(expected: 6_000, time: .infinity)) == .retry(at: .startWithoutSeek))
    }
}
