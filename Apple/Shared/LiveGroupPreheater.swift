import Foundation
import SwiftData
import IPTVSync

/// Bereitet die gruppierte LiveTV-Übersicht früh vor, damit der erste Tab-Wechsel nicht den
/// einmaligen Bestands-Heal abwarten muss. Die View lädt ihre Daten anschließend weiterhin frisch
/// aus dem Repository; dieser Typ hält daher keine UI-Daten und kann keine versteckten Stände zeigen.
@Observable
@MainActor
final class LiveGroupPreheater {
    private var preparedKeys = Set<String>()
    private var inFlightTasks: [String: Task<Void, Never>] = [:]

    /// Koalesziert gleichzeitiges Vorladen aus App-Root und LiveTV-Tab. So startet eine ältere
    /// Quelle nie zwei teure Gruppen-Heals parallel, wenn jemand direkt nach dem App-Start in
    /// LiveTV wechselt.
    func prepare(sourceIDs: [UUID], modelContainer: ModelContainer) async {
        let normalizedSourceIDs = sourceIDs.sorted { $0.uuidString < $1.uuidString }
        guard !normalizedSourceIDs.isEmpty else { return }
        let key = normalizedSourceIDs.map(\.uuidString).joined(separator: "|")

        if preparedKeys.contains(key) {
            return
        }
        if let task = inFlightTasks[key] {
            await task.value
            return
        }

        let task = Task {
            let repository = await ChannelCacheRepository.makeBackground(modelContainer: modelContainer)
            // B-876: Nur Vorwärmen (Gruppen-Heilung, Cache) — das Ergebnis wird verworfen, die Liste
            // selbst liest mit dem echten Sperrstand. `.off` heißt hier nicht „ungeschützt".
            _ = try? await repository.liveGroups(sourceIDs: normalizedSourceIDs, locks: .off)
        }
        inFlightTasks[key] = task
        await task.value
        inFlightTasks[key] = nil
        preparedKeys.insert(key)
    }
}
