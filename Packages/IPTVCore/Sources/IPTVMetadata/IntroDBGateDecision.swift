import Foundation
import IPTVModels

/// Warum der Zugang einen Abruf bei IntroDB nicht startet (B-907). Geschlossene Menge, keine Texte.
enum IntroDBDenial: Error, Sendable, Equatable {
    /// Der Schalter „Überspringen-Knopf anzeigen“ ist aus.
    case disabled
    /// Kein Netz erkannt.
    case offline
    /// Eine Server-Pause (`429`) läuft.
    case serverPause(until: Date)
    /// Dieses Gerät hat seine Abrufe des UTC-Tages verbraucht.
    case deviceLimit
    /// Mehrere Fehler in Folge — alle Abrufe pausieren.
    case generalCooldown
    /// Diese Folge hatte kürzlich einen Fehler.
    case episodeCooldown
    /// Es läuft schon so viele Abrufe, wie gleichzeitig erlaubt sind.
    case busy
}

/// Die Zahlen des Zugangs (Plan 3.4) — benannte Konstanten.
enum IntroDBGateRules {
    /// Abrufe je UTC-Tag und Gerät.
    static let dailyLimit = 100
    /// Abrufe gleichzeitig.
    static let maxConcurrent = 1
    /// Fehlerpause je Folge.
    static let episodeErrorPause: TimeInterval = 15 * 60
    static let failuresBeforeGeneralPause = 3
    /// Pause für alle Abrufe nach `failuresBeforeGeneralPause` Fehlern in Folge.
    static let generalErrorPause: TimeInterval = 10 * 60
    /// `429` ohne `Retry-After`.
    static let unspecifiedRateLimitPause: TimeInterval = 15 * 60
    /// Jede Server-Pause ist ab dem Setzen auf 24 Stunden gedeckelt.
    static let pauseCap: TimeInterval = 24 * 60 * 60
    /// Größe der Fehlerpausen-Tabelle je Folge (nur Arbeitsspeicher).
    static let episodeCooldownCapacity = 200

    /// Zeilendeckel der Tabelle (Regel 7).
    static let rowLimit = 5_000
    /// Zeilen, die älter sind, werden beim Dienststart geräumt.
    static let maxRowAge: TimeInterval = 365 * 24 * 60 * 60
    /// Höchstens so viele Zeilen löscht ein Aufräumschritt auf einmal.
    static let trimBatchSize = 500
    /// Höchstzahl der Stapel, die das Aufräumen beim Dienststart in einem Zug löscht.
    static let maxPruneBatches = 10

    /// Dauer einer Server-Pause: `Retry-After`, sonst 15 Minuten; auf `pauseCap` gedeckelt. Reine Funktion.
    static func serverPauseDuration(retryAfter: TimeInterval?) -> TimeInterval {
        let raw: TimeInterval
        if let retryAfter, retryAfter.isFinite, retryAfter > 0 {
            raw = retryAfter
        } else {
            raw = unspecifiedRateLimitPause
        }
        return min(raw, pauseCap)
    }
}

/// Eine vom Server verhängte Pause (`429`) als **Wanduhrzeit**, damit sie einen Neustart übersteht.
struct IntroDBServerPause: Codable, Equatable, Sendable {
    static let key = "introdbServerPause"

    var until: Date
    /// Zeitpunkt des Setzens — Anker für den Uhr-Rücksprung und den 24-Stunden-Deckel.
    var setAt: Date

    /// Restdauer; `nil` ohne laufende Pause. Eine zurückgestellte Uhr lässt die ursprüngliche Dauer ab jetzt
    /// neu laufen; nie mehr als `pauseCap`.
    func remaining(now: Date) -> TimeInterval? {
        let duration = max(0, until.timeIntervalSince(setAt))
        let remaining = now < setAt ? duration : until.timeIntervalSince(now)
        let capped = min(remaining, IntroDBGateRules.pauseCap)
        return capped > 0 ? capped : nil
    }

