import Foundation
import IPTVModels

/// Der Änderungsauftrag des Schreibtrichters (B-906 PR A, Plan 9b), ausgelagert aus
/// `SourceMutationFunnel.swift` (Dateigröße).
extension SourceMutationFunnel {
    func updateLocked(_ edit: SourceEditRequest) async -> SourceUpdateResult {
        let reference: SourceSnapshot?
        // Maßgebliche Zeile im Tor (Zeile 20): bei gesyncten Duplikaten die mit Referenz.
        do { reference = try await repository.authoritativeSource(id: edit.id) } catch { return .failed }
        await afterStep(.referenceRead)
        let secret = (edit.secret?.isEmpty == false) ? edit.secret : nil
        guard let reference else {
            return await proceed() ? .sourceMissing : .refused
        }
        // Die gewählte Zielreferenz muss die im Tor maßgebliche sein (Zeile 20): sonst für diese ID
        // fehlgeschlagen, vor jeder Änderung.
        if let expected = edit.expectedCredentialRef, expected != reference.credentialRef { return .failed }
        guard let secret else {
            return await rowFirstEdit(edit)
        }
        // Ein Secret-Auftrag braucht eine eindeutige Zielreferenz (Zeilen 20 und 21).
        guard let ref = await unambiguousTarget(reference, editID: edit.id) else { return .failed }
        let prior: Data?
        switch await writeSecretWithPrior(ref: ref, secret: secret, carryLegacyEPGAddress: edit.carryLegacyEPGAddress) {
        case .refused: return .refused
        case .failed: return .failed
        case .written(let previous): prior = previous
        }
        await afterStep(.secretWritten)
        return await applyRowAfterSecret(edit, ref: ref, prior: prior)
    }

    /// Zeile schreiben, nachdem das Secret geschrieben ist (verbindlicher Beginn liegt hinter uns).
    private func applyRowAfterSecret(_ edit: SourceEditRequest, ref: UUID, prior: Data?) async -> SourceUpdateResult {
        do {
            switch try await repository.applyEdit(
                id: edit.id, displayName: edit.displayName, epgOverrideExpected: edit.epgOverrideExpected
            ) {
            case .written(let snapshot):
                await afterStep(.rowWritten)
                return .updated(snapshot)
            case .missing:
                // Quelle weg: das eben geschriebene Secret gehört niemandem mehr.
                guard store.remove(credentialRef: ref) else {
                    await afterStep(.secretDeleteFailed)
                    return .rollbackFailed
                }
                await afterStep(.secretDeleted)
                return .sourceMissing
            }
        } catch {
            return await compensate(ref: ref, prior: prior)
        }
    }

    /// Nimmt ein geschriebenes Secret zurück: war eines da, wird es wiederhergestellt, sonst entfernt.
    /// Scheitert das, ist der Teilzustand ausdrücklich `rollbackFailed` (Zeile 11).
    private func compensate(ref: UUID, prior: Data?) async -> SourceUpdateResult {
        if let prior {
            do { try store.save(credentialRef: ref, secret: prior) } catch {
                logQuietFailure(error, "SourceMutationFunnel.compensate")
                await afterStep(.secretDeleteFailed)
                return .rollbackFailed
            }
        } else if !store.remove(credentialRef: ref) {
            await afterStep(.secretDeleteFailed)
            return .rollbackFailed
        }
        await afterStep(.secretRestored)
        return .failed
    }

    private enum SecretWriteWithPrior { case written(prior: Data?), refused, failed }

    /// Erster Schritt eines Secret-Updates: Freigabe, **nebenwirkungsfreies** Lesen des Ausgangsstands
    /// (`peek`, nie `load`: nur `peek` trennt „fehlt" von „nicht lesbar") und Schreiben in einem
    /// synchronen Abschnitt auf dem Hauptakteur. Ein nicht lesbarer Ausgangsstand wird nie überschrieben
    /// (Zeile 11); ein bestätigt fehlender ist ausdrücklich „kein altes Secret".
    private func writeSecretWithPrior(
        ref: UUID, secret: Data, carryLegacyEPGAddress: Bool
    ) async -> SecretWriteWithPrior {
        let store = store
        let proceed = proceed
        enum Outcome { case written(Data?), refused, failed }
        let outcome = await MainActor.run { () -> Outcome in
            guard proceed() else { return .refused }
            let prior: Data?
            switch store.peek(credentialRef: ref) {
            case .present(let data): prior = data
            case .absent: prior = nil
            case .unreadable: return .failed
            }
            // B-905 PR 4 (A27): Die Altadresse wird hier gelesen — in demselben synchronen Abschnitt wie der
            // Ausgangsstand, unmittelbar vor dem Schreiben.
            let toWrite = carryLegacyEPGAddress ? LegacyEPGAddressCarry.merging(secret, over: prior) : secret
            do { try store.save(credentialRef: ref, secret: toWrite) } catch { return .failed }
            return .written(prior)
        }
        switch outcome {
        case .written(let prior): return .written(prior: prior)
        case .refused: return .refused
        case .failed: return .failed
        }
    }

