import Foundation
import SwiftData
import IPTVModels

/// **Beobachteter Widerruf eines laufenden Auftrags** (B-905 PR 5c, E-2 (b), Plan §23.11).
///
/// Die Auftragsprüfung sieht nur den Zustand **jetzt**. Schaltet der Nutzer eine Quelle aus und wieder ein (oder
/// rutscht sie aus den ersten fünf und wieder hinein), gilt der alte Auftrag danach wieder: gleiche Kennung, gleiche
/// Adressfassung, wirksame Quelle. Hat der Abgleich den Widerruf **beobachtet**, ersetzt er die gespeicherte
/// Auftragskennung — dann bleibt der alte Auftrag ungültig, auch wenn die Lage zurückkehrt.
extension ChannelCacheRepository {
    /// Ersetzt die gespeicherte Auftragskennung des Bestands durch eine frische — **nur wenn sie noch dem
    /// widerrufenen Auftrag gehört** (`attemptID`). Hat inzwischen ein neuerer Auftrag (Vollimport, neuer Abruf,
    /// Adresswechsel) die Kennung geschrieben, bleibt dieser gültig: Der Abgleich entwertet nie einen neueren Auftrag.
    ///
    /// Unter dem Quellen-Tor, demselben, unter dem ein Abruf sich anmeldet und seine Prüfung besteht. Ohne
    /// Besitzer oder ohne Statuszeile gibt es nichts zu entwerten.
    /// - Returns: `true`, wenn die Kennung ersetzt wurde.
    @discardableResult
    func revokeProgrammeOrder(
        storeID: UUID, ifAttemptIs attemptID: UUID, whileAllowed allowed: @Sendable () -> Bool = { true }
    ) async throws -> Bool {
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: storeID, on: sourceWriteGate) {
                // Nach dem Warten auf beide Tore: Besitz (aktueller Koordinator) und Reset-Epoche des Abgleichs gelten noch?
                guard allowed() else { return false }
                do { try requireEPGOwnerRow(storeID) } catch ImportError.sourceRemoved { return false }
                guard let row = try existingProgrammeMetaRow(sourceID: storeID),
                      row.lastProgrammeAttemptID == attemptID else { return false }
                row.lastProgrammeAttemptID = UUID()
                try modelContext.saveUnlessResetting()
                return true
            }
        }
    }
}
