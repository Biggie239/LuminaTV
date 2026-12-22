import Foundation
import SwiftData
import IPTVModels

// MARK: - Ergebnisse

/// Ergebnis von `SourceMutationFunnel.create`.
public enum SourceCreateResult: Sendable, Equatable {
    case created(SourceSnapshot)
    /// Die Freigabe fehlte vor dem verbindlichen Beginn: nichts verändert.
    case refused
    /// Nichts angelegt (weder Zeile noch Secret).
    case failed
    /// Keine Zeile angelegt, **aber das vorab geschriebene Secret ließ sich nicht entfernen** (Zeile 12):
    /// Es bleibt unter dieser Referenz liegen. `SourceMutationFunnel.discardOrphanedSecret` räumt genau
    /// diese Referenz wiederholbar auf.
    case failedSecretLeftBehind(UUID)
}

/// Ergebnis von `SourceMutationFunnel.update`.
public enum SourceUpdateResult: Sendable, Equatable {
    case updated(SourceSnapshot)
    /// Die Quelle gibt es nicht mehr; ein eventuell geschriebenes Secret ist wieder entfernt.
    case sourceMissing
    case refused
    /// Nichts verändert, oder ein Fehler nach dem Secret wurde vollständig zurückgenommen (altes Secret
    /// wiederhergestellt bzw. neues entfernt). Auch: mehrdeutiger oder unlesbarer Ausgangsstand — dann
    /// wird vor jeder Änderung abgebrochen.
    case failed
    /// Nach dem Secret ging etwas schief **und die Rücknahme scheiterte ebenfalls**: Das Secret kann vom
    /// Stand der Zeile abweichen. Kein vorgetäuschtes Zurückrollen; Aufrufer melden das eigens.
    case rollbackFailed
}

/// Ergebnis von `SourceMutationFunnel.delete`.
public enum SourceDeleteResult: Sendable, Equatable {
    case removed
    /// Die Zeile war im Tor schon weg; Aufräumen lief erst nach frischer Prüfung.
    case alreadyMissing
    case refused
    /// Das Zeilenlöschen scheiterte: Secret und Cache unberührt, wiederholbar.
    case failed
}

/// Ergebnis von `SourceMutationFunnel.replace`.
public enum SourceReplaceResult: Sendable, Equatable {
    case replaced(SourceSnapshot)
    /// Vor dem verbindlichen Beginn verweigert; `stale` sagt, ob die alte Quelle noch steht.
    case refused(stale: Stale)
    /// Das Zeilenlöschen der alten Quelle scheiterte: Verweis behalten, wiederholbar.
    case deleteFailed
    /// Die alte Quelle ist bestätigt weg, die neue wurde nicht angelegt: Verweis leeren.
    case createFailed
    /// Wie `createFailed`, aber das für die neue Quelle geschriebene Secret ließ sich nicht entfernen.
    case createFailedSecretLeftBehind(UUID)

    public enum Stale: Sendable, Equatable { case present, missing }
}

/// Eine neue Quelle. `secret == nil` oder leer: keine Zugangsdaten.
public struct SourceDraft: Sendable {
    public let kind: SourceKind
    public let displayName: String
    public let secret: Data?
    /// iPhone/iPad: Marker „Programmführer-Adresse erwartet" (B-733). `nil`: Marker nicht anfassen (tvOS).
    public let epgOverrideExpected: Bool?

    public init(kind: SourceKind, displayName: String, secret: Data?, epgOverrideExpected: Bool? = nil) {
        self.kind = kind
        self.displayName = displayName
        self.secret = secret
        self.epgOverrideExpected = epgOverrideExpected
    }
}

