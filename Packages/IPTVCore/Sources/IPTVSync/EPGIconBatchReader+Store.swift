import Foundation
import SwiftData
import IPTVModels

extension EPGIconBatchReader {
    /// **Der Leser gegen den echten Programmspeicher** (B-904 PR 3).
    ///
    /// Form wie `NowNextBackgroundReader`: Der Store entsteht einmal in einer eigenen Task
    /// (`ProgrammeStore.makeBackground`), jede Lesung läuft aus der losgelösten Task des Lesers
    /// (`performRead`) und ruft `channelIcons(keys:)`. Ein Lesefehler wird geworfen und ist für
    /// den Abnehmer „keine Antwort“, nie „kein Logo“.
    public static func reading(from container: ModelContainer) -> EPGIconBatchReader {
        let store = Task { await ProgrammeStore.makeBackground(modelContainer: container) }
        return EPGIconBatchReader { keys in
            try await store.value.channelIcons(keys: keys)
        }
    }
}
