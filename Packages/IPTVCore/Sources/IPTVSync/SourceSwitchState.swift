import Foundation

/// Reine, testbare Zustandsmaschine für einen atomaren Quellenwechsel (B-710).
/// Der dauerhafte Wert bleibt bis zum Ende unverändert; `effectiveSourceID` erlaubt der verdeckten
/// Oberfläche trotzdem, bereits die Zielquelle aufzubauen.
public struct SourceSwitchState: Equatable, Sendable {
    public enum Stage: String, CaseIterable, Equatable, Sendable {
        case categories
        case home
        case images

        var successor: Stage? {
            switch self {
            case .categories: .home
            case .home: .images
            case .images: nil
            }
        }
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case preparing(Stage)
        case ready
        case failed
        /// Nach einem Fehlschlag baut die bisherige Quelle wieder auf. Das Overlay bleibt so lange
        /// stehen; sonst würde genau der Ladezustand sichtbar, den der Wechsel verdecken soll.
        case restoringPrevious
    }

    public enum Error: Swift.Error, Equatable {
        case outOfOrder
    }

    public private(set) var phase: Phase = .idle
    public private(set) var previousSourceID: UUID?
    public private(set) var targetSourceID: UUID?
    /// Spiegelt, ob der dauerhafte Wert wegen dieses Wechsels schon auf dem Ziel steht.
    /// Invariante: Gesetzt nur von `complete(.images)`, gelöscht nur von `fail`, `begin` und
    /// `reset` — Zwischenschritte wie `retry` oder ein Neustart lassen die Notiz stehen.
    public private(set) var targetWasCommitted = false
    /// Zählt die Vorgänge, nach denen die Home-Wurzel wieder sichtbar sein MUSS, weil über ihr
    /// eine gepushte Detailseite stehen könnte: der Wechselstart und der Import-Abschluss mit
    /// Quellwechsel. Ausdrücklich NICHT `retry` und `beginRestore` — von dort bis hierher stand
    /// das Overlay ununterbrochen, es kann nichts gepusht worden sein. Ein Zählschritt reißt den
    /// Home-Stack ab; auf dem Rückweg würde er den laufenden Wiederaufbau unter dem
    /// 4-Sekunden-Sicherheitsnetz verwerfen. Monoton — `reset` setzt ihn nicht zurück.
    public private(set) var homeRevealGeneration = 0

    public init() {}

    public var effectiveSourceID: UUID? {
        switch phase {
        case .preparing, .ready:
            targetSourceID
        case .idle, .failed, .restoringPrevious:
            previousSourceID
        }
    }

    public var committedSourceID: UUID? {
        phase == .ready ? targetSourceID : previousSourceID
    }

    /// Entscheidung, wenn sich die Quellenliste ändert, während das Overlay noch steht.
    public enum PresentedReconciliation: Equatable, Sendable {
        /// Nur merken, ob die bisherige Quelle noch da ist — der laufende Wechsel bleibt.
        case trackPrevious(exists: Bool)
        /// Das Ziel ist weg. Das Zurücksetzen des persistierten Werts erledigt `fail`.
        case failMissingTarget(previousExists: Bool)
        /// Der Rückweg hat keine bisherige Quelle mehr; das Overlay muss sofort enden.
        case abortRestore
    }

    /// CloudKit kann die bisherige Quelle löschen, ohne das Ziel anzufassen. Genau das muss der
    /// laufende Wechsel mitbekommen — sonst führt „Zur bisherigen Quelle" auf eine tote ID.
    public func presentedReconciliation<S: Sequence>(
        availableSourceIDs: S
    ) -> PresentedReconciliation where S.Element == UUID {
        let available = Set(availableSourceIDs)
        let previousExists = previousSourceID.map(available.contains) ?? false
        if phase == .restoringPrevious {
            return previousExists ? .trackPrevious(exists: true) : .abortRestore
        }
        // Ein schon angezeigter Fehler darf die Startseite nicht durch einen zweiten `fail`
        // erneut verwerfen. Nur die Verfügbarkeit der bisherigen Quelle nachziehen.
        if phase == .failed {
            return .trackPrevious(exists: previousExists)
        }
        guard let targetSourceID, !available.contains(targetSourceID) else {
            return .trackPrevious(exists: previousExists)
        }
        return .failMissingTarget(previousExists: previousExists)
    }

    public mutating func begin(from previousSourceID: UUID?, to targetSourceID: UUID) {
        self.previousSourceID = previousSourceID
        targetWasCommitted = false
        guard previousSourceID != targetSourceID else {
            self.targetSourceID = nil
            phase = .idle
            return
        }
        self.targetSourceID = targetSourceID
        phase = .preparing(.categories)
        homeRevealGeneration += 1
    }

    /// - Returns: `true`, sobald der Zielwert dauerhaft übernommen werden darf.
    @discardableResult
    public mutating func complete(_ stage: Stage) throws -> Bool {
        guard phase == .preparing(stage) else { throw Error.outOfOrder }
        if let successor = stage.successor {
            phase = .preparing(successor)
            return false
        }
        phase = .ready
        targetWasCommitted = true
        return true
    }

    /// Scheitern und ein schon geschriebenes Ziel aufgeben sind derselbe Vorgang. Der Rückgabewert
    /// ist der zu persistierende Wert; `nil` heißt: der dauerhafte Wert bleibt unverändert.
    /// Bewusst ohne `@discardableResult` — sonst entsteht wieder ein Fehlerweg ohne Rücknahme.
    public mutating func fail(previousExists: Bool) -> String? {
        guard targetSourceID != nil, phase != .restoringPrevious else { return nil }
        phase = .failed
        guard targetWasCommitted else { return nil }
        targetWasCommitted = false
        return previousExists ? previousSourceID?.uuidString ?? "" : ""
    }

    /// - Returns: `true`, wenn auf den Wiederaufbau der bisherigen Quelle gewartet werden muss.
    @discardableResult
    public mutating func beginRestore() -> Bool {
        guard phase == .failed, previousSourceID != nil else { return false }
        phase = .restoringPrevious
        return true
    }

    public mutating func retry() {
        guard phase == .failed, targetSourceID != nil else { return }
        phase = .preparing(.categories)
    }

    /// Der Import hat die aktive Quelle ohne Wechsel-Vorbereitung umgeschaltet. Auch dort kann
    /// eine gepushte Detailseite der alten Quelle über der Startseite stehen bleiben.
    public mutating func revealHomeRoot() {
        homeRevealGeneration += 1
    }

    /// Der Katalog hat sich unter der Vorbereitung geändert: von vorn, aber derselbe Wechsel.
    public mutating func restartPreparation() {
        guard targetSourceID != nil else { return }
        switch phase {
        case .preparing, .ready:
            phase = .preparing(.categories)
        default:
            return
        }
    }

    public mutating func restartHomePreparation() {
        guard targetSourceID != nil else { return }
        switch phase {
        // Auch `.ready`: Der Wert ist schon geschrieben; ein neues Fenster muss Home nachholen.
        case .preparing(.home), .preparing(.images), .ready:
            phase = .preparing(.home)
        default:
            return
        }
    }

    public mutating func reset(committedSourceID: UUID?) {
        phase = .idle
        previousSourceID = committedSourceID
        targetSourceID = nil
        targetWasCommitted = false
    }
}
