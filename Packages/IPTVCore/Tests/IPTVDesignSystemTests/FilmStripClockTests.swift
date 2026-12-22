import Testing
@testable import IPTVDesignSystem

@Suite("FilmStripClock — Bewegung der Filmstreifen (B-970)")
struct FilmStripClockTests {
    @Test("Angehalten bewegt sich nichts")
    func stoppedDoesNotMove() {
        let clock = FilmStripClock()
        #expect(clock.distance(at: 100) == 0)
        #expect(clock.speed(at: 100) == 0)
        #expect(!clock.isMoving(at: 100))
    }

    @Test("Volle Fahrt legt je Sekunde eine Einheit zurück")
    func runningAdvances() {
        var clock = FilmStripClock()
        clock.run(at: 10)
        #expect(clock.distance(at: 10) == 0)
        #expect(clock.distance(at: 13.5) == 3.5)
        #expect(clock.speed(at: 13.5) == 1)
    }

    @Test("Strecke bleibt über eine Pause stetig, kein Sprung beim Fortsetzen")
    func continuousAcrossPause() {
        var clock = FilmStripClock()
        clock.run(at: 0)
        clock.stop(at: 4)
        #expect(clock.distance(at: 4) == 4)
        #expect(clock.distance(at: 60) == 4) // Hintergrund: steht
        clock.run(at: 60)
        #expect(clock.distance(at: 60) == 4)
        #expect(clock.distance(at: 61) == 5)
    }

    @Test("Erneutes run während der Fahrt setzt nichts zurück")
    func runIsIdempotent() {
        var clock = FilmStripClock()
        clock.run(at: 0)
        clock.run(at: 5)
        #expect(clock.distance(at: 6) == 6)
    }

    @Test("Ausbremsen: Tempo fällt stetig auf 0, Strecke wächst um die halbe Bremsdauer")
    func brakingEndsAtZeroSpeed() {
        var clock = FilmStripClock()
        clock.run(at: 0)
        clock.brake(at: 2, duration: 0.4)
        #expect(clock.distance(at: 2) == 2)
        #expect(clock.speed(at: 2) == 1)
        #expect(abs(clock.speed(at: 2.2) - 0.5) < 1e-9)
        #expect(clock.speed(at: 2.4) == 0)
        #expect(!clock.isMoving(at: 2.4))
        #expect(abs(clock.distance(at: 2.4) - 2.2) < 1e-9)
        #expect(abs(clock.distance(at: 30) - 2.2) < 1e-9) // danach kein Weiterrutschen
    }

    @Test("Strecke wächst beim Ausbremsen monoton")
    func brakingIsMonotonic() {
        var clock = FilmStripClock()
        clock.run(at: 0)
        clock.brake(at: 1, duration: 0.4)
        var previous = clock.distance(at: 1)
        for step in 1...40 {
            let value = clock.distance(at: 1 + Double(step) * 0.01)
            #expect(value >= previous)
            previous = value
        }
    }

    @Test("Ausbremsen nur aus voller Fahrt; Dauer 0 hält sofort an")
    func brakeGuards() {
        var stopped = FilmStripClock()
        stopped.brake(at: 3, duration: 0.4)
        #expect(stopped.phase == .stopped)

        var instant = FilmStripClock()
        instant.run(at: 0)
        instant.brake(at: 2, duration: 0)
        #expect(instant.phase == .stopped)
        #expect(instant.distance(at: 5) == 2)
    }

    @Test("Fahrt nach dem Ausbremsen setzt an der erreichten Strecke an")
    func runAfterBrake() {
        var clock = FilmStripClock()
        clock.run(at: 0)
        clock.brake(at: 2, duration: 0.4)
        clock.run(at: 5)
        #expect(abs(clock.distance(at: 5) - 2.2) < 1e-9)
        #expect(abs(clock.distance(at: 6) - 3.2) < 1e-9)
    }
}
