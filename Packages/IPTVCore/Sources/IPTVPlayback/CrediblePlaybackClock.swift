import Foundation

/// **Die glaubwürdige VLC-Uhr** (B-930 D2-1, Plan V1.5, A8). Gezählt wird nur, was VLC selbst
/// liest — nie die Ersatzuhr (B-509), die einen Stillstand verdecken würde. Aus derselben Probe
/// folgt das Brauchbarkeitsurteil `everUsable` (`clockEverUsable`).
///
/// Eine Probe gilt **nicht**, wenn
/// - ein Sprung anhängig ist (VLC meldet dann ~2 s lang den Zielwert, M-Messung),
/// - die Zeit negativ ist (TS mit Startversatz: −454 ms) oder die Länge negativ gemeldet wird,
/// - die Zeit über der bekannten Länge liegt,
/// - sie mehr als 1 s hinter der letzten glaubwürdigen Zeit liegt (Rücksprung nach Nachpuffern,
///   gemessen 3,5 s; Replay mit alten Uhrwerten),
/// - sie schneller vorwärts springt, als die Wiedergabe laufen kann (Ausreißer wie 6121909 ms
///   bei unbekannter Länge),
/// - sie die **erste** des Laufs ist und weit von der erwarteten Startstelle liegt (HLS-Ausreißer
///   6104165 ms am Anfang).
///
/// - sie die **erste** nach Replay oder Neuansatz ist und noch den **alten Endstand** zeigt: Beim
///   Replay von `kurz.ts` meldete VLC noch 6,792 s und Position 1 (D0b), obwohl der neue Lauf bei
///   0 beginnt. Der 30-s-Spielraum allein ließe diesen Wert durch und verwürfe den richtigen
///   Wert danach als Rücksprung.
///
/// Nach einem gelandeten Sprung oder einem Neuansatz setzt der Aufrufer die Erwartung mit
/// `rebase(expectedStart:)` neu: Der erste Wert danach muss in der Nähe dieser Stelle liegen und
/// darf nicht der Endstand des vorigen Laufs sein — es sei denn, der Neuansatz beginnt genau dort.
/// Reiner Wert ohne eigene Zeitquelle: Die Aufrufer reichen monotone Zeitstempel herein.
public struct CrediblePlaybackClock: Sendable, Equatable {
    /// Ein Rücksprung bis zu dieser Größe ist Rauschen; darüber wird die Probe verworfen.
    public static let maxBackwardJump: TimeInterval = 1
    /// Spielraum, den die Zeit der ersten Probe von der erwarteten Startstelle abweichen darf.
    public static let firstSampleWindow: TimeInterval = 30
    /// Spielraum für Melde-Intervall und Rundung beim Vorwärtslauf.
    public static let forwardSlack: TimeInterval = 2
    /// So nah an der letzten glaubwürdigen Zeit des vorigen Laufs gilt ein erster Wert als dessen
    /// alter Endstand.
    public static let staleEndMatch: TimeInterval = 0.5
    /// Ab dieser Zeit gilt die Uhr für das Medium als je brauchbar (wie `readVLCClock`).
    public static let usableThreshold: TimeInterval = 0.25

    /// Zwei Proben müssen mindestens so weit auseinander liegen, damit sie einen Lauf belegen.
    public static let minimumProofAdvance: TimeInterval = 0.25
    /// Mindestanteil des Wiedergabetempos, mit dem die Zeit zwischen zwei Belegproben fortschreiten
    /// muss („im Spieltempo", G5): eine fast stehende Uhr belegt nichts.
    public static let minimumRateShare = 0.5

    /// Eine glaubwürdige Probe (Zeit und Uptime) als Bezug der Zwei-Proben-Regel.
    private struct Sample: Sendable, Equatable {
        let time: TimeInterval
        let uptime: TimeInterval
    }

    public private(set) var lastCredibleTime: TimeInterval?
    public private(set) var everUsable = false
    /// **Belegte Zeit (G4/G5):** die jüngste glaubwürdige Zeit, sobald zwei glaubwürdige Proben
    /// **desselben Laufs ohne Sprung dazwischen** im Spieltempo mindestens `minimumProofAdvance`
    /// auseinanderliegen. Eine einzelne Probe belegt nichts. Jeder Sprung und jedes Umsetzen
    /// verwirft die Probenfolge.
    public private(set) var provenTime: TimeInterval?
    private var proofAnchor: Sample?
    private var lastUptime: TimeInterval?
    /// `nil`: Umsetzen ohne Erwartungsstelle (nach einem unbestätigten Sprung) — die erste Probe
    /// wird nur auf Plausibilität geprüft, nicht gegen eine Stelle.
    private var expectedStart: TimeInterval? = 0
    /// Letzte glaubwürdige Zeit vor dem `rebase`: Das ist der Wert, den VLC beim Neustart noch zeigt.
    private var staleEnd: TimeInterval?

    public init() {}

