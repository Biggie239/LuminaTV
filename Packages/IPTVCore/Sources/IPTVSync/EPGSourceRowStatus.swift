import Foundation

/// Warum der letzte Abruf einer Quelle scheiterte, in den Worten der Liste (Plan §24.8). Die ersten sieben sind die
/// gespeicherten Statuswörter externer Quellen; die letzten beiden kennt nur das Statusbrett dieser Sitzung (N-3).
public enum EPGSourceFailure: Sendable, Equatable, CaseIterable {
    case download, blocked, tooLarge, unpack, notXMLTV, insecureRedirect, write
    /// Anbieter oder Altfeld: der Abruf dieser Sitzung scheiterte.
    case providerFailed
    /// Anbieter oder Altfeld: es gibt kein Programm vom Anbieter.
    case providerUnavailable

    init?(word: EPGProgrammeFailureWord) {
        switch word {
        case .download: self = .download
        case .blocked: self = .blocked
        case .tooLarge: self = .tooLarge
        case .unpack: self = .unpack
        case .notXMLTV: self = .notXMLTV
        case .insecureRedirect: self = .insecureRedirect
        case .write: self = .write
        // Kein Fehler der Anzeige: „Adresse fehlt“ steht über die Adresse (Rang 2), „gekürzt“ ist ein Erfolg (Rang 5).
        case .addressMissing, .truncated: return nil
        }
    }
}

/// **Der Status einer Zeile** (B-905 PR 6a, Plan §24.3, Rangfolge): reiner Wert aus der Zeile und dem Eintrag des
/// Statusbretts. Genau ein Rang gilt; bei Rang 2–5 steht das Alter des letzten Stands als zweite Zeile.
public struct EPGSourceRowStatus: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// 1: Das Brett meldet „wartet“.
        case waiting
        /// 1: Das Brett meldet „läuft“; `count` sind bisher geschriebene Sendungen (nur externe Quellen zählen mit).
        case running(count: Int)
        /// 2: Die Adresse liegt auf diesem Gerät nicht.
        case addressMissing
        /// 3: eingeschaltet, aber nicht unter den ersten fünf.
        case notUsed
        /// 4: Fehlerwort.
        case failed(EPGSourceFailure)
        /// 5: gekürzt auf `count` Sendungen.
        case truncated(count: Int)
        /// 6: zuletzt aktualisiert.
        case updated(Date)
        /// 6: noch nie geladen.
        case notLoaded
    }

    public let phase: Phase
    /// Die zweite Zeile bei Rang 2–5: wann zuletzt aktualisiert wurde.
    public let age: Date?

    /// Öffentlich für Vorschauen aller Zustände (Bild je Phase); die App bildet den Status sonst nur über `resolve`.
    public init(phase: Phase, age: Date?) {
        self.phase = phase
        self.age = age
    }

    /// Die Sendungsgrenze, auf die eine externe Quelle gekürzt wird.
    static let truncationLimit = EPGExternalLimits.standard.programmeCount

    /// - Parameters:
    ///   - row: die Zeile.
    ///   - run: der Eintrag des Statusbretts **zu ihrem Ziel**; ein Eintrag eines anderen Ziels zählt nicht.
    /// - Returns: `nil`, wenn die Zeile keinen Status trägt: **Eine ausgeschaltete Zeile zeigt keinen Ladestand**
    ///   (Nutzerentscheid 2026-12-06, gleich für Anbieter, eigene Quelle und Altfeld) — außer ein Abruf läuft gerade
    ///   oder die Adresse fehlt bestätigt auf diesem Gerät (das ist kein Ladestand, sondern ein Handlungshinweis).
    public static func resolve(row: EPGSourceRow, run: EPGRunStatus?) -> EPGSourceRowStatus? {
        let run = run.flatMap { $0.target == row.target ? $0 : nil }
        if !row.isOn, !(run?.isInProgress ?? false) {
            return row.address == .missing ? EPGSourceRowStatus(phase: .addressMissing, age: nil) : nil
        }
        // 1: Brett
        if let run {
            switch run.phase {
            case .waiting: return EPGSourceRowStatus(phase: .waiting, age: nil)
            case .running(let count): return EPGSourceRowStatus(phase: .running(count: count), age: nil)
            case .finished: break
            }
        }
        let age = row.lastRefreshAt
        // 2: Adresse fehlt (nur ein bestätigtes Fehlen; „unbekannt“ ist nie „fehlt“)
        if row.address == .missing { return EPGSourceRowStatus(phase: .addressMissing, age: age) }
        // 3: eingeschaltet, nicht wirksam
        if row.kind == .own, row.isOn, !row.isEffective { return EPGSourceRowStatus(phase: .notUsed, age: age) }
        // 4: Fehlerwort — eigene Quellen aus dem Speicher, Anbieter und Altfeld nur aus dem Brett dieser Sitzung
        if let failure = failure(of: row, run: run) { return EPGSourceRowStatus(phase: .failed(failure), age: age) }
        // 5: gekürzt
        if row.kind == .own, row.storedFailure == .truncated {
            return EPGSourceRowStatus(phase: .truncated(count: truncationLimit), age: age)
        }
        // 6: Alter
        if let age { return EPGSourceRowStatus(phase: .updated(age), age: nil) }
        return EPGSourceRowStatus(phase: .notLoaded, age: nil)
    }

    private static func failure(of row: EPGSourceRow, run: EPGRunStatus?) -> EPGSourceFailure? {
        switch row.kind {
        case .own:
            return row.storedFailure.flatMap { EPGSourceFailure(word: $0) }
        case .provider, .legacy:
            guard case .finished(let result)? = run?.phase else { return nil }
            switch result {
            case .failed: return .providerFailed
            case .unavailable: return .providerUnavailable
            case .updated, .nothingToWrite, .superseded: return nil
            }
        }
    }

    /// Was VoiceOver ansagt (U-10): nur Beginn und Ende eines Abrufs — kein Fortschritt, kein Warten.
    public enum Announcement: Sendable, Equatable {
        case started
        case ended
    }

    public static func announcement(from previous: EPGSourceRowStatus?, to next: EPGSourceRowStatus?) -> Announcement? {
        let before = previous?.isRunning ?? false
        let after = next?.isRunning ?? false
        if !before, after { return .started }
        if before, !after { return .ended }
        return nil
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }
}

private extension EPGRunStatus {
    var isInProgress: Bool {
        switch phase {
        case .waiting, .running: true
        case .finished: false
        }
    }
}
