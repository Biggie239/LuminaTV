import Foundation

/// Zustand der stillen Programm-Erneuerung einer Quelle (B-858).
public struct ProgrammeRefreshState: Sendable, Equatable {
    public let lastRefreshAt: Date?
    public let originRaw: String?
}

/// Ausgang einer stillen Programm-Erneuerung (B-858).
public enum ProgrammeRefreshOutcome: Sendable, Equatable {
    case refreshed(programmeCount: Int)
    /// Kein Feed lieferte Brauchbares, der bisherige Stand bleibt sichtbar.
    case failed
    /// Für diese Quelle ist die Adresse ohne Playlist-Abruf nicht bekannt.
    case unavailable
    /// **Nur bei offenem Freigabeschalter** (B-905 PR 5b, E-7): Die Tabelle erlaubt dieser Playlist keinen
    /// Import in den eigenen Bestand (Entscheidung des Nutzers, kein Fehler). Kein Netz, keine Versuchszeit.
    case nothingToWrite
    /// **Nur bei offenem Freigabeschalter** (B-905 PR 5b, E-7): Der Auftrag wurde überholt — die Anmeldung
    /// wurde nicht zugelassen oder ein neuerer Lauf, eine Änderung oder eine Löschung hat ihn vor dem
    /// Umschwenk ungültig gemacht. Kein Fehler und kein Wort.
    case superseded
}

/// Wann der Programmführer still erneuert wird (B-858). Die Anbieter liefern nur rund anderthalb
/// Tage im Voraus, der Programmführer lief deshalb zwischen zwei Katalog-Importen schlicht ab.
public enum EPGRefreshPolicy {
    public static let refreshInterval: TimeInterval = 12 * 60 * 60
    /// Ein gescheiterter oder unterbrochener Versuch darf den Feed nicht bei jeder Rückkehr in den
    /// Vordergrund neu laden; Anbieter drosseln.
    public static let retryInterval: TimeInterval = 60 * 60
    /// Wie oft eine offene App neu prüft. Sie kann stundenlang im Vordergrund stehen und das Netz
    /// erst später passen; beides löst sonst nichts aus.
    public static let recheckInterval: Duration = .seconds(15 * 60)

    /// `now` vor einem Stempel heißt: Die Uhr wurde zurückgestellt, der Stempel sagt nichts mehr.
    public static func isDue(lastRefreshAt: Date?, lastAttemptAt: Date?, now: Date) -> Bool {
        if let lastAttemptAt, now >= lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < retryInterval {
            return false
        }
        guard let lastRefreshAt, now >= lastRefreshAt else { return true }
        return now.timeIntervalSince(lastRefreshAt) >= refreshInterval
    }

    /// **Fälligkeit mit dem Intervall der Quelle** (B-905 PR 5b, E5): `intervalHours == nil` heißt „nie
    /// ausdrücklich gesetzt“ und gilt als Vorgabe von 12 Stunden, 0 heißt „Nur von Hand“ und ist für die
    /// Automatik nie fällig. Die Versuchssperre (1 Stunde) und der Umgang mit einer zurückgestellten Uhr
    /// sind dieselben wie in der Überladung oben, die unberührt bleibt.
    public static func isDue(
        lastRefreshAt: Date?, lastAttemptAt: Date?, intervalHours: Int?, now: Date
    ) -> Bool {
        let hours = intervalHours ?? Int(refreshInterval / 3600)
        guard hours > 0 else { return false }
        if let lastAttemptAt, now >= lastAttemptAt, now.timeIntervalSince(lastAttemptAt) < retryInterval {
            return false
        }
        guard let lastRefreshAt, now >= lastRefreshAt else { return true }
        return now.timeIntervalSince(lastRefreshAt) >= TimeInterval(hours) * 3600
    }

    /// Dieselbe Netzregel wie die automatische Aktualisierung: kein Mobilfunk, kein Datensparmodus.
    public static func mayDownload(on network: NetworkState) -> Bool {
        network == .unmetered
    }
}