    /// - Parameters:
    ///   - lengthMs: Länge, wie VLC sie meldet (≤ 0: unbekannt; negativ: unbrauchbare Probe).
    ///   - seekPending: ein Sprung ist ausgelöst und noch nicht gelandet.
    /// - Returns: die glaubwürdige Zeit dieser Probe oder `nil`.
    public mutating func observe(
        timeMs: Int, lengthMs: Int, seekPending: Bool, uptime: TimeInterval, rateFactor: Float = 1
    ) -> TimeInterval? {
        if seekPending { discardSamples() }
        guard !seekPending, timeMs >= 0, lengthMs >= 0, uptime.isFinite else { return nil }
        let time = TimeInterval(timeMs) / 1_000
        if lengthMs > 0, time > TimeInterval(lengthMs) / 1_000 + Self.maxBackwardJump { return nil }
        guard isPlausible(time, uptime: uptime, rateFactor: rateFactor) else { return nil }
        lastCredibleTime = time
        lastUptime = uptime
        if time > Self.usableThreshold { everUsable = true }
        noteProofSample(time: time, uptime: uptime, rateFactor: rateFactor)
        return time
    }

    /// Zwei-Proben-Regel: Bezugsprobe halten, bis eine spätere im Spieltempo weit genug fortgeschritten
    /// ist. Steht die Uhr über eine Sekunde, rückt die Bezugsprobe nach (sonst bliebe sie ewig alt).
    private mutating func noteProofSample(time: TimeInterval, uptime: TimeInterval, rateFactor: Float) {
        if provenTime != nil {
            provenTime = time
            return
        }
        guard let anchor = proofAnchor else {
            proofAnchor = Sample(time: time, uptime: uptime)
            return
        }
        let advance = time - anchor.time
        let elapsed = max(uptime - anchor.uptime, 0)
        let rate = rateFactor.isFinite && rateFactor > 0 ? TimeInterval(rateFactor) : 1
        if advance >= Self.minimumProofAdvance, advance >= elapsed * rate * Self.minimumRateShare {
            provenTime = time
        } else if advance >= Self.minimumProofAdvance || elapsed >= 1 {
            proofAnchor = Sample(time: time, uptime: uptime)
        }
    }

    /// Jeder Sprung verwirft die laufende Probenfolge: Was danach kommt, belegt den neuen Ort neu.
    public mutating func discardSamples() {
        proofAnchor = nil
        provenTime = nil
    }

    private func isPlausible(_ time: TimeInterval, uptime: TimeInterval, rateFactor: Float) -> Bool {
        guard let last = lastCredibleTime, let lastUptime else {
            // Ohne Erwartungsstelle (unbestätigter Sprung) gibt es kein Fenster und keinen Altstand.
            guard let expectedStart else { return true }
            guard abs(time - expectedStart) <= Self.firstSampleWindow else { return false }
            if let staleEnd, abs(time - staleEnd) <= Self.staleEndMatch, abs(expectedStart - staleEnd) > Self.staleEndMatch {
                return false
            }
            return true
        }
        if time < last - Self.maxBackwardJump { return false }
        let rate = rateFactor.isFinite && rateFactor > 0 ? TimeInterval(rateFactor) : 1
        let elapsed = max(uptime - lastUptime, 0)
        return time - last <= elapsed * rate + Self.forwardSlack
    }

    /// Nach gelandetem Sprung oder Neuansatz: Die nächste Probe muss bei `expectedStart` liegen.
    /// Die Brauchbarkeit für das Medium bleibt erhalten.
    /// - Parameter vlcTimeAtRebase: Die Roh-Zeit, die VLC im Moment des Neuansatzes noch zeigt
    ///   (der alte Endstand). Fehlt sie, gilt die letzte glaubwürdige Zeit des vorigen Laufs.
    public mutating func rebase(expectedStart: TimeInterval, vlcTimeAtRebase: TimeInterval? = nil) {
        // Ein zweites `rebase` ohne Probe dazwischen behält den Endstand des letzten echten Laufs.
        staleEnd = vlcTimeAtRebase.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? lastCredibleTime ?? staleEnd
        lastCredibleTime = nil
        lastUptime = nil
        discardSamples()
        self.expectedStart = expectedStart.isFinite ? max(expectedStart, 0) : 0
    }

    /// **Umsetzen ohne Erwartungsstelle** (G2/G5, Plan Abschnitt 3): Nach einem unbestätigten Sprung
    /// ist unbekannt, wo VLC wirklich steht — das Ziel darf nicht als Erwartung gelten. Die nächste
    /// Probe wird nur auf Plausibilität geprüft; belegt wird der Ort erst durch zwei Proben im
    /// Spieltempo (`provenTime`). Die Brauchbarkeit bleibt erhalten.
    public mutating func rebaseWithoutExpectation() {
        staleEnd = nil
        lastCredibleTime = nil
        lastUptime = nil
        discardSamples()
        expectedStart = nil
    }

    /// Neues Medium: alles vergessen, auch die Brauchbarkeit.
    public mutating func reset() {
        self = CrediblePlaybackClock()
    }
}
