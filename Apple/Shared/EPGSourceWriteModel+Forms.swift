import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

extension EPGSourceActions {
    /// **Die eine Fassade der App je Container** — mit dem Koordinator, den Abruf und Abbruch der Formulare brauchen.
    /// Liste und Schreibmodell holen sie **beide hierüber**: `shared` gibt die zuerst erzeugte zurück, und eine ohne
    /// Koordinator erzeugte ließe jeden Abruf der Formulare ins Leere laufen.
    static func forApp(
        container: ModelContainer,
        isOffered: @escaping @Sendable () -> Bool = { EPGSourcesReleaseGate.isOfferedInThisBuild }
    ) -> EPGSourceActions {
        shared(
            container: container,
            make: .live(
                container: container, credentials: SourceCredentialStore.live(),
                isOffered: isOffered,
                coordinator: { EPGCoordinatorEntry.coordinator(container: container) }
            )
        )
    }
}

/// **Die Formular-Handlungen des Schreibmodells** (B-905 PR 6c): Hinzufügen, Name, Adresse, Intervall, Löschen und der
/// Abruf je Zeile. Dieselben Regeln wie die Listen-Handlungen (ein Auftrag zur Zeit, nicht an die Ansicht gebunden, Platz bis
/// zur Rückkehr, feste Meldungen); der Auftrag endet mit `onSuccess`, erst **nach** der Rückkehr.
extension EPGSourceWriteModel.Ports {
    /// Die Anschlüsse der Formulare über dieselbe Fassade wie die Liste (eine Schreibstelle je Container).
    func withFormActions(_ actions: EPGSourceActions, proceed: @escaping SourceWriteProceed) -> EPGSourceWriteModel.Ports {
        var ports = self
        ports.create = { name, address in
            try await actions.create(name: name, address: address, proceed: proceed)
        }
        ports.rename = { row, name, adoptionName in
            try await actions.rename(
                entryID: row.id, name: name, legacyPlaylist: row.kind == .legacy ? row.playlistID : nil,
                adoptionName: adoptionName, proceed: proceed
            )
        }
        ports.setAddress = { row, address, adoptionName in
            try await actions.setAddress(
                entryID: row.id, address: address, legacyPlaylist: row.kind == .legacy ? row.playlistID : nil,
                adoptionName: adoptionName, proceed: proceed
            )
        }
        ports.setInterval = { row, hours, adoptionName in
            if row.kind == .provider, let playlist = row.playlistID {
                try await actions.setProviderInterval(
                    playlist: playlist, hours: hours, adoptionName: adoptionName, proceed: proceed
                )
            } else {
                try await actions.setInterval(
                    entryID: row.id, hours: hours, legacyPlaylist: row.kind == .legacy ? row.playlistID : nil,
                    adoptionName: adoptionName, proceed: proceed
                )
            }
        }
        ports.delete = { row, adoptionName in
            try await actions.delete(
                entryID: row.id, legacyPlaylist: row.kind == .legacy ? row.playlistID : nil,
                adoptionName: adoptionName, proceed: proceed
            )
        }
        // B-905 PR 9: Der Knopf trägt einen Systemauftrag (nur iPhone und iPad; auf Apple TV reicht `carry` durch).
        ports.sync = { target in
            try await EPGSyncCarrier.shared.carry(
                epoch: { actions.admissionEpoch(carried: true) },
                work: { since in try await actions.syncNow(target, carried: true, since: since, proceed: proceed) }
            ) ?? nil
        }
        ports.cancelSync = { target in try await actions.cancelSync(target) }
        return ports
    }
}

@MainActor
extension EPGSourceWriteModel {
    /// Hinzufügen. `onSuccess` läuft, wenn der Auftrag **zurückgekehrt** ist und sein Formularvorgang noch aktiv ist.
    func create(
        name: String, address: String, session: EPGFormSession, onSuccess: @escaping @MainActor () -> Void
    ) {
        createReturningID(name: name, address: address, session: session) { _ in onSuccess() }
    }