/// Eine Änderung an einer bestehenden Quelle. `secret == nil`: Zugangsdaten bleiben.
public struct SourceEditRequest: Sendable {
    public let id: UUID
    /// `nil`: Name bleibt (reine Zugangsdaten-Änderung).
    public let displayName: String?
    public let secret: Data?
    public let epgOverrideExpected: Bool?
    /// Kopplung: die ausgewählte Zielreferenz. `nil`: keine Erwartung. Weicht die im Tor maßgebliche
    /// Referenz davon ab, scheitert der Auftrag vor jeder Änderung (Plan 9b, Zeile 20).
    public let expectedCredentialRef: UUID?
    /// B-905 PR 4, Plan §5.4 (A27): Beim Schreiben der neuen Nutzlast wird die Altadresse **neu aus dem
    /// Zugangsspeicher gelesen** — im Tor, unmittelbar vor dem Schreiben — und in die neue Nutzlast
    /// übernommen, statt die beim Öffnen des Formulars geladene zu verwenden. Eine Adresse, die inzwischen
    /// aus iCloud eintraf, geht so nicht verloren. Fehlt die gespeicherte Nutzlast, wird geschrieben, was
    /// eingegeben wurde. Der Marker bleibt unberührt (`epgOverrideExpected` nicht setzen). Ab Werk aus;
    /// das Formular setzt es erst, wenn sein Altfeld-Eingabefeld entfällt (B-905 PR 6).
    public let carryLegacyEPGAddress: Bool

    public init(
        id: UUID, displayName: String?, secret: Data?, epgOverrideExpected: Bool? = nil,
        expectedCredentialRef: UUID? = nil, carryLegacyEPGAddress: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.secret = secret
        self.epgOverrideExpected = epgOverrideExpected
        self.expectedCredentialRef = expectedCredentialRef
        self.carryLegacyEPGAddress = carryLegacyEPGAddress
    }
}

/// Schritte, nach denen die Testnaht `afterStep` aufgerufen wird.
enum SourceMutationStep: Sendable, Equatable {
    case gateEntered, referenceRead, secretWritten, rowWritten, rowDeleted
    case secretDeleted, cacheCleared, secretRestored
    /// Ein Hinweis-Secret bleibt, weil eine andere Quelle es noch trägt (keine Mutation).
    case secretKept
    /// Das Hinweis-Secret war schon weg (Nicht-Ereignis, keine Mutation).
    case secretAlreadyGone
    /// Beobachtbare Teilfehler des Aufräumens (best effort, protokolliert; Plan 9b, Zeile 9).
    case secretDeleteFailed, cacheClearFailed
}

// MARK: - Trichter

/// **Der eine Schreibweg für Quellen** (B-906 PR A, Plan 9b): Anlegen, Ändern, Löschen und Ersetzen
/// laufen ausschließlich hier durch — Zeile, Secret und Cache an einer Stelle statt verteilt auf App
/// und Paket.
///
/// - **Tor je Quelle:** `SourceWriteGate.sourceLifecycle` (äußerstes Tor), dann `syncedUserData` im
///   Repository, dann `shared` im Cache. `replace` hält das Tor der alten Quelle bis nach der Neuanlage.
/// - **Verbindlicher Beginn:** `proceed` wird vor jedem Schritt gefragt, solange nichts verändert ist,
///   danach nie mehr. Ist der erste Schritt ein Secret, liegen Prüfung und Schreiben in einem
///   synchronen `MainActor.run`-Abschnitt; ist es die Zeile, prüft das Repository und schreibt ohne
///   Suspension dazwischen.
/// - **Referenz im Tor:** Zeile und `credentialRef` werden im Tor gelesen; `credentialHint` gilt nur,
///   wenn die Zeile schon fehlt.
/// - **Abbruchfest:** Jeder Auftrag läuft in einem eigenen `Task`; ein Abbruch der Ansichts-Aufgabe
///   bleibt wirkungslos.
public struct SourceMutationFunnel: Sendable {
    typealias AfterStep = @Sendable (SourceMutationStep) async -> Void
    /// Rückgabe: `true` nur, wenn nachweislich Zeilen gelöscht wurden (Zeile 24).
    typealias CacheClear = @Sendable (UUID, SourceWriteProceed?) async throws -> Bool

    let container: ModelContainer
    let store: any CredentialStoring
    let proceed: SourceWriteProceed
    let repository: SourceRepository
    let cacheClear: CacheClear
    let afterStep: AfterStep
    /// Wer vom Löschen einer Quelle abhängt (Abschnitts-Dienst); ab Werk niemand.
    let deletionObserver: SourceDeletionObserver

