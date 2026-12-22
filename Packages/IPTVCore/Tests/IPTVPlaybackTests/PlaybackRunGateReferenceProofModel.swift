import Foundation
@testable import IPTVPlayback

/// Ein Punkt der zusammenhängenden Probenfolge des Bildbeweises im Referenzmodell.
struct ProofPoint {
    var t: Double
    var shown: Int
    var lost: Int
    var decoded: Int
}

/// B-930 D2-4: Bildbeweis und Rücksprung im Referenzmodell — aus den Tabellen des Plans (3.2), nicht aus dem
/// Gate-Code. Eigene Namen, eigene Formulierung des Fensters.
extension RefModel {
    /// Die Symbole der Statistikproben und des Sprungendes (K10).
    mutating func applyProofSymbol(_ symbol: RefSymbol) -> [RefTok] {
        switch symbol {
        case .evGap:
            clock += 2.0
            return []
        case .seekLanded, .seekTimedOut:
            seekPending = false
            return []
        default: return flowSample(symbol)
        }
    }

    /// Eine zeitgestempelte Statistikprobe: erst das Urteil des Bildbeweises, dann der gewöhnliche Beleg.
    mutating func flowSample(_ symbol: RefSymbol) -> [RefTok] {
        clock += 0.5
        let lostStep = symbol == .evStuck ? 13 : 0
        shown += 6
        lostTotal += lostStep
        decodedTotal += 6 + lostStep
        guard started else { return [] }
        let proof = judgeProof(videoKnown: symbol != .evFlowNoVideo)
        return reading(audio: 0, picture: 1, clock: false, data: false, absent: false, proof: proof)
    }

    /// Das Urteil, unabhängig vom Gate geschrieben: Die Probenfolge wird zusammenhängend gehalten, das Fenster beginnt eine
    /// Sekunde nach der ersten Probe und misst eine Sekunde.
    mutating func judgeProof(videoKnown: Bool) -> [RefTok] {
        guard proofLive else { return [] }
        let countable = vlcPlaying && !vlcHalted && !wish && !selfHalt && !seekPending && videoKnown
        guard countable else {
            stretch = []
            return []
        }
        if let last = stretch.last, clock - last.t > 1.5 { stretch = [] }
        stretch.append(ProofPoint(t: clock, shown: shown, lost: lostTotal, decoded: decodedTotal))
        guard let first = stretch.first, let start = stretch.first(where: { $0.t - first.t >= 1.0 }),
              clock - start.t >= 1.0 else { return [] }
        let dShown = shown - start.shown
        let dLost = lostTotal - start.lost
        let dDecoded = decodedTotal - start.decoded
        stretch = []
        let stuck = (dLost >= 12 && Double(dLost) >= 1.5 * Double(dShown)) || (dShown == 0 && dDecoded >= 10 && dLost > 0)
        guard stuck else {
            proofLive = false
            matured = true // der Beweis hat „läuft“ gesagt: kein Gegenmittel mehr in diesem Lauf (B3)
            remedyPending = false
            reopens = 0
            return []
        }
        guard takeoverRun else {
            // Stufe 3 im Nicht-Übernahmelauf: nur nach einem Gegenmittel dieses Laufs, höchstens einmal (B6). Sonst beginnt der
            // Beweis von selbst neu.
            guard remedyPending, !stuckConsumed else { return [] }
            stuckConsumed = true
            remedyPending = false
            proofLive = false
            return [.stuckRetry]
        }
        if !rewound {
            rewound = true
            return [.rewind]
        }
        proofLive = false
        return [.stuckRetry]
    }

    /// R-B1: Setzt dieses Fortsetzen ein vor dem Bildbeweis angehaltenes VLC fort? Dann verbraucht es den gemeinsamen Merker.
    mutating func resumeNeedsRewind() -> Bool {
        guard takeoverRun, proofLive, !rewound, vlcHalted || entry != .none else { return false }
        rewound = true
        stretch = []
        return true
    }
}