    /// Hinzufügen mit Rückgabe der neuen Quellenkennung (AT-5, PR 7c): Apple TV fokussiert danach genau diese Karte,
    /// sobald `@Query` sie bestätigt.
    func createReturningID(
        name: String, address: String, session: EPGFormSession, onSuccess: @escaping @MainActor (UUID) -> Void
    ) {
        let ports = ports
        runValue(scope: .form(session), onSuccess: onSuccess) { try await ports.create(name, address) }
    }

    func rename(row: EPGSourceRow, name: String, session: EPGFormSession, onSuccess: @escaping @MainActor () -> Void) {
        let (adoptionName, ports) = (row.adoptionName, ports)
        run(scope: .form(session), onSuccess: onSuccess) { try await ports.rename(row, name, adoptionName); return nil }
    }

    func setAddress(
        row: EPGSourceRow, address: String, session: EPGFormSession, onSuccess: @escaping @MainActor () -> Void
    ) {
        let (adoptionName, ports) = (row.adoptionName, ports)
        run(scope: .form(session), onSuccess: onSuccess) {
            try await ports.setAddress(row, address, adoptionName); return nil
        }
    }

    /// Intervall: sofort, sobald der Nutzer gewählt hat; die Auswahl zeigt immer den gespeicherten Wert (U1, F-15).
    func setInterval(row: EPGSourceRow, hours: Int, session: EPGFormSession) {
        let (adoptionName, ports) = (row.adoptionName, ports)
        run(scope: .form(session)) { try await ports.setInterval(row, hours, adoptionName); return nil }
    }

    /// Löschen. `onFailure` läuft bei jedem Fehler (auch einem abgewiesenen Löschversuch): Das Formular nimmt dann zurück,
    /// was es für den Erfolg vorgemerkt hatte (AR-8).
    func delete(
        row: EPGSourceRow, session: EPGFormSession, onSuccess: @escaping @MainActor () -> Void,
        onFailure: @escaping @MainActor () -> Void = {}
    ) {
        let (adoptionName, ports) = (row.adoptionName, ports)
        run(scope: .form(session), onSuccess: onSuccess, onFailure: onFailure) {
            try await ports.delete(row, adoptionName); return nil
        }
    }

    /// „Jetzt synchronisieren“. Kein Schreibauftrag und kein „läuft“-Zustand: Der Stand kommt vom Statusbrett (U7). Der
    /// Rückgabewert setzt nie einen Zustand; nur ein `.failed(nil)` ohne Brettstand einer externen Quelle wird zur Meldung
    /// (F-16) — und nur, wenn dieser Abruf der jüngste seines Formularvorgangs ist und der Vorgang noch aktiv.
    func sync(row: EPGSourceRow, session: EPGFormSession) {
        guard let target = row.target else { return }
        clearNotice(in: .form(session))
        let ports = ports
        let attempt = beginSync(session: session, target: target)
        Task { [weak self] in
            do {
                let result = try await ports.sync(target)
                if case .failed(nil)? = result, case .external = target {
                    self?.reportSyncFailure(.syncFailed, attempt: attempt)
                }
            } catch {
                self?.reportSyncFailure(Self.message(for: error), attempt: attempt)
            }
        }
    }

    /// „Abbrechen“: kein Wort, kein Fehlerstatus (K-16).
    func cancelSync(row: EPGSourceRow) {
        guard let target = row.target else { return }
        let ports = ports
        Task { try? await ports.cancelSync(target) }
    }

    /// Das Detail-Formular schloss, weil die Quelle anderswo gelöscht wurde: Die Liste nennt es (F-13).
    func reportDeletedElsewhere(kind: EPGSourceRow.Kind) {
        report(Notice(message: .deletedElsewhere, scope: kind == .provider ? .playlists : .ownSources))
    }
}
