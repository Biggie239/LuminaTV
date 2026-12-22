import Testing
@testable import IPTVPlayback

/// B-582: Die Stufenlogik ist bewusst rein und nimmt ihren Zeitstempel von außen entgegen —
/// dadurch ist das gesamte Verhalten ohne Player, ohne Fernbedienung und ohne Warten prüfbar.
@Suite struct SeekAcceleratorTests {
    // MARK: - Grundverhalten

    @Test func einzelnerBefehlSpultDieErsteStufe() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.step(direction: .forward, at: 0) == 10)
    }

    @Test func rueckwaertsSpultMitNegativemVorzeichen() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.step(direction: .backward, at: 0) == -10)
    }

    // MARK: - Eskalation

    @Test func schnelleFolgeEskaliertUeberAlleStufen() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.step(direction: .forward, at: 0) == 10)
        #expect(accelerator.step(direction: .forward, at: 0.3) == 30)
        #expect(accelerator.step(direction: .forward, at: 0.6) == 60)
    }

    @Test func dieHoechsteStufeBleibtStehen() {
        var accelerator = SeekAccelerator()
        for offset in stride(from: 0.0, through: 2.0, by: 0.2) {
            _ = accelerator.step(direction: .forward, at: offset)
        }
        #expect(accelerator.step(direction: .forward, at: 2.2) == 60)
    }

    @Test func genauAufDerSchwelleEskaliertNoch() {
        var accelerator = SeekAccelerator(steps: [10, 30], resetDelay: 1)
        #expect(accelerator.step(direction: .forward, at: 0) == 10)
        #expect(accelerator.step(direction: .forward, at: 1) == 30)
    }

    // MARK: - Rückfall

    @Test func pauseFaelltAufDieErsteStufeZurueck() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.step(direction: .forward, at: 0) == 10)
        #expect(accelerator.step(direction: .forward, at: 0.3) == 30)
        #expect(accelerator.step(direction: .forward, at: 5) == 10)
    }

    @Test func richtungswechselFaelltAufDieErsteStufeZurueck() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.step(direction: .forward, at: 0) == 10)
        #expect(accelerator.step(direction: .forward, at: 0.3) == 30)
        #expect(accelerator.step(direction: .backward, at: 0.6) == -10)
    }

    @Test func resetLaesstDieNaechsteEingabeKleinAnfangen() {
        var accelerator = SeekAccelerator()
        _ = accelerator.step(direction: .forward, at: 0)
        _ = accelerator.step(direction: .forward, at: 0.3)
        accelerator.reset()
        #expect(accelerator.step(direction: .forward, at: 0.4) == 10)
    }

    // MARK: - Grenzfälle

    @Test func rueckwaertsLaufenderZeitstempelVerlaengertDieSerieNicht() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.step(direction: .forward, at: 10) == 10)
        #expect(accelerator.step(direction: .forward, at: 9) == 10)
    }

    @Test func leereStufenlisteFaelltAufDenStandardZurueck() {
        var accelerator = SeekAccelerator(steps: [])
        #expect(accelerator.step(direction: .forward, at: 0) == 10)
        #expect(accelerator.step(direction: .forward, at: 0.3) == 30)
    }

    @Test func currentStepSpiegeltDieAktiveStufe() {
        var accelerator = SeekAccelerator()
        #expect(accelerator.currentStep == 10)
        _ = accelerator.step(direction: .forward, at: 0)
        _ = accelerator.step(direction: .forward, at: 0.3)
        #expect(accelerator.currentStep == 30)
    }
}
