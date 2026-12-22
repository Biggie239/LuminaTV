import Foundation
import Testing
import IPTVPlayback
@testable import IPTVPlayer_iOS

/// B-907 PR 4: Die Zählung „Nächste Folge“ aus einem Zustand. Die Nummern A1 bis H4 sind das
/// Eingabe-Alphabet des Entwurfs; jede Nummer hat mindestens einen Test. Zeit ist künstlich, nichts schläft echt.
/// Die Stellen, die nur der Simulator oder das Gerät belegt (S, G), stehen nicht hier.

/// Welt mit künstlicher Uhr und künstlichem Schlaf: `sleep` springt die Zeit vor und spielt die Ereignisse des
/// Skripts genau zu ihrem Zeitpunkt ein. Ein Ereignis mit `message` entspricht einer Render-Meldung der Kapsel
/// (`onChange`), eines ohne `message` ändert nur die Sitzung und wird erst bei der nächsten Probe gesehen.
@MainActor
final class CountdownWorld {
    struct Announcement: Equatable {
        let presentation: SkipOfferPresentation
        let remaining: Int
    }

    var time: Duration = .zero
    var ticket = 42
    var presentation = SkipOfferPresentation.nextEpisode(countdown: true)
    var isPlaying = true
    var storedCovered = false
    var reportedCovered = false
    var hasOffer = true
    var announcements: [Announcement] = []
    var fired: [Int] = []
    var firedAt: [Duration] = []
    /// Rest nach jedem Aufwachen, vor dem Schlafen.
    var samples: [Int] = []
    var sleeps = 0
    /// Ab dieser Zeit bricht `sleep` mit einem Abbruch ab (nil: nie).
    var cancelAt: Duration?
    /// Der Schlaf mit dieser Nummer wacht um `by` verspätet auf.
    var lateSleep: (index: Int, by: Duration)?
    private var script: [(at: Duration, apply: @MainActor (CountdownWorld) -> Void)] = []
    private(set) var driver: SkipOfferCountdownDriver<Int>!

    init(duration: Int = AutoplayCountdownState.defaultDuration) {
        driver = SkipOfferCountdownDriver(
            duration: duration,
            now: { [unowned self] in self.time },
            announce: { [unowned self] in self.announcements.append(Announcement(presentation: $0, remaining: $1)) }
        )
    }

    var live: SkipOfferLive<Int>? {
        hasOffer ? SkipOfferLive(ticket: ticket, presentation: presentation, isPlaying: isPlaying, storedCovered: storedCovered) : nil
    }

    var stage: SkipOfferStage<Int> {
        SkipOfferStage(
            ticket: ticket, presentation: presentation,
            isCovered: SkipOfferCoverage.resolve(reported: reportedCovered, stored: storedCovered), isPlaying: isPlaying
        )
    }

    /// Die Render-Meldung der Kapsel.
    func render() { driver.observe(stage, live: { self.live }) }

    /// Ein Wechsel mit Meldung: Wiedergabe und/oder Abdeckung (Meldung und gespeicherter Wert zugleich).
    func message(playing: Bool? = nil, covered: Bool? = nil) {
        if let playing { isPlaying = playing }
        if let covered { reportedCovered = covered; storedCovered = covered }
        render()
    }

    func at(_ time: Duration, _ apply: @escaping @MainActor (CountdownWorld) -> Void) {
        script.append((time, apply))
        script.sort { $0.at < $1.at }
    }

    func sleep(_ duration: Duration) async throws {
        samples.append(driver.remaining(for: ticket))
        let late = lateSleep.flatMap { $0.index == sleeps ? $0.by : nil } ?? .zero
        sleeps += 1
        let end = time + duration + late
        while let next = script.first, next.at <= end {
            script.removeFirst()
            time = max(time, next.at)
            next.apply(self)
        }
        if let cancelAt, cancelAt <= end { throw CancellationError() }
        time = end
        await Task.yield()
    }

    func run() async {
        await driver.run(
            for: ticket, live: { self.live }, sleep: { try await self.sleep($0) },
            onFire: { self.fired.append($0); self.firedAt.append(self.time) }
        )
    }
}

/// Ein Schlaf, den der Test von Hand beendet: für Abbruch, Ersatz und verspätete Rückläufe.
@MainActor
final class SleepGate {
    private var pending: [CheckedContinuation<Void, any Error>] = []
    private(set) var started = 0

    func sleep(_ duration: Duration) async throws {
        started += 1
        try await withCheckedThrowingContinuation { pending.append($0) }
    }

