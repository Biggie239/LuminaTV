import Foundation
import SwiftData
import IPTVModels

/// Der gemeinsame Stapelabschluss des Nachstempelns (B-908 P7-3a-1): Schreibeinheiten, Katalog-Schreibklammer, Speichern.
extension TitleStamping {
    /// **Der gemeinsame Stapelabschluss** (die eine Schreibstelle beider Klassen). Ganze Identitäten werden nach Zeilenzahl
    /// zu Schreibeinheiten gepackt (Summe höchstens die Stapelgröße; eine größere Identität steht allein); eine Identität
    /// passt ganz ins Restbudget oder bleibt unberührt.
    ///
    /// **Die Regel für Titelfelder:** Sie schreibt nur, wer das Nutzerdaten-Tor der Quelle hält (wir kommen aus
    /// `syncedUserData`) **und** die Katalog-Schreibklammer derselben Quelle per **Sofortversuch** bekommen hat
    /// (`SourceWriteGate.withCatalogBracketIfFree`: Katalog-Tor plus Tabellen-Tor geteilt, kein Warten, keine Zählung).
    /// Besetzt heißt: kein Stempel, der Lauf endet mit `.busy`. Vorher hielt der Lauf das Nutzerdaten-Tor und wartete auf die
    /// Katalogtore, hinter einer minutenlangen Heilung oder Programm-Erneuerung (kein Importfenster); damit standen
    /// Favoriten-Tipps und Fortschritts-Takte der Quelle.
    ///
    /// **Der Beleg gilt mit Revision:** `runBatch` hat die Katalog-Revision der Quelle vor den Belegen gemerkt (gerade). In der
    /// Klammer kann kein Katalogschreiber laufen, der Vergleich auf Gleichheit ist dort also atomar mit dem Speichern; ein
    /// Schreiber dazwischen (auch unter gleicher Generation, etwa die Serien-Heilung) macht daraus `.catalog`. In der Klammer
    /// läuft alles synchron: Zulassung, Quelle, Revision, zuweisen, Abbruch prüfen, speichern im epochengeschützten
    /// Reset-Block. Die Klammer umschließt nur diese eine Einheit, nie den Lauf. Ein laufender Import beendet den Lauf
    /// **vor** dem Versuch (solange das Importfenster gilt).
    func commit(
        _ groups: [ProvedGroup], run: Run, context: ModelContext, remaining: Int, into result: inout BatchResult
    ) async throws {
        var left = remaining
        var chosen: [ProvedGroup] = []
        for group in groups {
            if group.count <= left { chosen.append(group); left -= group.count } else { result.capped = true }
        }
        for unit in Self.units(chosen, size: run.limits.batchSize) {
            try Task.checkCancellation()
            if let reason = admission(run) { result.ended = reason; return }
            let outcome = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: run.sourceID) {
                try writeUnit(unit, run: run, context: context)
            }
            switch outcome {
            case .saved(let stamped)?:
                result.stamped += stamped
                Self.seam(.afterSave(stamped))
            case .ended(let reason)?:
                result.ended = reason
                return
            case nil:
                result.ended = .busy
                return
            }
        }
    }

    enum UnitOutcome {
        case saved(Int)
        case ended(EndReason)
    }

    /// Die geschützte Einheit (synchron, unter der Katalog-Schreibklammer).
    func writeUnit(_ unit: [ProvedGroup], run: Run, context: ModelContext) throws -> UnitOutcome {
        if let reason = admission(run) { return .ended(reason) }
        do { try requireSourceExists(run.sourceID, in: context) } catch ImportError.sourceRemoved { return .ended(.source) }
        guard CatalogRevision.shared.value(sourceID: run.sourceID) == run.revision else { return .ended(.catalog) }
        let stamped = unit.reduce(0) { $0 + $1.apply() }
        Self.seam(.beforeSave)
        try Task.checkCancellation()
        guard context.hasChanges else { return .saved(0) }
        let saved = try run.quiesce.performGuardedWrite(sinceEpoch: run.resetEpoch) { try context.saveUnlessResetting() }
        guard saved else {
            context.rollback()
            return .ended(.reset)
        }
        return .saved(stamped)
    }

    /// Ganze Identitäten zu Einheiten packen: Summe höchstens `size`, eine größere Identität allein, Reihenfolge bleibt.
    static func units(_ groups: [ProvedGroup], size: Int) -> [[ProvedGroup]] {
        var units: [[ProvedGroup]] = []
        var current: [ProvedGroup] = []
        var sum = 0
        for group in groups {
            if group.count > size {
                if !current.isEmpty { units.append(current); current = []; sum = 0 }
                units.append([group])
            } else {
                if sum + group.count > size { units.append(current); current = []; sum = 0 }
                current.append(group)
                sum += group.count
            }
        }
        if !current.isEmpty { units.append(current) }
        return units
    }
}
