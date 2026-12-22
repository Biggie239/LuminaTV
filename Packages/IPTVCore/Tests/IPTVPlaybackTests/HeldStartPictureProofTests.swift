import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D2-4 (P-Proof, R-B2, N1, K3): Der Bildbeweis als reiner Wert. Konstanten aus M10e: Fenster 1,0–2,0 s nach der
/// ersten zählbaren Probe, Alarm bei `verloren ≥ 12` und `verloren ≥ 1,5 × gezeigt`, Zweig „gezeigte 0“ nur mit dekodierten
/// Bildern.
@Suite("Bildbeweis der Übernahme (R-B2)")
struct HeldStartPictureProofTests {
    typealias Proof = HeldStartPictureProof

    private func sample(_ t: Double, shown: Int = 0, lost: Int = 0, decoded: Int = 0) -> Proof.Sample {
        Proof.Sample(uptime: t, displayedPictures: shown, lostPictures: lost, decodedVideo: decoded)
    }

    /// Spielt Proben im Abstand von 0,5 s mit gleichmäßigen Raten je Sekunde ein; liefert das erste Urteil und seine Zeit.
    private func feed(
        _ proof: inout Proof, shownPerSecond: Int, lostPerSecond: Int, decodedPerSecond: Int? = nil, until end: Double = 6
    ) -> (verdict: Proof.Verdict, at: Double)? {
        var t = 0.0
        while t <= end {
            let factor = t
            if let verdict = proof.note(sample(
                t, shown: Int(Double(shownPerSecond) * factor), lost: Int(Double(lostPerSecond) * factor),
                decoded: Int(Double(decodedPerSecond ?? (shownPerSecond + lostPerSecond)) * factor)
            )) { return (verdict, t) }
            t += 0.5
        }
        return nil
    }

    @Test("Gesunder Lauf: Urteil „läuft“ nach 2,0 s, nicht früher")
    func healthyRunsAfterTwoSeconds() {
        var proof = Proof()
        let result = feed(&proof, shownPerSecond: 25, lostPerSecond: 0)
        #expect(result?.verdict == .running)
        #expect(result?.at == 2.0)
    }

    @Test("Defektes Bild (12 gezeigt, 25 verloren je Sekunde): Urteil „läuft nicht“ nach 2,0 s")
    func stuckPictureIsJudgedAfterTwoSeconds() {
        var proof = Proof()
        let result = feed(&proof, shownPerSecond: 12, lostPerSecond: 25)
        #expect(result?.verdict == .notRunning)
        #expect(result?.at == 2.0)
    }

    @Test("Der Anlauf zählt nicht: Verluste in der ersten Sekunde ergeben kein Urteil gegen ein gesundes Fenster")
    func rampUpLossesDoNotCount() {
        var proof = Proof()
        var verdict: Proof.Verdict?
        // Erste Sekunde: 27 verlorene Bilder (gesunder Start am MP4, M10c); danach läuft es.
        for (t, lost, shown) in [(0.0, 0, 0), (0.5, 14, 4), (1.0, 27, 8), (1.5, 27, 20), (2.0, 27, 33)] {
            verdict = proof.note(sample(t, shown: shown, lost: lost, decoded: shown + lost)) ?? verdict
        }
        #expect(verdict == .running)
    }

