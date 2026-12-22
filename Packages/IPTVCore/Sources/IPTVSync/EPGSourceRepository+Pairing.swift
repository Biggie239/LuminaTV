import Foundation
import SwiftData
import IPTVModels

/// **Zu Sitzungsbeginn fehlende eigene EPG-Quelle samt geltender Fassung** (B-905 PR 8, Plan §7.5, B12).
/// Die Kopplung merkt sich die Fassung zu Beginn der Sitzung; wechselt die Fassung zwischenzeitlich
/// über iCloud, wird die verspätete Adresse verworfen statt unter die neue Fassung geschrieben.
public struct EPGPairedAddressTarget: Sendable, Equatable {
    public let entryID: UUID
    public let expectedVersion: UUID

    public init(entryID: UUID, expectedVersion: UUID) {
        self.entryID = entryID
        self.expectedVersion = expectedVersion
    }
}

/// Zustand einer gezielt angefragten eigenen EPG-Quelle vor Sitzungsbeginn (B-905 PR 8).
public enum EPGTargetedLocalAddressState: Sendable, Equatable {
    case missing(expectedVersion: UUID)
    case alreadyPresent
    case gone
    case unreadable
}

/// Ausgang der lokalen Übernahme einer per Kopplung empfangenen EPG-Adresse (B-905 PR 8, A30/B12).
public enum EPGPairedWriteOutcome: Sendable, Equatable {
    /// Erfolgreich gerätelokal unter die erwartete Fassung geschrieben.
    case stored
    /// A30: Adresse lag zum Schreibzeitpunkt bereits lokal vor — bewusst nicht überschrieben.
    case alreadyPresent
    /// B12: Quelle inzwischen gelöscht oder Fassung gewechselt — nichts hinterlassen.
    case undeliverable
}

/// Interner Ausgang für `EPGAddressChange` (Klasse S / AS-5: unterscheidet „vor dem Schreiben
/// entschieden“ von „geschrieben und nach erkannter Fernlöschung wieder geräumt“).
enum EPGPairedWriteResult: Sendable, Equatable {
    case stored
    case alreadyPresent
    case gone
    case versionChanged
    case storedThenGone
}

extension EPGSourceRepository {
    /// **Alle lebenden eigenen EPG-Quellen ohne lokale Adresse** (B-905 PR 8, Plan §7.5).
    /// Liest über einen frischen Kontext und meldet nur Quellen, deren Fehlen im Schlüsselbund
    /// bestätigt ist — ein nicht lesbarer Schlüsselbund gilt nie als fehlend (A-7).
    public func missingLocalAddressTargets() throws -> [EPGPairedAddressTarget] {
        let context = ModelContext(modelContainer)
        let sources = try context.fetch(FetchDescriptor<Source>())
        let rows = try context.fetch(FetchDescriptor<EPGSourceChange>()).map { EPGChangeRow($0) }
        let settings = EPGSettings.fold(rows, livePlaylistIDs: Set(sources.map(\.id)))

        var targets: [EPGPairedAddressTarget] = []
        for entry in settings.liveEntries {
            guard let version = entry.addressVersionID else { continue }
            guard addressStore.versionState(entryID: entry.entryID, version: version) == .absent else { continue }
            let localVersions: Set<UUID>
            do {
                localVersions = Set(try addressStore.versions(entryID: entry.entryID))
            } catch {
                logQuietFailure(error, "epg-pairing-missing-versions")
                continue
            }
            guard entry.resolvableAddressVersion(localVersions: localVersions) == nil else { continue }
            targets.append(EPGPairedAddressTarget(entryID: entry.entryID, expectedVersion: version))
        }
        return targets
    }

    /// Zustand einer einzelnen eigenen EPG-Quelle für den gezielten Kopplungseinstieg:
    /// trennt bestätigtes Fehlen, bestätigte lokale Präsenz, Wegfall/Löschung und Lesefehler.
    public func targetedLocalAddressState(entryID: UUID) throws -> EPGTargetedLocalAddressState {
        let context = ModelContext(modelContainer)
        let sources = try context.fetch(FetchDescriptor<Source>())
        let rows = try context.fetch(FetchDescriptor<EPGSourceChange>()).map { EPGChangeRow($0) }
        let settings = EPGSettings.fold(rows, livePlaylistIDs: Set(sources.map(\.id)))

        guard let entry = settings.entry(entryID), !entry.isDeleted, let version = entry.addressVersionID else {
            return .gone
        }
        switch addressStore.versionState(entryID: entryID, version: version) {
        case .present:
            return .alreadyPresent
        case .unreadable:
            return .unreadable
        case .absent:
            break
        }
        let localVersions: Set<UUID>
        do {
            localVersions = Set(try addressStore.versions(entryID: entryID))
        } catch {
            logQuietFailure(error, "epg-pairing-targeted-versions")
            return .unreadable
        }
        if entry.resolvableAddressVersion(localVersions: localVersions) != nil {
            return .alreadyPresent
        }
        return .missing(expectedVersion: version)
    }

