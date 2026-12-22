import Foundation
import IPTVModels

/// **Das feste Statuswort des letzten Abrufs einer externen EPG-Quelle** (B-905, Plan §3.4).
///
/// Geschlossene Wortliste: Gespeichert wird nur dieses Wort, nie eine Adresse und nie ein
/// Fehlertext (Plan §8 Nr. 5). `truncated` ist kein Fehler, sondern der Hinweis „auf 300.000
/// Sendungen gekürzt" neben einem gelungenen Abruf (Plan §6.2, Status „Gekürzt auf …").
public enum EPGProgrammeFailureWord: String, Sendable, CaseIterable, Equatable {
    /// Netz- oder Serverfehler ohne eigenes Wort.
    case download
    /// Die Gegenstelle lehnt ab oder drosselt (HTTP 401, 403, 429, 451).
    case blocked
    /// Download über 128 MiB oder entpackte Datei über 384 MiB (`EPGExternalLimits`).
    case tooLarge
    /// Entpacken scheitert.
    case unpack
    /// Kein XMLTV (bekannte Fremdsignatur oder nicht lesbares XML).
    case notXMLTV
    /// Weiterleitung von HTTPS auf HTTP oder zu viele Sprünge.
    case insecureRedirect
    /// Schreiben in den lokalen Speicher scheitert.
    case write
    /// Die Adresse liegt auf diesem Gerät nicht vor.
    case addressMissing
    /// Gelungen, aber auf 300.000 Sendungen gekürzt.
    case truncated

    /// Liest einen gespeicherten Rohwert. **Ein unbekannter Wert ergibt `nil`, nie einen Absturz**
    /// — etwa ein Wort aus einer späteren App-Fassung.
    public init?(storedRaw: String?) {
        guard let storedRaw else { return nil }
        self.init(rawValue: storedRaw)
    }
}

extension CachedSourceMeta {
    /// Das Statuswort des letzten Abrufs als Typ; unbekannte Rohwerte lesen sich als `nil`.
    public var programmeFailureWord: EPGProgrammeFailureWord? {
        get { EPGProgrammeFailureWord(storedRaw: lastProgrammeFailureRaw) }
        set { lastProgrammeFailureRaw = newValue?.rawValue }
    }
}

/// Lesbarer Stand des letzten Abrufversuchs einer Quelle.
struct EPGProgrammeAttemptStatus: Sendable, Equatable {
    var attemptAt: Date?
    var attemptID: UUID?
    var failureWord: EPGProgrammeFailureWord?
    var refreshedAt: Date?
}
