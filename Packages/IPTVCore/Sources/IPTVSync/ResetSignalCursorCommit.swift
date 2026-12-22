import Foundation

/// **Der eine fail-closed Schreibweg für die Nummer** eines ferngesteuerten Resets (B-743), geteilt
/// von `AppResetEngine` und `AppResetEmergencyWipe` (B-886).
///
/// Ein fehlender Cursor-Speicher ist für einen Fern-Scope ein Fehler, nie ein stilles Nichts.
/// Die Basislinie bleibt erhalten: Sie sagt, ab wann dieses Gerät Signale für sich gelten lässt,
/// und das ändert ein ausgeführter oder aufgegebener Lauf nicht.
enum ResetSignalCursorCommit {
    static func commit(number: Int, to cursorStore: (any ResetSignalCursorStoring)?) throws {
        guard let cursorStore else {
            throw AppResetEngine.BroadcastError.keinCursorSpeicher
        }
        let vorher = try cursorStore.load()
        try cursorStore.save(
            ResetSignalCursor(
                executedNumber: max(number, vorher?.executedNumber ?? 0),
                baselineDate: vorher?.baselineDate ?? Date(timeIntervalSince1970: 0)
            )
        )
    }
}
