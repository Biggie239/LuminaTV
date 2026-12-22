import Foundation

/// Ein Fehlschlag EINER Quelle innerhalb einer sequenziellen Import-Warteschlange (B-520 W6,
/// Option A) — `displayName` für die Anzeige, `reason` der bereits nutzerfreundlich aufbereitete
/// Fehlertext (`ImportFlowController.errorMessage(for:)`, kein Klartext-Secret).
public struct ImportQueueFailure: Sendable, Equatable {
    public let displayName: String
    public let reason: String
    public init(displayName: String, reason: String) {
        self.displayName = displayName
        self.reason = reason
    }
}

/// Ein nicht-fataler TEILFehlschlag EINER Quelle innerhalb einer sequenziellen Warteschlange
/// (B-520 W7, Option A — Produktentscheidung des Users: „Teilfehler als Teilerfolg zeigen"): die
/// Quelle lief grundsätzlich durch (zählt weiter als aktiviert, siehe `ImportQueueSummary.
/// succeededCount`), aber `ImportSummary.partialFailures` war nicht leer (z.B. EPG/VOD/Serien
/// luden nicht). `affectedAreas` trägt bereits einen fertig lokalisierten Bereichs-String (analog
/// zu `ImportQueueFailure.reason`) — die Lokalisierung bleibt bewusst im Apple-Layer, dieses
/// Package-Modul bleibt lokalisierungsfrei.
public struct ImportQueuePartialFailure: Sendable, Equatable {
    public let displayName: String
    public let affectedAreas: String
    public init(displayName: String, affectedAreas: String) {
        self.displayName = displayName
        self.affectedAreas = affectedAreas
    }
}

/// Abschlussbilanz einer mehrteiligen Warteschlange (B-520 W6, Option A: Produktentscheidung des
/// Users) — nur gebaut, wenn `ImportQueueTransition.summaryPhase` entscheidet, dass sie angezeigt
/// werden soll (mehr als eine Quelle UND mindestens ein harter Fehlschlag ODER Teilfehler, W7).
/// `succeededCount` bleibt `total - failures.count` — Teilfehler zählen NICHT als Fehlschlag, ein
/// Teilerfolg ist weiterhin ein Erfolg (ehrliche „N von M"-Zählung).
public struct ImportQueueSummary: Sendable, Equatable {
    public let succeededCount: Int
    public let total: Int
    public let failures: [ImportQueueFailure]
    public let partialFailures: [ImportQueuePartialFailure]
    public init(
        succeededCount: Int,
        total: Int,
        failures: [ImportQueueFailure],
        partialFailures: [ImportQueuePartialFailure] = []
    ) {
        self.succeededCount = succeededCount
        self.total = total
        self.failures = failures
        self.partialFailures = partialFailures
    }
}

/// Reine Zustandsübergänge einer sequenziellen Import-Warteschlange (B-520, Option A) — ausgelagert
/// aus `ImportFlowController`, damit die Übergänge ohne echten Importer/UI unit-testbar sind
/// (`ImportFlowController` liegt in `Apple/Shared` und hat kein eigenes Test-Target). Kein Bezug zu
/// `IPTVPairing` — reine „mehrere Quellen nacheinander importieren"-Logik.
public enum ImportQueueTransition {
    /// Zerlegt eine gewünschte Reihenfolge in „aktuell" + „Rest" beim Start. `nil` bei leerer Liste.
    public static func start(sources: [SourceSnapshot]) -> (current: SourceSnapshot, remaining: [SourceSnapshot])? {
        guard let first = sources.first else { return nil }
        return (first, Array(sources.dropFirst()))
    }

    /// Zieht die nächste Quelle nach Abschluss der aktuellen — `nil`, wenn die Warteschlange leer
    /// ist (letzte Quelle war bereits dran, die terminale `phase` bleibt beim Aufrufer sichtbar).
    public static func advance(remaining: [SourceSnapshot]) -> (next: SourceSnapshot, remaining: [SourceSnapshot])? {
        guard let next = remaining.first else { return nil }
        return (next, Array(remaining.dropFirst()))
    }

    /// 1-basierte Position für die Kopfzeile „Quelle X von N" — `total` bleibt über den ganzen Lauf
    /// konstant, `remainingCount` ist die Länge der Warteschlange NACH Ziehen der aktuellen Quelle.
    public static func position(total: Int, remainingCount: Int) -> (index: Int, total: Int) {
        (total - remainingCount, total)
    }

    /// W6/W7 (Produktentscheidung des Users): entscheidet, ob am Ende der Warteschlange eine
    /// AGGREGIERTE Abschlussbilanz gezeigt wird, oder ob das BISHERIGE Verhalten (einzelne
    /// `.finished`/`.failed`-Anzeige nur für die zuletzt gelaufene Quelle) gilt. Eine Bilanz macht
    /// nur bei MEHR als einer Quelle UND MINDESTENS einem harten Fehlschlag ODER Teilfehler Sinn —
    /// vorher überschrieb `advanceQueueIfNeeded` `phase` bei jedem Fehlschlag sofort mit dem
    /// `.running`-Zustand der nächsten Quelle, sodass frühere Fehlschläge NIE sichtbar wurden. W7
    /// erweitert das um Teilfehler: eine Quelle, die durchlief, aber Teilbereiche nicht laden
    /// konnte, zeigt jetzt ebenfalls eine Bilanz — auch wenn KEIN harter Fehlschlag vorkam.
    public static func summaryPhase(
        total: Int,
        failures: [ImportQueueFailure],
        partialFailures: [ImportQueuePartialFailure] = []
    ) -> ImportQueueSummary? {
        guard total > 1, !failures.isEmpty || !partialFailures.isEmpty else { return nil }
        return ImportQueueSummary(
            succeededCount: total - failures.count,
            total: total,
            failures: failures,
            partialFailures: partialFailures
        )
    }
}