    public init(
        container: ModelContainer, store: any CredentialStoring, proceed: @escaping SourceWriteProceed,
        deletionObserver: SourceDeletionObserver = .none
    ) {
        self.init(
            container: container, store: store, proceed: proceed,
            repository: SourceRepository(modelContainer: container),
            cacheClear: { id, proceed in
                try await ChannelCacheRepository.make(modelContainer: container).removeAll(sourceID: id, proceed: proceed)
            },
            afterStep: { _ in },
            deletionObserver: deletionObserver
        )
    }

    init(
        container: ModelContainer, store: any CredentialStoring, proceed: @escaping SourceWriteProceed,
        repository: SourceRepository, cacheClear: @escaping CacheClear, afterStep: @escaping AfterStep,
        deletionObserver: SourceDeletionObserver = .none
    ) {
        self.container = container
        self.store = store
        self.proceed = proceed
        self.repository = repository
        self.cacheClear = cacheClear
        self.afterStep = afterStep
        self.deletionObserver = deletionObserver
    }

    // MARK: Öffentliche Aufträge (je ein eigener Task)

    public func create(_ draft: SourceDraft) async -> SourceCreateResult {
        let task = Task { await runLocked(on: UUID(), fallback: .failed) { id in
            await self.createLocked(draft, newID: id, started: false)
        } }
        return await task.value
    }

    public func update(_ edit: SourceEditRequest) async -> SourceUpdateResult {
        let task = Task { await runLocked(on: edit.id, fallback: .failed) { _ in await self.updateLocked(edit) } }
        return await task.value
    }

    /// B-905 PR 7c (AT-1): Ändert oder leert die lokale XMLTV-Altadresse
    /// einer M3U-Quelle gegen den aktuellen Stand. Vor dem Schreiben werden Zeile, Referenz, Freigabe
    /// und Secret frisch geprüft; nach dem Schreiben wird der Zeilenstand (Existenz, Referenz, Marker)
    /// erneut bestätigt und bei einem zwischenzeitlichen Konflikt das vorherige Secret zurückgerollt.
    public func updateLegacyEPGOverride(
        id: UUID, newOverrideURL: String, epgSourcesOffered: Bool
    ) async -> SourceUpdateResult {
        let task = Task { await runLocked(on: id, fallback: .failed) { _ in
            await self.updateLegacyEPGOverrideLocked(
                id: id, newOverrideURL: newOverrideURL, epgSourcesOffered: epgSourcesOffered
            )
        } }
        return await task.value
    }

    public func delete(sourceID: UUID, credentialHint: UUID?) async -> SourceDeleteResult {
        let task = Task { await runLocked(on: sourceID, fallback: .failed) { _ in
            switch await self.deleteLocked(sourceID, hint: credentialHint) {
            case .removed: return SourceDeleteResult.removed
            case .alreadyMissing: return .alreadyMissing
            case .refused: return .refused
            case .failed: return .failed
            }
        } }
        return await task.value
    }

    public func replace(
        staleID: UUID, credentialHint: UUID?, with draft: SourceDraft
    ) async -> SourceReplaceResult {
        let task = Task { await runLocked(on: staleID, fallback: SourceReplaceResult.deleteFailed) { _ in
            switch await self.deleteLocked(staleID, hint: credentialHint) {
            case .refused(let rowPresent): return .refused(stale: rowPresent ? .present : .missing)
            case .failed: return .deleteFailed
            case .removed:
                return await self.replaceCreate(draft, started: true)
            case .alreadyMissing(let mutated):
                // `mutated`: erst eine tatsächliche Mutation (Secret entfernt, Cache geräumt) macht den
                // Beginn verbindlich; sonst prüft das Anlegen die Freigabe selbst (Zeile 22).
                return await self.replaceCreate(draft, started: mutated)
            }
        } }
        return await task.value
    }

    /// Anlegen der Ersatzquelle unter dem Tor der alten Quelle. `started`: der verbindliche Beginn liegt
    /// hinter uns (nur nach einer tatsächlichen Mutation, `hasMutated`).
    private func replaceCreate(_ draft: SourceDraft, started: Bool) async -> SourceReplaceResult {
        switch await createLocked(draft, newID: UUID(), started: started) {
        case .created(let snapshot): return .replaced(snapshot)
        case .refused: return started ? .createFailed : .refused(stale: .missing)
        case .failed: return .createFailed
        case .failedSecretLeftBehind(let ref): return .createFailedSecretLeftBehind(ref)
        }
    }