    /// Prüft auf dem Aktor ohne Schreibzugriff, ob die Kopplungs-Übernahme vor dem Schreiben
    /// entfallen muss (B12 gelöscht/Fassung gewechselt, A30 bereits vorhanden). Ein unlesbarer
    /// Schlüsselbund wirft, damit nie blind überschrieben wird.
    func pairedWriteSkipReason(entryID: UUID, expectedVersion: UUID) throws -> EPGPairedWriteResult? {
        let state = try settings()
        guard let entry = state.entry(entryID), !entry.isDeleted else { return .gone }
        guard entry.addressVersionID == expectedVersion else { return .versionChanged }
        switch addressStore.versionState(entryID: entryID, version: expectedVersion) {
        case .present:
            return .alreadyPresent
        case .unreadable:
            throw EPGAddressStoreError.unreadable
        case .absent:
            break
        }
        let localVersions = Set(try addressStore.versions(entryID: entryID))
        if entry.resolvableAddressVersion(localVersions: localVersions) != nil {
            return .alreadyPresent
        }
        return nil
    }

    /// **Apple TV Kopplungs-Empfang** (B-905 PR 8, Plan §7.5, A30, B12, §8 Nr. 13):
    /// Prüft `ResetGate`, Lebendigkeit, erwartete Fassung und lokale Abwesenheit in einem synchronen
    /// Block auf dem Aktor vor dem Schreiben; schreibt gerätelokal unter `expectedVersion` und räumt
    /// sofort wieder auf, falls nach dem Schreiben eine Fernlöschung oder ein Fassungswechsel sichtbar wird.
    func savePairedLocalAddress(
        entryID: UUID, expectedVersion: UUID, address: String
    ) throws -> EPGPairedWriteResult {
        try ResetGate.allowOrThrow()
        guard EPGFeedAddress.validated(address) != nil else { throw EPGSourceError.invalidAddress }
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let skip = try pairedWriteSkipReason(entryID: entryID, expectedVersion: expectedVersion) {
            return skip
        }
        guard let local = addressStore as? any EPGLocalAddressOverwriting else {
            throw EPGAddressStoreError.localOverwriteNotAllowed
        }
        try local.saveLocal(entryID: entryID, version: expectedVersion, address: text)
        let after: EPGSettings.Entry?
        do {
            after = try settings().entry(entryID)
        } catch {
            do { try addressStore.delete(entryID: entryID, version: expectedVersion) } catch {
                logQuietFailure(error, "epg-paired-write-recheck-remove")
            }
            throw error
        }
        guard let after, !after.isDeleted, after.addressVersionID == expectedVersion else {
            do { try addressStore.delete(entryID: entryID, version: expectedVersion) } catch {
                logQuietFailure(error, "epg-paired-write-gone-remove")
            }
            return .storedThenGone
        }
        NotificationCenter.default.post(name: .epgLocalAddressDidStore, object: nil)
        return .stored
    }

    /// Frische Fassaden-Prüfung auf dem Aktor unmittelbar vor dem synchronen Schreibblock (kein `await` dazwischen).
    func guardedSavePairedLocalAddress(
        entryID: UUID, expectedVersion: UUID, address: String, writeGuard: EPGWriteGuard
    ) async throws -> EPGPairedWriteResult {
        try await writeGuard.require()
        return try savePairedLocalAddress(entryID: entryID, expectedVersion: expectedVersion, address: address)
    }
}

extension EPGSourceActions {
    /// Die fehlenden eigenen EPG-Quellen dieses Geräts (leer, solange der Schalter geschlossen ist).
    public func missingLocalAddressTargets() async throws -> [EPGPairedAddressTarget] {
        guard isOffered() else { return [] }
        return try await sources.missingLocalAddressTargets()
    }

    /// Zustand einer gezielt angefragten eigenen EPG-Quelle (`.gone`, solange der Schalter geschlossen ist).
    public func targetedLocalAddressState(entryID: UUID) async throws -> EPGTargetedLocalAddressState {
        guard isOffered() else { return .gone }
        return try await sources.targetedLocalAddressState(entryID: entryID)
    }

    /// Übernimmt eine per Kopplung empfangene EPG-Adresse auf dem Apple TV (A30, B12, §7.2 Punkt 5, §8 Nr. 13).
    /// Nur bei `.stored` startet der Folgeabruf mit den Epochen des Einstiegs.
    public func savePairedLocalAddress(
        entryID: UUID, expectedVersion: UUID, address: String, proceed: @escaping SourceWriteProceed
    ) async throws -> EPGPairedWriteOutcome {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let since = backgroundEpoch
        let epoch = ActivityQuiesce.current.epoch
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        var addressChange = EPGAddressChange(sources: sources, cache: cache)
        addressChange.writeGuard = writeGuard
        if let coordinator = makeCoordinator?() {
            addressChange.localChangeNote = { await coordinator.noteLocalAddressChange(.external(entryID: $0)) }
        }
        let outcome = try await addressChange.savePairedLocalAddress(
            entryID: entryID, expectedVersion: expectedVersion, address: address
        )
        if outcome == .stored {
            startFollowUpSync(entryID: entryID, since: since, epoch: epoch)
        }
        return outcome
    }
}