    @Test("Schwellen: 11 verlorene reichen nicht, 12 mit Verhältnis 1,5 reichen; Verhältnis 1,4 reicht nicht")
    func thresholds() {
        let start = sample(1.0, shown: 0, lost: 0, decoded: 0)
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 0, lost: 11, decoded: 9)) == .running)
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 8, lost: 12, decoded: 20)) == .notRunning)
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 9, lost: 12, decoded: 20)) == .running, "12 < 1,5 × 9")
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 12, lost: 25, decoded: 37)) == .notRunning)
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 20, lost: 6, decoded: 26)) == .running)
    }

    @Test("Zweig „gezeigte 0“: nur mit dekodierten Bildern und Verlusten (spätes Bild und Pufferung sind kein Fehler)")
    func silentPictureBranchNeedsDecodedFrames() {
        let start = sample(1.0)
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 0, lost: 3, decoded: 10)) == .notRunning)
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 0, lost: 0, decoded: 10)) == .running, "ohne Verluste")
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 0, lost: 3, decoded: 9)) == .running, "zu wenig dekodiert")
        #expect(Proof.verdict(from: start, to: sample(2.0, shown: 0, lost: 0, decoded: 0)) == .running, "spätes Bild")
    }

    @Test("Eine Unterbrechung wirft die Proben weg: Das Fenster beginnt neu")
    func interruptionStartsOver() {
        var proof = Proof()
        _ = proof.note(sample(0, shown: 0, lost: 0))
        _ = proof.note(sample(1.0, shown: 12, lost: 25))
        proof.interrupt()
        #expect(proof == Proof(), "ohne Proben, wie neu")
        // Dieselben Zähler gleich danach: Die Basis ist frisch, kein Urteil nach nur 1 s.
        #expect(proof.note(sample(1.5, shown: 18, lost: 38)) == nil)
        #expect(proof.note(sample(2.0, shown: 24, lost: 50)) == nil)
        #expect(proof.note(sample(2.5, shown: 30, lost: 63)) == nil)
        #expect(proof.note(sample(3.0, shown: 36, lost: 75)) == nil)
        #expect(proof.note(sample(3.5, shown: 42, lost: 88)) == .notRunning, "2,0 s nach der frischen Basis")
    }

    @Test("Eine lange Abtastlücke bricht die zusammenhängende Zeit ab (kein negatives Urteil aus zwei fernen Proben)")
    func longGapInterrupts() {
        var proof = Proof()
        _ = proof.note(sample(0))
        _ = proof.note(sample(1.0, shown: 12, lost: 25))
        // 3 s Lücke: Die frühere Folge zählt nicht mehr, die neue Probe ist die neue Basis.
        #expect(proof.note(sample(4.0, shown: 100, lost: 200)) == nil)
        #expect(proof.note(sample(4.5, shown: 106, lost: 213)) == nil)
        #expect(proof.note(sample(5.0, shown: 112, lost: 226)) == nil)
    }

    @Test("Nicht fortschreitende oder rückwärts laufende Zeit ist keine Probe")
    func nonMonotonicTimeIsIgnored() {
        var proof = Proof()
        _ = proof.note(sample(5.0))
        let before = proof
        #expect(proof.note(sample(5.0, shown: 1)) == nil)
        #expect(proof.note(sample(4.0, shown: 2)) == nil)
        #expect(proof == before)
    }

    @Test("Nach dem Urteil beginnt der Beweis von vorn")
    func restartsAfterVerdict() {
        var proof = Proof()
        _ = feed(&proof, shownPerSecond: 12, lostPerSecond: 25)
        #expect(proof == Proof())
    }

    @Test("Das Urteil nennt sein Fenster: Dauer und Zuwächse von gezeigten, verlorenen und dekodierten Bildern (B-986)")
    func judgementCarriesItsWindow() {
        var proof = Proof()
        var judgement: Proof.Judgement?
        var t = 0.0
        while judgement == nil, t <= 6 {
            judgement = proof.judge(sample(t, shown: Int(12 * t), lost: Int(25 * t), decoded: Int(37 * t)))
            t += 0.5
        }
        #expect(judgement?.verdict == .notRunning)
        #expect(judgement?.window == Proof.Window(seconds: 1.0, displayedPictures: 12, lostPictures: 25, decodedVideo: 37))
        #expect(proof == Proof(), "das Urteil hinterlässt keinen Zustand")
    }

    @Test("Rückläufige Zähler ergeben keine negativen Zuwächse")
    func counterRegressionIsClamped() {
        let verdict = Proof.verdict(from: sample(1.0, shown: 50, lost: 50, decoded: 100), to: sample(2.0, shown: 10, lost: 5, decoded: 20))
        #expect(verdict == .running)
    }
}
