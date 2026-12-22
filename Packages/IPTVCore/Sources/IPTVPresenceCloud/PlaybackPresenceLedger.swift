import Foundation
import IPTVPresence

/// Das Buch der **eigenen** Wiedergabe-Sperren je Anbieter-Konto (B-860 PR 2c). Ein reiner
/// Wertetyp ohne Nebenläufigkeit: Wer ihn hält (`PlaybackPresencePublisher`), serialisiert die
/// Zugriffe; hier steht nur die Regel.
///
/// - **Zähler je Konto:** Mehrere Sperren desselben Kontos (Bild-in-Bild-Rückkehr plus neuer
///   Player) sind eine Präsenz. Die Startzeit setzt die **erste** Sperre; weitere ändern sie nicht.
/// - **Meldung:** `claim` trägt alle aktiven Konten, **jedes mit seiner eigenen Startzeit**, und ist
///   `nil`, sobald keine Sperre mehr besteht (dann schreibt der Dienst idle).
/// - **Übernahme gewinnt immer:** Wurde eine Sperre durch eine fremde Wiedergabe verdrängt und der
///   Nutzer schaut hier weiter, beginnt die neue Sperre frühestens **eine Sekunde nach** dem Start
///   des Verdrängers. Ohne diese Regel stünde ein Gerät mit nachgehender Uhr trotz Nutzerhandlung
///   sofort wieder „früher“ da und würde erneut verdrängt.
public struct PlaybackPresenceLedger: Sendable, Equatable {
    /// Abstand, um den eine Übernahme hinter dem Start des Verdrängers liegt.
    public static let takeoverMargin: TimeInterval = 1

    private struct Hold: Sendable, Equatable {
        var count: Int
        var startedAt: Date
    }

    private var holds: [String: Hold] = [:]
    /// Je Konto: frühester erlaubter Start einer künftigen Sperre (Start des letzten Verdrängers + Marge).
    private var takeoverFloors: [String: Date] = [:]

    public init() {}

    public var isEmpty: Bool { holds.isEmpty }

    /// Wie viele Sperren das Konto gerade hält (B-860 PR 3a: Grundlage des Hinweises vor dem Start auf
    /// Apple TV, wo es keinen Download-Koordinator gibt). 0 für ein unbekanntes Konto.
    public func ownHoldCount(account: String) -> Int {
        holds[account]?.count ?? 0
    }

    /// Die Meldung für den Präsenzdienst; `nil` heißt idle. **Je Konto die Startzeit, mit der wir auch
    /// selbst entscheiden** (`displacements`): Beide Seiten eines Kontokonflikts rechnen so mit denselben Zahlen.
    public var claim: PresenceClaim? {
        guard !holds.isEmpty else { return nil }
        return PresenceClaim(startedAtByAccount: holds.mapValues(\.startedAt))
    }

    /// Eine Sperre auf `account`. Gibt die Startzeit zurück, die für das Konto gilt.
    @discardableResult
    public mutating func begin(account: String, now: Date) -> Date {
        if var hold = holds[account] {
            hold.count += 1
            holds[account] = hold
            return hold.startedAt
        }
        var start = now
        if let floor = takeoverFloors.removeValue(forKey: account) { start = max(now, floor) }
        holds[account] = Hold(count: 1, startedAt: start)
        return start
    }

    /// Gibt eine Sperre zurück; mit der letzten verschwindet das Konto aus der Meldung.
    public mutating func end(account: String) {
        guard var hold = holds[account] else { return }
        if hold.count > 1 {
            hold.count -= 1
            holds[account] = hold
        } else {
            holds.removeValue(forKey: account)
        }
    }

    /// Welche unserer Konten in `snapshot` von einer fremden Wiedergabe verdrängt werden. Merkt sich
    /// je Verdränger die Untergrenze für eine spätere Übernahme (siehe oben). Konten ohne eigene
    /// Sperre kommen nie vor.
    public mutating func displacements(
        in snapshot: PresenceOccupancySnapshot, now: Date
    ) -> [String: PresenceOccupant] {
        guard let ownID = UUID(uuidString: snapshot.ownDeviceID).map({ PresenceDeviceID($0) }) else {
            return [:]
        }
        var result: [String: PresenceOccupant] = [:]
        for (account, hold) in holds {
            guard let foreign = snapshot.overridingPlayback(
                account: account, ownStart: hold.startedAt, ownDeviceID: ownID, now: now
            ) else { continue }
            result[account] = foreign
            let floor = foreign.startedAt.addingTimeInterval(Self.takeoverMargin)
            takeoverFloors[account] = max(takeoverFloors[account] ?? floor, floor)
        }
        return result
    }
}