    static func read(defaults: UserDefaults) -> IntroDBServerPause? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(IntroDBServerPause.self, from: data)
    }

    /// Nur in einem zugelassenen Schreibabschnitt von `EpisodeSegmentService`.
    func write(defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// Tageszähler der Abrufe dieses Geräts (UTC-Tag).
struct IntroDBDayCounter: Equatable, Sendable {
    static let key = "introdbDayCounter"

    /// Tage seit 1970-01-01 UTC.
    var day: Int
    var count: Int

    static func utcDay(of date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// Der Zähler beginnt neu, sobald der heutige Tag **größer** ist als der gespeicherte. Liegt der
    /// gespeicherte Tag in der Zukunft (Uhr zurückgestellt), bleibt der Zähler stehen.
    func effectiveCount(on today: Int) -> Int {
        today > day ? 0 : count
    }

    func incremented(on today: Int) -> IntroDBDayCounter {
        today > day ? IntroDBDayCounter(day: today, count: 1) : IntroDBDayCounter(day: day, count: count + 1)
    }

    static func read(defaults: UserDefaults) -> IntroDBDayCounter? {
        guard let raw = defaults.dictionary(forKey: key),
              let day = raw["day"] as? Int, let count = raw["count"] as? Int, count >= 0
        else { return nil }
        return IntroDBDayCounter(day: day, count: count)
    }

    /// Nur in einem zugelassenen Schreibabschnitt von `EpisodeSegmentService`.
    func write(defaults: UserDefaults) {
        defaults.set(["day": day, "count": count], forKey: Self.key)
    }
}

/// Wie lange eine gespeicherte Antwort gilt (Plan 3.4). Reine Funktion.
///
/// Frisch heißt **jünger als** die Frist. Ein `fetchedAt` in der Zukunft (Uhr zurückgestellt) ist **nicht**
/// frisch — sonst bliebe ein Eintrag bis zur Gegenwart des falschen Zeitstempels gültig.
enum IntroDBFreshness {
    static let foundMaxAge: TimeInterval = 30 * 24 * 60 * 60
    static let notFoundMaxAge: TimeInterval = 7 * 24 * 60 * 60
    static let invalidMaxAge: TimeInterval = 24 * 60 * 60

    static func maxAge(of kind: EpisodeSegmentsResultKind) -> TimeInterval {
        switch kind {
        case .found: foundMaxAge
        case .notFound: notFoundMaxAge
        case .invalid: invalidMaxAge
        }
    }

    static func isFresh(kind: EpisodeSegmentsResultKind, fetchedAt: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        guard age >= 0 else { return false }
        return age < maxAge(of: kind)
    }
}

/// Die Entscheidung des Zugangs als reine Funktion: Zustand + Zeit → erlaubt oder verweigert.
enum IntroDBGateDecision {
    struct Inputs: Sendable {
        var now: Date
        var isEnabled = true
        var isOnline = true
        /// Restdauer einer laufenden Server-Pause, `nil` ohne Pause.
        var serverPauseRemaining: TimeInterval?
        /// Abrufe dieses Geräts am heutigen UTC-Tag.
        var dayCount = 0
        var generalCooldownActive = false
        var episodeCooldownActive = false
        /// Abrufe, die schon laufen (ohne den, um den es geht).
        var fetchesRunning = 0
    }

    /// `nil` heißt erlaubt. Reihenfolge: Schalter, Netz, Server-Pause, Tagesdeckel, Fehlerpausen, Gleichzeitigkeit.
    static func denial(for inputs: Inputs) -> IntroDBDenial? {
        if !inputs.isEnabled { return .disabled }
        if !inputs.isOnline { return .offline }
        if let remaining = inputs.serverPauseRemaining, remaining > 0 {
            return .serverPause(until: inputs.now.addingTimeInterval(remaining))
        }
        if inputs.dayCount >= IntroDBGateRules.dailyLimit { return .deviceLimit }
        if inputs.generalCooldownActive { return .generalCooldown }
        if inputs.episodeCooldownActive { return .episodeCooldown }
        if inputs.fetchesRunning >= IntroDBGateRules.maxConcurrent { return .busy }
        return nil
    }
}
