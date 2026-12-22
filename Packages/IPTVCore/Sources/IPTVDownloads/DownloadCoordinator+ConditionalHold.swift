import Foundation
import IPTVModels
import IPTVSync

/// Woran sich eine Pause jetzt stützt (B-907 PR 3b, S9).
enum HoldBasis {
    /// Es gibt mehr gezählte Sperren als bedingte Einträge, oder eine Fremdbelegung sperrt: Die
    /// Pause hängt an nichts, was ein Widerruf zurücknehmen kann.
    case standing
    /// Es tragen nur gebundene Sperren, und mindestens eine gilt noch.
    case conditional(PlaybackStartPermit)
}

/// **Die Pause einer gebundenen Sperre** (B-907 PR 3b, Weg B).
///
/// Zählung und `blockReason` bleiben wie in der Basis: Eine widerrufene, noch gezählte Sperre
/// blockiert neue Starts bis zu ihrer Rücknahme. Nur der **Abbruch des laufenden Transfers** hängt
/// an der Freigabe — atomar im Transport (`suspendIfPermitted`) — und die Ablehnung am Start
/// **parkt** statt zu löschen. Ohne bedingte Einträge ist `holdBasis` genau dann vorhanden, wenn
/// `blockReason` es ist, und immer `.standing`; jeder Zweig hier endet dann auf dem Weg der Basis.
extension DownloadCoordinator {

    /// Die bedingten Einträge dieses Kontos.
    private func conditionalHolds(ofAccount account: String) -> [ConditionalHold] {
        conditionalHolds.values.filter { $0.account == account }
    }

    /// Ob dieses Konto einen bedingten Eintrag hat.
    func hasConditionalHold(account: String) -> Bool {
        conditionalHolds.values.contains { $0.account == account }
    }

    /// Liest, worauf sich eine Pause der Quelle gerade stützt.
    ///
    /// - `.standing`: mehr gezählte Sperren als bedingte Einträge, oder eine Fremdbelegung sperrt.
    /// - `.conditional(permit)`: nur bedingte Einträge, und mindestens einer gilt noch.
    /// - `nil`: sonst — keine Sperre, oder nur noch widerrufene.
    func holdBasis(forSource sourceID: UUID?, ownStart: Date?) -> HoldBasis? {
        guard let sourceID, let account = limitBySource[sourceID]?.singleAccount else { return nil }
        let entries = conditionalHolds(ofAccount: account)
        if (playbackHolds[account] ?? 0) > entries.count
            || remoteBlockReason(account: account, ownStart: ownStart) != nil {
            return .standing
        }
        guard let valid = entries.first(where: { $0.permit.isValid }) else { return nil }
        return .conditional(valid.permit)
    }

    /// Vermerkt, dass für genau diesen aktiven Lauf (`runID`) ein Abbruch oder eine Zurückstellung
    /// am Transport ausgesprochen wurde (oder kein Auftrag mehr existiert, B-968). Der Vergleich mit
    /// `activeAttempt?.runID` verhindert, dass eine verspätete Transportantwort einen mit derselben
    /// `attemptID` fortgesetzten Auftrag als abgebrochen markiert.
    func recordCancellationSpoken(attemptID: UUID, runID: UUID?) {
        guard let runID, activeAttempt?.id == attemptID, activeAttempt?.runID == runID else { return }
        spokenCancellations.insert(runID)
        unsavedAccountBlockWithdrawals.remove(runID)
    }
    /// Spricht den Abbruch aus, solange eine Grundlage trägt. `true` heißt: Der Abbruch ist
    /// ausgesprochen oder es gibt keinen Auftrag mehr — dann gibt es **keine Rücknahme** (R1).
    /// `false` heißt: Es trägt nichts (mehr), und es wurde nichts ausgesprochen.
    ///
    /// Nach jeder Rückkehr werden Versuch und Grundlage neu gelesen, ohne `await` bis zum nächsten
    /// Aufruf. Meldet der Transport `.noLongerWanted`, war die Freigabe schon widerrufen, und eine
    /// andere Sperre kann die Pause tragen.
    func speaksCancellation(_ row: DownloadSnapshot, attemptID: UUID, ownStart: Date?) async -> Bool {
        while let active = activeAttempt, active.id == attemptID,
              let basis = holdBasis(
                  forSource: row.sourceID, ownStart: ownTransferClaim?.startedAt ?? ownStart
              ) {
            let runID = active.runID
            switch basis {
            case .standing:
                await transport.suspend(attemptID: attemptID)
                recordCancellationSpoken(attemptID: attemptID, runID: runID)
                return true
            case let .conditional(permit):
                let outcome = await transport.suspendIfPermitted(attemptID: attemptID, permit: permit)
                if outcome != .noLongerWanted {
                    recordCancellationSpoken(attemptID: attemptID, runID: runID)
                    return true
                }
            }
        }
        return false
    }

