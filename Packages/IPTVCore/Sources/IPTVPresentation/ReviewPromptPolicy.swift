import Foundation

/// **Wann die App um eine Bewertung bittet** (Nutzerentscheid 2026-10-19).
///
/// Gefragt wird ab dem dritten Kalendertag, an dem die App benutzt wurde, und höchstens einmal je
/// App-Version. Den Zeitpunkt innerhalb des Tages bestimmt die App: das Schließen des Players, eine
/// natürliche Pause statt des App-Starts, von dem Apple abrät. Apple selbst deckelt den Dialog
/// zusätzlich auf drei Anzeigen pro Jahr und entscheidet, ob er überhaupt erscheint.
///
/// Rein testbar und ohne SwiftUI- oder StoreKit-Bezug; die gerätelokale Ablage übernimmt die App.
public struct ReviewPromptPolicy: Sendable, Equatable, Codable {
    /// Ab so vielen verschiedenen Nutzungstagen darf gefragt werden.
    public static let requiredUsageDays = 3

    /// Anzahl verschiedener Kalendertage mit App-Nutzung.
    public private(set) var usageDayCount: Int
    /// Der zuletzt gezählte Tag als „Jahr-Monat-Tag" im Kalender des Geräts.
    public private(set) var lastUsageDay: String?
    /// Die Version, bei der zuletzt gefragt wurde.
    public private(set) var promptedVersion: String?

    public init(usageDayCount: Int = 0, lastUsageDay: String? = nil, promptedVersion: String? = nil) {
        self.usageDayCount = usageDayCount
        self.lastUsageDay = lastUsageDay
        self.promptedVersion = promptedVersion
    }

    /// Zählt den Tag von `date` als Nutzungstag, jeden Tag nur einmal.
    public mutating func recordUsage(on date: Date, calendar: Calendar) {
        let day = Self.dayKey(for: date, calendar: calendar)
        guard day != lastUsageDay else { return }
        lastUsageDay = day
        usageDayCount += 1
    }

    /// `true`, wenn genug Nutzungstage zusammengekommen sind und in dieser Version noch nicht
    /// gefragt wurde.
    public func shouldPrompt(appVersion: String) -> Bool {
        usageDayCount >= Self.requiredUsageDays && promptedVersion != appVersion
    }

    /// Trägt den Tag von `date` nach und entscheidet dann. Für den Auslöser gedacht: Eine Sitzung,
    /// die über Mitternacht aktiv bleibt, erlebt keinen Wechsel nach `.active` — ohne das Nachtragen
    /// entschiede ein Player-Schließen am neuen Tag mit dem Zählstand von gestern.
    public mutating func isDue(on date: Date, calendar: Calendar, appVersion: String) -> Bool {
        recordUsage(on: date, calendar: calendar)
        return shouldPrompt(appVersion: appVersion)
    }

    public mutating func markPrompted(appVersion: String) {
        promptedVersion = appVersion
    }

    static func dayKey(for date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