    /// Räumt ein beim Anlegen zurückgebliebenes Secret (Zeile 12) wiederholbar auf. Nur eine Referenz,
    /// auf die **keine** Quelle zeigt, wird entfernt. Reines Aufräumen eigenen Mülls: keine Freigabe nötig.
    public func discardOrphanedSecret(credentialRef: UUID) async -> Bool {
        guard let referenced = try? await repository.isReferenced(credentialRef, byOtherThan: UUID()),
              !referenced else { return false }
        guard store.remove(credentialRef: credentialRef) else {
            await afterStep(.secretDeleteFailed)
            return false
        }
        await afterStep(.secretDeleted)
        return true
    }

    // MARK: Tor

    private func runLocked<T: Sendable>(
        on sourceID: UUID, fallback: T, _ work: @escaping @Sendable (UUID) async -> T
    ) async -> T {
        do {
            return try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .sourceLifecycle) {
                await afterStep(.gateEntered)
                return await work(sourceID)
            }
        } catch {
            return fallback
        }
    }

    // MARK: Anlegen

    private func createLocked(_ draft: SourceDraft, newID: UUID, started: Bool) async -> SourceCreateResult {
        let name = draft.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failed }
        var credentialRef: UUID?
        if let secret = draft.secret, !secret.isEmpty {
            let ref = UUID()
            switch await writeSecretFirst(ref: ref, secret: secret, started: started) {
            case .refused: return .refused
            case .failed: return .failed
            case .written: credentialRef = ref
            }
            await afterStep(.secretWritten)
        }
        do {
            let snapshot = try await repository.insert(
                id: newID, kind: draft.kind, displayName: name, credentialRef: credentialRef,
                epgOverrideExpected: draft.epgOverrideExpected,
                // Ist ein Secret geschrieben oder der Auftrag begonnen, gilt der Beginn schon.
                proceed: (started || credentialRef != nil) ? nil : proceed
            )
            await afterStep(.rowWritten)
            return .created(snapshot)
        } catch is ParentalSensitiveRefusal {
            return .refused
        } catch {
            if let credentialRef, !(await removeFreshSecret(credentialRef)) {
                return .failedSecretLeftBehind(credentialRef)
            }
            return .failed
        }
    }

    /// Ein frisch geschriebenes, nie referenziertes Secret nach einem Fehler entfernen; ein
    /// Löschfehler ist beobachtbar (Schritt) und protokolliert (Plan 9b, Zeilen 9 und 12).
    /// `false`: das Secret liegt noch (Teilfehler, sichtbar nach außen).
    private func removeFreshSecret(_ ref: UUID) async -> Bool {
        guard store.remove(credentialRef: ref) else {
            logQuietFailure(SecretRemovalFailed(), "SourceMutationFunnel.removeFreshSecret")
            await afterStep(.secretDeleteFailed)
            return false
        }
        return true
    }

    struct SecretRemovalFailed: Error {}

    private enum SecretWrite { case written, refused, failed }

    /// Erster Schritt ist ein Secret: Prüfung und Schreiben in einem synchronen Abschnitt auf dem
    /// Hauptakteur — dazwischen kann die Sitzung nicht sperren.
    private func writeSecretFirst(ref: UUID, secret: Data, started: Bool) async -> SecretWrite {
        let store = store
        let proceed = proceed
        do {
            let allowed = try await MainActor.run { () throws -> Bool in
                guard started || proceed() else { return false }
                try store.save(credentialRef: ref, secret: secret)
                return true
            }
            return allowed ? .written : .refused
        } catch {
            return .failed
        }
    }

    // MARK: Löschen

    /// `alreadyMissing(mutated:)`: `mutated` ist `hasMutated` des Auftrags — nur nach einer tatsächlich
    /// erfolgreichen Mutation (Secret entfernt oder Cache geräumt) wahr.
    private enum DeleteOutcome { case removed, alreadyMissing(mutated: Bool), refused(rowPresent: Bool), failed }

    private func deleteLocked(_ id: UUID, hint: UUID?) async -> DeleteOutcome {
        let deletion: SourceRowDeletion
        do {
            deletion = try await repository.delete(id: id, proceed: proceed, observer: deletionObserver)
        } catch { return .failed }
        switch deletion {
        case .refused(let rowPresent):
            return .refused(rowPresent: rowPresent)
        case .removed(let credentialRefs):
            await afterStep(.rowDeleted)
            await cleanUp(sourceID: id, credentialRefs: credentialRefs, cacheProceed: nil)
            return .removed
        case .alreadyMissing:
            await afterStep(.referenceRead)
            return await cleanUpAfterMissingRow(id, hint: hint)
        }
    }

    /// Die Zeile war schon weg: Nichts ist verändert, der verbindliche Beginn liegt erst an der **ersten
    /// tatsächlichen Mutation** (`hasMutated`, Zeilen 3, 4, 19, 22). Jeder Schritt fragt `proceed`, solange
    /// `hasMutated` falsch ist: das Secret-Entfernen (synchroner Abschnitt mit der Prüfung) und der Cache
    /// (Prüfung im Tor). Ein übersprungenes Secret (andere Quelle trägt die Referenz), ein fehlgeschlagenes
    /// Entfernen oder ein gewöhnlicher Cache-Fehler setzen `hasMutated` **nicht**.
    private func cleanUpAfterMissingRow(_ id: UUID, hint: UUID?) async -> DeleteOutcome {
        var hasMutated = false
        if let hint {
            // Referenzbewusst (Zeile 21): Ein Hinweis, den eine bestehende Quelle trägt, bleibt; ein
            // unklarer Lesestand zählt als „wird noch gebraucht".
            let stillNeeded = (try? await repository.isReferenced(hint, byOtherThan: id)) ?? true
            let store = store
            let proceed = proceed
            // `nil`: nicht versucht (Hinweis wird noch gebraucht); sonst der beweisbare Ausgang.
            let result = await MainActor.run { () -> (allowed: Bool, removal: CredentialRemoval?) in
                guard proceed() else { return (false, nil) }
                return (true, stillNeeded ? nil : store.removeReporting(credentialRef: hint))
            }
            guard result.allowed else { return .refused(rowPresent: false) }
            switch result.removal {
            case nil:
                await afterStep(.secretKept)
            case .removed:
                hasMutated = true
                await afterStep(.secretDeleted)
            case .notFound:
                // Ein Nicht-Ereignis ist nie ein verbindlicher Beginn (Zeile 24).
                await afterStep(.secretAlreadyGone)
            case .failed:
                logQuietFailure(SecretRemovalFailed(), "SourceMutationFunnel.cleanUpAfterMissingRow")
                await afterStep(.secretDeleteFailed)
            }
        }
        do {
            if try await cacheClear(id, hasMutated ? nil : proceed) { hasMutated = true }
        } catch is ParentalSensitiveRefusal {
            return .refused(rowPresent: false)
        } catch {
            logQuietFailure(error, "SourceMutationFunnel.cleanUpAfterMissingRow")
            await afterStep(.cacheClearFailed)
        }
        await afterStep(.cacheCleared)
        return .alreadyMissing(mutated: hasMutated)
    }

    /// Secret und Cache nach dem verbindlichen Beginn: best effort, protokolliert, beobachtbar (Zeile 9).
    /// Das Secret nur, wenn keine andere bestehende Quelle dieselbe Referenz trägt (Zeile 21).
    private func cleanUp(sourceID: UUID, credentialRefs: [UUID], cacheProceed: SourceWriteProceed?) async {
        for credentialRef in credentialRefs {
            let stillNeeded = (try? await repository.isReferenced(credentialRef, byOtherThan: sourceID)) ?? true
            if stillNeeded {
                await afterStep(.secretDeleted)
            } else if store.remove(credentialRef: credentialRef) {
                await afterStep(.secretDeleted)
            } else {
                logQuietFailure(SecretRemovalFailed(), "SourceMutationFunnel.cleanUp")
                await afterStep(.secretDeleteFailed)
            }
        }
        do {
            _ = try await cacheClear(sourceID, cacheProceed)
        } catch {
            logQuietFailure(error, "SourceMutationFunnel.cleanUp")
            await afterStep(.cacheClearFailed)
        }
        await afterStep(.cacheCleared)
    }
}