    /// **W4:** Es wurde nichts ausgesprochen — die Absicht wird zurückgenommen, und danach
    /// zählt, ob inzwischen wieder ein Grund da ist.
    ///
    /// Ohne bedingte Einträge des Kontos endet das hier mit `true`, wie die Basis nach
    /// `withdrawPreemption`. Mit ihnen: Ist kein Grund mehr da (G, G′), räumt die Pause ihren Platz
    /// in `inFlightPauses` **im selben Zug wie die letzte Ablesung**, damit ein später Erwerber
    /// keine fertige Pause mehr vorfindet, sondern eine eigene startet. Ist wieder ein Grund da,
    /// folgt bei angenommener Rücknahme ein neuer Durchgang, bei nicht gespeicherter
    /// Rücknahme `false` (Der Transfer läuft, der Erwerber startet ohne Sperre).
    func withdrawUnspokenPause(
        _ row: DownloadSnapshot, attemptID: UUID, pool: DownloadSessionPool,
        ownStart: Date?, pauseSlot: String?
    ) async -> Bool {
        let runID = activeAttempt?.id == attemptID ? activeAttempt?.runID : nil
        let outcome = await withdrawPreemptionOutcome(row, attemptID: attemptID, pool: pool)
        if let runID, activeAttempt?.id == attemptID, activeAttempt?.runID == runID {
            if outcome == .unsaved {
                unsavedAccountBlockWithdrawals.insert(runID)
            } else {
                unsavedAccountBlockWithdrawals.remove(runID)
            }
        }
        guard outcome != .rejected,
              let sourceID = row.sourceID,
              let account = limitBySource[sourceID]?.singleAccount,
              hasConditionalHold(account: account) else { return true }
        // Die letzte Ablesung: bis zum Ende dieses Zugs ohne Unterbrechung.
        guard holdBasis(
            forSource: sourceID, ownStart: ownTransferClaim?.startedAt ?? ownStart
        ) != nil else {
            if let pauseSlot { inFlightPauses.removeValue(forKey: pauseSlot) }
            return true
        }
        guard outcome == .accepted else { return false }
        return await suspendActiveTransferForAccountBlock(account: account, pauseSlot: pauseSlot)
    }

    /// Verwirft den Fortsetzungsblock einer Kennung — und mit ihm den Park-Merker. **Die eine Stelle**, über
    /// die der Koordinator Blöcke wegwirft, damit der Merker nie länger lebt als der Block.
    func discardResumeBlock(attemptID: UUID) async {
        unsavedParks.remove(attemptID)
        await transport.discardResumeData(attemptID: attemptID)
    }

    /// **Parken statt Löschen** (Pipeline, letzte Prüfung; B-907 PR 3b, B-967 Variante b):
    /// Hält eine eigene Wiedergabe das Konto (bedingt, eingerastet oder ungebunden), geht der
    /// Versuch mit Kennung und Fortsetzungsblock nach `suspended(.ownPlayback)`, statt den Block zu
    /// verwerfen. Es gibt keinen Auftrag, der die Zurückstellung melden könnte, deshalb genügt
    /// **ein einziger Registry-Übergang** (`parkedForOwnPlayback`, `preparing` → `suspended`).
    /// Endet die Sperre (oder wird eine bedingte Sperre zurückgenommen), setzt der nächste Durchlauf
    /// mit Block fort.
    ///
    /// **Zustandsfolge bei Fehlschlag**: Ist der Übergang abgewiesen (`notParked`), ist die
    /// Zeile weitergezogen, und der Aufrufer nimmt den Weg der Basis. Scheitert das Speichern
    /// (`unsaved`), bleibt die Zeile in `preparing` mit Kennung, Bytes und Block, und die Kennung steht in
    /// `unsavedParks` — es wird nichts gelöscht und nichts gecancelt. `applyTerminal` hat den Lauf als
    /// unverarbeitet markiert: Der Dienst baut neu auf, und der Abgleich holt das Parken mit **derselben
    /// Kennung** nach (`reconcileUnsavedPark`); der Claim setzt dann mit dem Block fort. Es entsteht nie ein
    /// `preempting` ohne Auftrag, und die Kennung wird nie durch `queued` ersetzt.
    func parkAttemptForOwnPlayback(_ row: DownloadSnapshot, attemptID: UUID) async -> ParkOutcome {
        guard let result = await applyTerminalAndSettle(
            .parkedForOwnPlayback(attemptID: attemptID), to: row.id
        ) else {
            // Der Abgleich im nächsten Lauf löst den Merker ein (`reconcileUnsavedPark`).
            unsavedParks.insert(attemptID)
            return .unsaved
        }
        guard result.accepted else { return .notParked }
        await finishPendingRemoval(id: row.id)
        return .parked
    }
}

/// Wie das Parken eines auftragslosen Starts ausgegangen ist (B-907 PR 3b).
enum ParkOutcome: Equatable {
    /// Die Zeile wartet in `suspended(.ownPlayback)`.
    case parked
    /// Das Speichern ist gescheitert; Kennung und Fortsetzungsblock bleiben unberührt.
    case unsaved
    /// Die Zeile war schon weitergezogen; die Basis räumt auf.
    case notParked
}