    func release(throwing error: (any Error)? = nil) {
        let waiter = pending.removeFirst()
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    func waitUntilStarted(_ count: Int) async {
        for _ in 0..<10_000 where started < count { await Task.yield() }
        #expect(started >= count)
    }
}

/// Bausteine für Automat-Tests (geteilt mit `SkipOfferCountdownStateHostedTests`).
enum CountdownFixture {
    static let counting = SkipOfferPresentation.nextEpisode(countdown: true)

    static func live(
        _ ticket: Int = 1, countdown: Bool = true, playing: Bool = true, stored: Bool = false
    ) -> SkipOfferLive<Int> {
        SkipOfferLive(ticket: ticket, presentation: .nextEpisode(countdown: countdown), isPlaying: playing, storedCovered: stored)
    }

    static func stage(_ ticket: Int = 1, countdown: Bool = true, covered: Bool = false, playing: Bool = true) -> SkipOfferStage<Int> {
        SkipOfferStage(ticket: ticket, presentation: .nextEpisode(countdown: countdown), isCovered: covered, isPlaying: playing)
    }
}

private let counting = CountdownFixture.counting
private func live(_ ticket: Int = 1, countdown: Bool = true, playing: Bool = true, stored: Bool = false) -> SkipOfferLive<Int> {
    CountdownFixture.live(ticket, countdown: countdown, playing: playing, stored: stored)
}

// MARK: - A Start, B Wechsel, C Auslösestelle (Treiber, künstliche Uhr)

@MainActor
@Suite("Überspringen-Knopf — Zählung: Start, Wechsel, Auslösestelle (B-907)")
struct SkipOfferCountdownRunHostedTests {

    // A Start

    @Test("A1 Erstanzeige, frei, läuft: eine Ansage; nach 10 s ein Aufruf mit dem Startticket")
    func a1FreeAndPlaying() async {
        let world = CountdownWorld()
        world.render()
        #expect(world.announcements == [.init(presentation: counting, remaining: 10)])
        await world.run()
        #expect(world.fired == [42])
        #expect(world.firedAt == [.seconds(10)])
        #expect(world.announcements.count == 1)
        // Der Rest zählt von 10 herunter, ohne Sprung.
        #expect(Array(world.samples.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }) == [10, 9, 8, 7, 6, 5, 4, 3, 2, 1])
    }

    @Test("A2 Erstanzeige, frei, pausiert: Ansage sofort, Rest bleibt 10, ab Fortsetzung volle 10 s")
    func a2FreeAndPaused() async {
        let world = CountdownWorld()
        world.isPlaying = false
        world.render()
        #expect(world.announcements == [.init(presentation: counting, remaining: 10)])
        world.at(.seconds(4)) { $0.message(playing: true) }
        await world.run()
        #expect(world.samples.prefix { $0 == 10 }.count >= 15)
        #expect(world.firedAt == [.seconds(14)])
        #expect(world.announcements.count == 1)
    }

    @Test("A3 Erstanzeige, verdeckt, läuft: still, nichts zählt; beim Freiwerden eine Ansage mit 10, dann zählt es")
    func a3CoveredAndPlaying() async {
        let world = CountdownWorld()
        world.message(covered: true)
        #expect(world.announcements.isEmpty)
        world.at(.seconds(3)) { $0.message(covered: false) }
        await world.run()
        #expect(world.announcements == [.init(presentation: counting, remaining: 10)])
        #expect(world.firedAt == [.seconds(13)])
    }

    @Test("A4 Erstanzeige, verdeckt und pausiert: läuft erst, wenn beides endet")
    func a4CoveredAndPaused() async {
        let world = CountdownWorld()
        world.message(playing: false, covered: true)
        world.at(.seconds(2)) { $0.message(playing: true) }
        world.at(.seconds(5)) { $0.message(covered: false) }
        await world.run()
        #expect(world.announcements == [.init(presentation: counting, remaining: 10)])
        #expect(world.firedAt == [.seconds(15)])
    }