    private func rowFirstEdit(_ edit: SourceEditRequest) async -> SourceUpdateResult {
        do {
            switch try await repository.applyEdit(
                id: edit.id, displayName: edit.displayName,
                epgOverrideExpected: edit.epgOverrideExpected, proceed: proceed
            ) {
            case .written(let snapshot):
                await afterStep(.rowWritten)
                return .updated(snapshot)
            case .missing:
                return .sourceMissing
            }
        } catch is ParentalSensitiveRefusal {
            return .refused
        } catch {
            return .failed
        }
    }

    /// Die Zielreferenz eines Secret-Auftrags, oder `nil` (vor jeder Änderung abbrechen): ohne Referenz
    /// (Zeile 20) oder bei einer von einer anderen Quelle mitbenutzten Referenz (Zeile 21) ist das Ziel
    /// nicht eindeutig; ein Lesefehler zählt ebenfalls als mehrdeutig.
    private func unambiguousTarget(_ reference: SourceSnapshot, editID: UUID) async -> UUID? {
        guard let ref = reference.credentialRef else { return nil }
        do {
            return try await repository.isReferenced(ref, byOtherThan: editID) ? nil : ref
        } catch {
            return nil
        }
    }

    /// B-905 PR 7c (AT-1): Prüft Zeile, Referenz, Freigabe und aktuelles
    /// Secret vor dem Schreiben, bestätigt den Zeilenstand danach erneut und rollt bei Konflikt
    /// (z. B. inzwischen eingetroffener Marker, geänderte Referenz oder gelöschte Zeile) auf das
    /// vorherige Secret zurück.
    func updateLegacyEPGOverrideLocked(
        id: UUID, newOverrideURL: String, epgSourcesOffered: Bool
    ) async -> SourceUpdateResult {
        let trimmedOverride = newOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedOverride.isEmpty || M3UEPGAddressResolution.validHTTPURL(trimmedOverride) != nil else {
            return .failed
        }
        let reference: SourceSnapshot?
        do { reference = try await repository.authoritativeSource(id: id) } catch { return .failed }
        await afterStep(.referenceRead)
        guard let snapshot = reference else {
            return await proceed() ? .sourceMissing : .refused
        }
        guard snapshot.kind == .m3uURL, let ref = await unambiguousTarget(snapshot, editID: id) else {
            return .failed
        }
        // Nach `afterStep(.referenceRead)` und Referenzprüfung den Zeilenstand unmittelbar
        // vor dem Schreiben noch einmal frisch lesen (externer SwiftData-Import nimmt das lokale Tor nicht).
        guard let freshBeforeWrite = await confirmedLegacySnapshot(
            id: id, expectedRef: ref, epgSourcesOffered: epgSourcesOffered
        ) else {
            return .failed
        }
        let prior: Data
        switch await writeLegacyEPGOverride(
            ref: ref,
            hasMarker: freshBeforeWrite.epgOverrideSetAt != nil,
            trimmedOverride: trimmedOverride,
            epgSourcesOffered: epgSourcesOffered
        ) {
        case .written(let previous): prior = previous
        case .refused: return .refused
        case .failed: return .failed
        }
        await afterStep(.secretWritten)
        // Zeilenstand nach dem Schlüsselbund-Schreiben bestätigen; bei Konflikt (Marker,
        // entfernte Zeile oder geänderte Referenz) das vorherige Secret kontrolliert zurückrollen.
        guard let confirmed = await confirmedLegacySnapshot(
            id: id, expectedRef: ref, epgSourcesOffered: epgSourcesOffered
        ) else {
            return await compensate(ref: ref, prior: prior)
        }
        return .updated(confirmed)
    }

    private func confirmedLegacySnapshot(
        id: UUID, expectedRef: UUID, epgSourcesOffered: Bool
    ) async -> SourceSnapshot? {
        guard let snapshot = try? await repository.confirmedUnambiguousSource(id: id, expectedRef: expectedRef),
              snapshot.kind == .m3uURL,
              !epgSourcesOffered || snapshot.epgOverrideSetAt == nil else {
            return nil
        }
        return snapshot
    }

    private enum LegacyEPGWriteOutcome { case written(prior: Data), refused, failed }

    private func writeLegacyEPGOverride(
        ref: UUID, hasMarker: Bool, trimmedOverride: String, epgSourcesOffered: Bool
    ) async -> LegacyEPGWriteOutcome {
        let store = store
        let proceed = proceed
        return await MainActor.run {
            guard proceed() else { return .refused }
            guard case .present(let current) = store.peek(credentialRef: ref),
                  let payload = try? ProviderAccess.m3uPayload(secret: current) else {
                return .failed
            }
            let hasLocalOverride = payload.epgOverrideURL?.isEmpty == false
            guard !epgSourcesOffered || (hasLocalOverride && !hasMarker) else { return .failed }
            guard let updated = M3UCredentialPayload.secretData(
                playlistURL: payload.playlistURL, epgOverrideURL: trimmedOverride
            ) else { return .failed }
            do { try store.save(credentialRef: ref, secret: updated) } catch { return .failed }
            return .written(prior: current)
        }
    }
}
