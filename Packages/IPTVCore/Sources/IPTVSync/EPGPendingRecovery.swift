import Foundation
import SwiftData
import IPTVModels

/// Warum die Wiederaufnahme einen Vermerk nicht klären konnte. Der Vermerk bleibt in jedem dieser Fälle stehen.
public enum EPGPendingRecoveryError: Error, Equatable, Sendable {
    /// Die Fassung stand nach dem Löschen noch im Schlüsselbund (oder war nicht lesbar): Ein Vermerk, dessen
    /// Fassung noch existiert, wird nie gelöscht.
    case versionStillPresent
    /// Ein Schreiber dieses Prozesses hat die Fassung noch in Arbeit (nur im Reset ein Fehler, siehe `EPGResetRecovery`).
    case writeInProgress
}

/// **Der Kern der Wiederaufnahme** (B-905 PR 1 R3-2, PR 5c R3-2a): Zu jedem gerätelokalen Vermerk „Anlegen läuft“
/// nennt lokal eine Zeile die Fassung, dann bleibt sie; sonst wird sie gelöscht. Der Vermerk fällt erst, wenn die
/// Fassung nachweislich geklärt ist.
///
/// **Synchron und statisch über einen frischen Kontext** — kein Aktor-Zustand, damit der Start und der Reset
/// (`EPGResetRecovery`) denselben Kern aufrufen. Genau diese zwei Aufrufer gibt es (Plan §23.5 Strukturbeleg 2).
///
/// **A7:** Eine Fassung, die irgendeine Instanz dieses Prozesses gerade schreibt (`EPGInFlightVersions`), wird nie
/// angefasst — auch nicht zwischen der Zeilenprüfung und dem Löschen: Die Prüfung steht **unmittelbar vor dem
/// Löschen** noch einmal da.
enum EPGPendingRecovery {
    struct Result: Equatable {
        /// Zahl der gelöschten verwaisten Fassungen.
        var removed = 0
        /// Vermerke, deren Fassung ein Schreiber dieses Prozesses gerade in Arbeit hat (nicht angefasst).
        var skippedInFlight = 0
    }

    /// - Throws: den ersten Fehler eines Vermerks; alle übrigen werden trotzdem versucht. Ein Fehler lässt den
    ///   Vermerk dieser Fassung für den nächsten Versuch stehen.
    static func recover(addressStore: any EPGAddressStoring, container: ModelContainer) throws -> Result {
        var result = Result()
        var firstError: (any Error)?
        for pending in try addressStore.pendingWrites() {
            guard !EPGInFlightVersions.contains(pending.version) else {
                result.skippedInFlight += 1
                continue
            }
            do {
                if try !rowExists(version: pending.version, in: container) {
                    // Unmittelbar vor dem Löschen noch einmal: Kein Schreiber darf in der Zwischenzeit begonnen haben.
                    guard !EPGInFlightVersions.contains(pending.version) else {
                        result.skippedInFlight += 1
                        continue
                    }
                    try addressStore.delete(entryID: pending.entryID, version: pending.version)
                    // Nachbedingung statt Annahme: Nur ein bestätigtes Fehlen erlaubt, den Vermerk zu löschen.
                    guard addressStore.versionState(entryID: pending.entryID, version: pending.version) == .absent else {
                        throw EPGPendingRecoveryError.versionStillPresent
                    }
                    result.removed += 1
                }
                try addressStore.clearPending(entryID: pending.entryID, version: pending.version)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
        return result
    }

    private static func rowExists(version: UUID, in container: ModelContainer) throws -> Bool {
        let wanted: UUID? = version
        return try ModelContext(container).fetchCount(
            FetchDescriptor<EPGSourceChange>(predicate: #Predicate { $0.addressVersionID == wanted })
        ) > 0
    }
}

/// **Wiederaufnahme im lokalen Reset** (B-905 PR 5c, R3-2a, Nutzerentscheid 2026-12-05 „Reset hält an“).
///
/// Läuft vor dem Löschen der lokalen Schlüsselbund-Konten (Schritt `.deleteLocalKeychain` und
/// `reassertLocalReset`): Dieses Löschen nähme die Vermerke mit, nicht aber die synchronisierten Fassungen — eine
/// Fassung ohne Zeile bliebe für immer verwaist. **Scheitert die Klärung, scheitert der Schritt wiederholbar**; nie
/// wird ein Vermerk gelöscht, dessen Fassung noch existiert. Ein Schreiber dieses Prozesses, der noch schreibt, läuft
/// vorher aus (er rollt sich selbst zurück, sobald der Reset gesperrt hat); bleibt er über die Geduld hinaus, endet
/// der Schritt mit `writeInProgress`.
///
/// **Unabhängig vom Freigabeschalter** — ausgewiesene Ausnahme vom Rückweg (Plan §22).
public struct EPGResetRecovery: AppResetEPGRecovering {
    let container: ModelContainer
    let addressStore: any EPGAddressStoring
    let patience: Duration

    public init(
        container: ModelContainer, addressStore: any EPGAddressStoring = EPGAddressStore.live(),
        patience: Duration = .seconds(2)
    ) {
        self.container = container
        self.addressStore = addressStore
        self.patience = patience
    }

    public func recoverPendingEPGWrites() async throws {
        let deadline = ContinuousClock.now + patience
        while true {
            let result = try EPGPendingRecovery.recover(addressStore: addressStore, container: container)
            if result.skippedInFlight == 0 { return }
            guard ContinuousClock.now < deadline else { throw EPGPendingRecoveryError.writeInProgress }
            try await Task.sleep(for: .milliseconds(25))
        }
    }
}