    @Test("A5 A1 bis A4 in beiden Reihenfolgen (Meldung vor Start, Start vor Meldung): gleiches Ergebnis, eine Ansage")
    func a5BothOrders() async {
        for paused in [false, true] {
            for covered in [false, true] {
                for startFirst in [false, true] {
                    let world = CountdownWorld()
                    world.isPlaying = !paused
                    world.reportedCovered = covered
                    world.storedCovered = covered
                    if startFirst {
                        world.at(.zero) { $0.render() }
                    } else {
                        world.render()
                    }
                    if paused { world.at(.seconds(2)) { $0.message(playing: true) } }
                    if covered { world.at(.seconds(5)) { $0.message(covered: false) } }
                    await world.run()
                    let start = Duration.seconds(covered ? 5 : (paused ? 2 : 0))
                    let label = "pausiert \(paused), verdeckt \(covered), Start zuerst \(startFirst)"
                    #expect(world.announcements == [.init(presentation: counting, remaining: 10)], "\(label)")
                    #expect(world.firedAt == [start + .seconds(10)], "\(label)")
                }
            }
        }
    }

    @Test("A6 Start vor der ersten Render-Meldung: gilt als verdeckt, zählt nicht und sagt nicht an, bis die Meldung da ist")
    func a6StartBeforeTheFirstReport() async {
        let world = CountdownWorld()
        world.at(.seconds(3)) { $0.render() }
        await world.run()
        #expect(world.announcements == [.init(presentation: counting, remaining: 10)])
        #expect(world.samples.prefix { $0 == 10 }.count >= 12)
        #expect(world.firedAt == [.seconds(13)])
    }

    @Test("A7 Angebot ohne Zählung: Ansage gleich, aber kein Lauf, kein Polling, nie ein Aufruf")
    func a7NoCountdown() async {
        let world = CountdownWorld()
        world.presentation = .nextEpisode(countdown: false)
        world.render()
        #expect(world.announcements == [.init(presentation: .nextEpisode(countdown: false), remaining: 10)])
        await world.run()
        #expect(world.sleeps == 0)
        #expect(world.fired.isEmpty)
        var machine = SkipOfferCountdownMachine<Int>()
        #expect(machine.begin(live(countdown: false), now: .zero).run == nil)
    }

    // B Wechsel während des Laufs

    @Test("B1 Pause mitten in der letzten Sekunde: anteilig, Ablauf bei 3,8 s")
    func b1PausePartOfTheLastSecond() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.at(.milliseconds(1_200)) { $0.message(playing: false) }
        world.at(.milliseconds(3_000)) { $0.message(playing: true) }
        await world.run()
        #expect(world.samples.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } } == [2, 1])
        #expect(world.fired == [42])
        #expect(world.firedAt == [.milliseconds(3_800)])
    }

