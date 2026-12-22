import Foundation
import Testing
@testable import IPTVPlayback

@Suite("Übertragungswache fürs Vorausladen (B-891)")
struct ArchiveTransferWatchTests {
    typealias Watch = ArchiveTransferWatch

    /// Treiber: ein Sekundentakt mit veränderbaren Eingaben.
    private struct Driver {
        var watch = Watch()
        var uptime: TimeInterval = 0
        var remaining: TimeInterval = 30
        var message = true
        var read: UInt32 = 1000
        var demux: UInt32 = 5000
        var playing = true
        var pendingSeek = false
        var sinceSeek: TimeInterval?

        /// Eine Sekunde: Demux wächst (außer `demuxGrows == false`), Lesen steht (außer `readGrows`).
        mutating func tick(demuxGrows: Bool = true, readGrows: Bool = false) -> Bool {
            uptime += 1
            remaining -= 1
            if demuxGrows { demux &+= 100 }
            if readGrows { read &+= 100 }
            sinceSeek = sinceSeek.map { $0 + 1 }
            return sample()
        }

        mutating func sample() -> Bool {
            watch.observe(
                Watch.Sample(
                    remaining: remaining, hasEndOfStreamMessage: message,
                    readBytes: read, demuxReadBytes: demux,
                    isPlaying: playing, hasPendingSeek: pendingSeek, secondsSinceLastSeek: sinceSeek
                ),
                nowUptime: uptime
            )
        }

        /// Läuft `count` Sekunden und gibt alle Ergebnisse zurück.
        mutating func run(_ count: Int) -> [Bool] { (0..<count).map { _ in tick() } }
    }

    @Test("Alle drei Zeichen: nach 3 s Zählerwachstum fertig, vorher nicht")
    func allThreeSigns() {
        var driver = Driver()
        _ = driver.sample()                 // Basis
        #expect(driver.tick() == false)     // 1 s
        #expect(driver.tick() == false)     // 2 s
        #expect(driver.tick() == true)      // 3 s
        #expect(driver.tick() == true)
    }

    @Test("Meldung fehlt -> nie fertig")
    func messageMissing() {
        var driver = Driver()
        driver.message = false
        _ = driver.sample()
        #expect(driver.run(10).allSatisfy { !$0 })
    }

    @Test("Zähler fehlen -> nie fertig: Demux wächst nicht")
    func demuxNotGrowing() {
        var driver = Driver()
        _ = driver.sample()
        for _ in 0..<10 { #expect(driver.tick(demuxGrows: false) == false) }
    }

    @Test("Zähler fehlen -> nie fertig: Lesen läuft noch")
    func readStillGrowing() {
        var driver = Driver()
        _ = driver.sample()
        for _ in 0..<10 { #expect(driver.tick(readGrows: true) == false) }
    }

    @Test("Fenster fehlt -> nicht fertig, solange die Restlaufzeit außerhalb liegt")
    func outsideWindow() {
        var early = Driver()
        early.remaining = 80
        _ = early.sample()
        #expect(early.run(10).allSatisfy { !$0 })   // 70 ... 61 s
        var late = Driver()
        late.remaining = 5
        _ = late.sample()
        #expect(late.run(2).allSatisfy { !$0 })     // unter 6 s
    }

    @Test("Fenstergrenzen: 40 s und 6 s sind drin, 40,01 s und 5,99 s nicht")
    func windowBoundaries() {
        // Obere Grenze: 40 s Restlaufzeit beim ersten Messpunkt, nach 3 Takten 37 s.
        var upper = Driver()
        upper.remaining = 40
        #expect(upper.sample() == false)
        _ = upper.run(2)
        #expect(upper.tick() == true)
        var overUpper = Driver()
        overUpper.remaining = 40.01
        _ = overUpper.sample()                      // Basis nicht zählbar
        _ = overUpper.tick()                        // 39,01: erste zählbare Probe
        _ = overUpper.tick()
        _ = overUpper.tick()
        #expect(overUpper.tick() == true)           // erst 3 s nach der ersten zählbaren Probe
        // Untere Grenze: 9 -> 6 s: Basis bei 9, Proben bei 8, 7, 6.
        var lower = Driver()
        lower.remaining = 9
        _ = lower.sample()
        _ = lower.tick()
        _ = lower.tick()
        #expect(lower.tick() == true)               // genau 6 s
        #expect(lower.tick() == false)              // 5 s: draußen
        var under = Driver()
        under.remaining = 8.99
        _ = under.sample()
        _ = under.tick(); _ = under.tick()
        #expect(under.tick() == false)              // 5,99 s
    }

    @Test("Zählerüberlauf: Differenzen modulo 2^32 zählen weiter als Wachstum")
    func counterOverflow() {
        var driver = Driver()
        driver.demux = UInt32.max - 150
        _ = driver.sample()
        #expect(driver.tick() == false)             // +100 -> max - 50
        #expect(driver.tick() == false)             // +100 -> 49 (übergelaufen)
        #expect(driver.tick() == true)              // +100 -> 149
        #expect(driver.demux < 1000)
    }

    @Test("Zählerrücksprung (neuer Zähler) bricht die Folge ab")
    func counterReset() {
        var driver = Driver()
        _ = driver.sample()
        _ = driver.tick(); _ = driver.tick()
        driver.demux = 10                            // Rückwärts
        driver.uptime += 1; driver.remaining -= 1
        #expect(driver.sample() == false)
        #expect(driver.tick() == false)
    }

    @Test("Pause setzt zurück: nach der Pause beginnt die Zählung neu")
    func pauseResets() {
        var driver = Driver()
        _ = driver.sample()
        _ = driver.tick(); _ = driver.tick()
        driver.playing = false
        #expect(driver.tick() == false)
        driver.playing = true
        #expect(driver.tick() == false)             // erste zählbare Probe
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == true)              // 3 s nach der ersten zählbaren Probe
    }

    @Test("Anhängiger Sprung setzt zurück und hält fertig-Meldung zurück")
    func pendingSeekResets() {
        var driver = Driver()
        _ = driver.sample()
        _ = driver.run(2)
        driver.pendingSeek = true
        #expect(driver.tick() == false)
        driver.pendingSeek = false
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == true)
    }

    @Test("Sperrfrist: 3 s nach einem Sprung zählt keine Meldung, Zähler beginnen erst danach")
    func seekLockout() {
        var driver = Driver()
        _ = driver.sample()
        _ = driver.run(2)
        driver.sinceSeek = 0                         // Sprung jetzt
        // Proben bei 0, 1, 2 s: Sperrfrist, nie fertig, selbst mit Meldung und wachsendem Demux.
        #expect(driver.sample() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        // Erste Probe nach der Sperrfrist (3 s): Zähler fangen erst hier an.
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == true)
    }

    @Test("Ein Sprung weit in der Vergangenheit (>= 3 s) sperrt nicht")
    func oldSeekDoesNotLock() {
        var driver = Driver()
        driver.sinceSeek = 10
        _ = driver.sample()
        _ = driver.tick(); _ = driver.tick()
        #expect(driver.tick() == true)
    }

    @Test("Irrtum nur Richtung nicht fertig: einmal unterbrochen, braucht die Folge erneut volle 3 s")
    func interruptionRestartsStreak() {
        var driver = Driver()
        _ = driver.sample()
        _ = driver.tick(); _ = driver.tick()
        #expect(driver.tick(demuxGrows: false) == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == false)
        #expect(driver.tick() == true)
    }
}