    @Test("B2 Abdeckung mitten in der letzten Sekunde: Ablauf bei 2,6 s")
    func b2CoverPartOfTheLastSecond() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.at(.milliseconds(1_900)) { $0.message(covered: true) }
        world.at(.milliseconds(2_500)) { $0.message(covered: false) }
        await world.run()
        #expect(world.fired == [42])
        #expect(world.firedAt == [.milliseconds(2_600)])
    }

    @Test("B3 Pause und Abdeckung überlappend: zählt erst, wenn beide enden, Ablauf bei 3,5 s")
    func b3PauseAndCoverOverlap() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.at(.milliseconds(500)) { $0.message(playing: false) }
        world.at(.milliseconds(1_000)) { $0.message(covered: true) }
        world.at(.milliseconds(1_500)) { $0.message(playing: true) }
        world.at(.milliseconds(2_000)) { $0.message(covered: false) }
        await world.run()
        #expect(world.fired == [42])
        #expect(world.firedAt == [.milliseconds(3_500)])
    }

    @Test("B4 Pause und Panel im selben Durchlauf (eine Meldung): genau ein Wechsel, derselbe Ablauf wie bei B1")
    func b4PauseAndPanelInOnePass() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.at(.milliseconds(1_200)) { $0.message(playing: false, covered: true) }
        world.at(.milliseconds(3_000)) { $0.message(playing: true, covered: false) }
        await world.run()
        #expect(world.firedAt == [.milliseconds(3_800)])
    }

    @Test("B5 Pause ohne Meldung, die bis zur nächsten Probe anhält: nie ein Aufruf im inaktiven Zustand")
    func b5SilentPauseHoldsUntilTheProbe() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.at(.milliseconds(1_200)) { $0.isPlaying = false }
        world.at(.milliseconds(3_000)) { $0.isPlaying = true }
        await world.run()
        // Gebucht wird an der Probe (2,0 s) statt bei 1,2 s: Abweichung höchstens ein Probenabstand.
        #expect(world.firedAt.count == 1)
        let at = world.firedAt[0]
        #expect(at >= .milliseconds(3_000))
        #expect(at <= .milliseconds(3_800))
    }

    @Test("B6 Probe sah inaktiv, Rückwechsel ohne Meldung: läuft nach höchstens 250 ms weiter")
    func b6SilentResume() async {
        let world = CountdownWorld()
        world.isPlaying = false
        world.render()
        world.at(.milliseconds(2_100)) { $0.isPlaying = true }
        await world.run()
        #expect(world.firedAt.count == 1)
        #expect(world.firedAt[0] >= .milliseconds(12_100))
        #expect(world.firedAt[0] <= .milliseconds(12_100) + SkipOfferCountdownMachine<Int>.idlePoll)
    }

    @Test("B7 Inaktiv und wieder aktiv zwischen zwei Proben ohne Meldung: nicht erkennbar, die Zeit zählt als aktiv")
    func b7ChangeBetweenProbesIsNotSeen() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.at(.milliseconds(1_200)) { $0.isPlaying = false }
        world.at(.milliseconds(1_700)) { $0.isPlaying = true }
        await world.run()
        // Benannte Grenze: Die halbe Sekunde Pause bleibt unbemerkt, der Ablauf kommt bei 2,0 s statt bei 2,5 s.
        #expect(world.firedAt == [.seconds(2)])
    }

    @Test("Abbruch während der Pause feuert nie; ein abgebrochener Schlaf feuert nie")
    func cancelNeverFires() async {
        let paused = CountdownWorld(duration: 2)
        paused.render()
        paused.at(.milliseconds(500)) { $0.message(playing: false) }
        paused.cancelAt = .seconds(3)
        await paused.run()
        #expect(paused.fired.isEmpty)

        let aborted = CountdownWorld(duration: 1)
        aborted.render()
        await aborted.driver.run(for: aborted.ticket, live: { aborted.live }, sleep: { _ in throw CancellationError() }, onFire: { aborted.fired.append($0) })
        #expect(aborted.fired.isEmpty)
    }

    // C Auslösestelle

    @Test("C1 Verspätetes Aufwachen am letzten Takt, inzwischen Pause: kein Aufruf; nach der Fortsetzung genau einer")
    func c1LateWakeDuringPause() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.lateSleep = (1, .milliseconds(100))
        world.at(.milliseconds(2_050)) { $0.message(playing: false) }
        world.at(.seconds(4)) { $0.message(playing: true) }
        await world.run()
        // Nichts in der Pause: der Aufruf kommt erst nach der Fortsetzung, bei der nächsten Probe.
        #expect(world.fired == [42])
        #expect(world.firedAt.first.map { $0 >= .seconds(4) && $0 <= .seconds(4) + SkipOfferCountdownMachine<Int>.idlePoll } == true)
    }

    @Test("C2 Dasselbe, inzwischen verdeckt: kein Aufruf unter der offenen Fläche")
    func c2LateWakeDuringCover() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        world.lateSleep = (1, .milliseconds(100))
        world.at(.milliseconds(2_050)) { $0.message(covered: true) }
        world.at(.seconds(4)) { $0.message(covered: false) }
        await world.run()
        // Nichts in der Pause: der Aufruf kommt erst nach der Fortsetzung, bei der nächsten Probe.
        #expect(world.fired == [42])
        #expect(world.firedAt.first.map { $0 >= .seconds(4) && $0 <= .seconds(4) + SkipOfferCountdownMachine<Int>.idlePoll } == true)
    }

    @Test("C3 Aufwachen, Ticket der Sitzung inzwischen anders oder entfallen: kein Aufruf")
    func c3TicketGoneOrChanged() async {
        let gone = CountdownWorld(duration: 2)
        gone.render()
        gone.at(.milliseconds(1_500)) { $0.hasOffer = false }
        await gone.run()
        #expect(gone.fired.isEmpty)

        let changed = CountdownWorld(duration: 2)
        changed.render()
        changed.at(.milliseconds(1_500)) { $0.ticket = 7 }
        await changed.run()
        #expect(changed.fired.isEmpty)
        #expect(changed.driver.remaining(for: 7) == 10)
    }

    @Test("C4 Höchstens ein Aufruf je Ticket: Ein neuer Lauf mit demselben Ticket pollt nicht mehr und ruft nie wieder auf")
    func c4AtMostOneFirePerTicket() async {
        let world = CountdownWorld(duration: 2)
        world.render()
        await world.run()
        #expect(world.fired == [42])
        let sleepsBefore = world.sleeps
        await world.run()
        #expect(world.fired == [42])
        #expect(world.sleeps == sleepsBefore)
    }
}
