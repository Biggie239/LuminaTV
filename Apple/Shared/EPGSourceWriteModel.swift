import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

/// **Das Schreibmodell der Seite „TV-Programm“** (B-905 PR 6b, Plan §24.2 U4/U7, §24.5): trägt, was die Handlungen der
/// Liste brauchen und nicht aus `@Query` kommt — den einen laufenden Schreibauftrag, die letzte Meldung und die
/// vorläufige Reihenfolge nach dem Ziehen. Es schreibt nie selbst: Jede Handlung geht über die Fassade `EPGSourceActions`
/// (Anbieter, Quellen) oder den Koordinator („Alle jetzt“).
///
/// **Ein Schreibvorgang zur Zeit (U4).** Solange ein Auftrag läuft, sind die Bedienelemente gesperrt, und jede weitere
/// Handlung wird abgewiesen. Der Platz gilt **bis zur tatsächlichen Rückkehr** des Aufrufs, nicht bis zum Verschwinden
/// der Ansicht. Der Auftrag läuft in einer **eigenen, nicht an die Ansicht gebundenen** Aufgabe
/// (`Task` ohne Bindung): Zurück-Navigieren bricht ihn nie ab. Nach der Rückkehr setzt er nur noch „fertig“ und eine
/// Meldung — und nur, wenn das Modell noch lebt (`weak`).
///
/// **Kein optimistischer Schalterstand (U1).** Die Schalter zeigen weiter, was `@Query` liefert; schlägt ein Auftrag fehl,
/// springt der Schalter von selbst zurück. Die einzige Ausnahme ist `pendingOrder`: die gezogene Reihenfolge, bis das
/// **bestätigte Ergebnis** da ist (A-5) — ein Fehlschlag oder „unverändert“ beendet sie sofort, ein Erfolg mit der nächsten
/// Änderung der Zeilenfolge.
///
/// **Formularvorgang (Klasse R, PR #900):** Jedes sichtbare Formular trägt eine Kennung (`EPGFormSession`); Meldungen und
/// Wirkungen eines Auftrags gelten nur für den Vorgang, der ihn ausgelöst hat und noch aktiv ist.
///
/// **Rückgabewerte von „Alle jetzt“ setzen keinen Zustand (U7):** „läuft“ und „wartet“ kommen nur vom Statusbrett; nur der
/// Wurf „Plan nicht lesbar“ wird zur Meldung.
/// Die Kennung **eines sichtbaren Formularbesuchs** (Hinzufügen, Details, Adresse). Jeder Besuch bekommt eine neue.
struct EPGFormSession: Hashable, Sendable {
    private let id = UUID()
}

@MainActor @Observable
final class EPGSourceWriteModel {
    /// Wo die Meldungszeile steht (V-5: im Abschnitt der Handlung). Ein Formular trägt die Kennung seines **Besuchs**
    /// (`EPGFormSession`): Eine Meldung gehört genau zu dem Formularvorgang, der sie ausgelöst hat (Klasse R, PR #900).
    enum Scope: Equatable { case actions, playlists, ownSources, form(EPGFormSession) }

    /// Die festen Meldungen — nie ein Fehlertext aus dem Paket.
    enum Message: Equatable {
        case limitReached, unknownSource, deletedElsewhere, addressMissing, keychainUnreadable, parentalLocked, changeOnPhone, saveFailed, syncFailed
    }

    struct Notice: Equatable {
        let message: Message
        let scope: Scope
    }

    /// Alles, was das Modell von außen braucht — austauschbar für Tests.
    struct Ports: Sendable {
        var setEnabled: @Sendable (_ row: EPGSourceRow, _ enabled: Bool, _ adoptionName: String) async throws -> Void
        var setProviderEnabled: @Sendable (_ playlist: UUID, _ enabled: Bool, _ adoptionName: String) async throws -> Void
        var reorder: @Sendable (_ plan: EPGSourceReorderPlan, _ adoptionName: String) async throws -> EPGReorderOutcome
        var syncAll: @Sendable (_ activePlaylist: UUID?) async throws -> Void
        // Die Formulare (PR 6c). Vorgabe: abgelehnt — ein Anschluss, der nicht gesetzt wurde, schreibt nie.
        // AT-5 (PR 7c): `create` liefert die neue Quellenkennung zurück, damit Apple TV nach Bestätigung durch
        // `@Query` genau diese neue Karte fokussieren kann.
        var create: @Sendable (_ name: String, _ address: String) async throws -> UUID = { _, _ in
            throw EPGSourceActionError.notOffered
        }
        var rename: @Sendable (_ row: EPGSourceRow, _ name: String, _ adoptionName: String) async throws -> Void = { _, _, _ in
            throw EPGSourceActionError.notOffered
        }
        var setAddress: @Sendable (_ row: EPGSourceRow, _ address: String, _ adoptionName: String) async throws -> Void =
            { _, _, _ in throw EPGSourceActionError.notOffered }
        var setInterval: @Sendable (_ row: EPGSourceRow, _ hours: Int, _ adoptionName: String) async throws -> Void =
            { _, _, _ in throw EPGSourceActionError.notOffered }
        var delete: @Sendable (_ row: EPGSourceRow, _ adoptionName: String) async throws -> Void = { _, _ in
            throw EPGSourceActionError.notOffered
        }
        var sync: @Sendable (_ target: EPGRefreshTarget) async throws -> EPGRunResult? = { _ in
            throw EPGSourceActionError.notOffered
        }
        var cancelSync: @Sendable (_ target: EPGRefreshTarget) async throws -> Void = { _ in
            throw EPGSourceActionError.notOffered
        }

        /// Der Produktionsweg. `proceed` ist die frisch auswertbare Freigabe des Tors „Quellen“ (Jugendschutz). Das Modell
        /// greift erst darauf zu, wenn die Seite offen ist; geschlossen wird es nie gebaut.
        static func live(container: ModelContainer, proceed: @escaping SourceWriteProceed) -> Ports {
            let actions = EPGSourceActions.forApp(container: container)
            return Ports(
                setEnabled: { row, enabled, name in
                    try await actions.setEnabled(
                        entryID: row.id, enabled: enabled, legacyPlaylist: row.kind == .legacy ? row.playlistID : nil,
                        adoptionName: name, proceed: proceed
                    )
                },
                setProviderEnabled: { playlist, enabled, name in
                    try await actions.setProviderEnabled(
                        playlist: playlist, enabled: enabled, adoptionName: name, proceed: proceed
                    )
                },
                reorder: { plan, name in try await actions.reorder(plan, adoptionName: name, proceed: proceed) },
                syncAll: { activePlaylist in
                    let coordinator = EPGCoordinatorEntry.coordinator(container: container)
                    // B-905 PR 9: Der Knopf trägt einen Systemauftrag (auf Apple TV reicht `carry` durch); die Epoche der
                    // Art beim Auslösen (A-2, AO9-1).
                    // Die Epoche wird vor der Phasenprüfung des Trägers gelesen (G-22).
                    _ = try await EPGSyncCarrier.shared.carry(
                        epoch: { coordinator.admissionEpoch(carried: true) },
                        work: { since in
                            _ = try await coordinator.syncAllNow(activePlaylist: activePlaylist, since: since, carried: true)
                        }
                    )
                }
            ).withFormActions(actions, proceed: proceed)
        }

        /// Vor dem Anschluss: jede Handlung wird abgelehnt.
        static let inert = Ports(
            setEnabled: { _, _, _ in throw EPGSourceActionError.notOffered },
            setProviderEnabled: { _, _, _ in throw EPGSourceActionError.notOffered },
            reorder: { _, _ in throw EPGSourceActionError.notOffered },
            syncAll: { _ in throw EPGSourceActionError.notOffered }
        )
    }

    /// Ein Schreibauftrag läuft (Bedienelemente gesperrt).
    private(set) var isBusy = false
    private(set) var notice: Notice?
    /// Der **sichtbare** Formularbesuch, falls es einen gibt (Klasse R, §24.17 AR-7). Nur `formDidAppear` setzt ihn und nur
    /// `formDidDisappear` des **eigenen** Besuchs löscht ihn — in jeder Reihenfolge der Ansichts-Rückrufe.
    private(set) var activeForm: EPGFormSession?
    /// Der jüngste Einzel-Abruf („Jetzt synchronisieren“); nur dessen Fehler wird gemeldet.
    private var latestSync: SyncAttempt?
    /// Der jüngste Lauf von „Alle jetzt“ (R-6); nur dessen Fehler wird gemeldet.
    private var latestSyncAll: UUID?

    /// Ein Einzel-Abruf mit eigener Kennung, seinem Formularbesuch und seinem Ziel.
    private struct SyncAttempt: Equatable {
        let id = UUID()
        let session: EPGFormSession
        let target: EPGRefreshTarget
    }
    /// Die gezogene Reihenfolge der Liste „Eigene Quellen“ bis zum bestätigten Ergebnis.
    private(set) var pendingOrder: [UUID]?

    private(set) var ports: Ports
    private var isAttached: Bool
    /// Hat sich die Zeilenfolge seit dem Ziehen schon geändert? (Das Ergebnis kann der Abfrage zuvorkommen.)
    private var rowsChangedSinceDrop = false
    /// Der Auftrag ist mit „geändert“ zurückgekehrt; die vorläufige Folge endet mit der nächsten Änderung der Zeilenfolge.
    private var pendingIsConfirmed = false

    init(ports: Ports? = nil) {
        self.ports = ports ?? .inert
        isAttached = ports != nil
    }

    /// Schließt das Modell an den Container an (einmal, beim Erscheinen der Seite).
    func attach(container: ModelContainer, proceed: @escaping SourceWriteProceed) {
        guard !isAttached else { return }
        isAttached = true
        ports = .live(container: container, proceed: proceed)
    }

    // MARK: - Handlungen

    /// Schalter einer Zeile der Liste „Eigene Quellen“ (eigene Quelle oder Altfeld-Zeile).
    func setEnabled(row: EPGSourceRow, enabled: Bool, scope: Scope = .ownSources) {
        let name = row.adoptionName
        let ports = ports
        run(scope: scope) { try await ports.setEnabled(row, enabled, name); return nil }
    }

    /// Anbieter-Schalter einer Playlist.
    func setProviderEnabled(row: EPGSourceRow, enabled: Bool, scope: Scope = .playlists) {
        guard let playlist = row.playlistID else { return }
        let name = row.adoptionName
        let ports = ports
        run(scope: scope) { try await ports.setProviderEnabled(playlist, enabled, name); return nil }
    }

    /// Ziehen in der Liste (`.onMove`). `rows` ist die angezeigte Folge **mit** vorläufiger Reihenfolge.
    func drop(rows: [EPGSourceRow], from source: IndexSet, to destination: Int) {
        reorder(EPGSourceReorderPlan.move(rows: rows, from: source, to: destination), rows: rows)
    }

    /// VoiceOver „Nach oben“ oder Apple-TV-Detail.
    func moveUp(rows: [EPGSourceRow], id: UUID, scope: Scope = .ownSources) {
        reorder(EPGSourceReorderPlan.moveUp(rows: rows, id: id), rows: rows, scope: scope)
    }

    /// VoiceOver „Nach unten“ oder Apple-TV-Detail.
    func moveDown(rows: [EPGSourceRow], id: UUID, scope: Scope = .ownSources) {
        reorder(EPGSourceReorderPlan.moveDown(rows: rows, id: id), rows: rows, scope: scope)
    }

    private func reorder(_ move: EPGSourceReorderPlan.Move, rows: [EPGSourceRow], scope: Scope = .ownSources) {
        guard !isBusy, move.plan != .none else { return }
        let name: String
        if case .adoptLegacy(let playlist, _) = move.plan {
            name = rows.first { $0.kind == .legacy && $0.playlistID == playlist }?.adoptionName ?? ""
        } else {
            name = ""
        }
        pendingOrder = move.displayOrder
        rowsChangedSinceDrop = false
        pendingIsConfirmed = false
        let plan = move.plan
        let ports = ports
        run(scope: scope, isReorder: true) { try await ports.reorder(plan, name) }
    }

    /// „Alle jetzt synchronisieren“. Kein Schreibauftrag und kein eigener „läuft“-Zustand: Der Stand kommt vom Statusbrett.
    /// Die Aufgabe gehört keiner Ansicht — Verlassen der Seite bricht den Durchlauf nie ab (G-3); er endet im Hintergrund.
    func syncAll(activePlaylist: UUID?) {
        // Eine alte Meldung dieser Zeile gilt nicht mehr, sobald der Nutzer es erneut versucht.
        if notice?.scope == .actions { notice = nil }
        let ports = ports
        // R-6: Der Fehler eines älteren Laufs überschreibt nie den Stand eines neueren.
        let id = UUID()
        latestSyncAll = id
        Task { [weak self] in
            do {
                try await ports.syncAll(activePlaylist)
            } catch {
                self?.reportSyncAllFailure(run: id)
            }
        }
    }

    // MARK: - Reihenfolge

    /// **Der eine Auslöser für das Ende der vorläufigen Folge:** Die Seite übergibt genau diesen Wert an `.onChange` und
    /// ruft bei einer Änderung `rowsDidChange()`. Er trägt Kennung **und Art** der eigenen Zeilen — eine Übernahme ändert
    /// nur die Art, die Kennungsfolge bliebe gleich.
    static func pendingOrderTrigger(of state: EPGSourceListState) -> [EPGSourceListState.OwnRowSignature] {
        state.ownRowSignature
    }

    /// Die Zeilenfolge der Seite hat sich geändert (`pendingOrderTrigger`): Eine bestätigte vorläufige Folge endet hier.
    func rowsDidChange() {
        guard pendingOrder != nil else { return }
        if pendingIsConfirmed {
            clearPendingOrder()
        } else {
            rowsChangedSinceDrop = true
        }
    }

    /// Die Seite verschwindet: Eine vorläufige Folge ohne laufenden Auftrag endet. Ein laufender Auftrag läuft weiter.
    func stop() {
        if !isBusy { clearPendingOrder() }
    }

    // MARK: - Auftrag

    func run(
        scope: Scope, isReorder: Bool = false, onSuccess: (@MainActor () -> Void)? = nil,
        onFailure: (@MainActor () -> Void)? = nil,
        _ work: @escaping @Sendable () async throws -> EPGReorderOutcome?
    ) {
        guard !isBusy else { return }
        notice = nil
        isBusy = true
        Task { [weak self] in
            let result: Result<EPGReorderOutcome?, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            self?.returned(result, scope: scope, isReorder: isReorder, onSuccess: onSuccess, onFailure: onFailure)
        }
    }

    /// Wie `run`, reicht aber den Rückgabewert (z. B. die neue Quellenkennung bei `create`, AT-5)
    /// genau dann an `onSuccess` durch, wenn der Formularvorgang noch aktiv ist.
    func runValue<Value: Sendable>(
        scope: Scope,
        onSuccess: @escaping @MainActor (Value) -> Void,
        _ work: @escaping @Sendable () async throws -> Value
    ) {
        guard !isBusy else { return }
        notice = nil
        isBusy = true
        Task { [weak self] in
            let result: Result<Value, any Error>
            do { result = .success(try await work()) } catch { result = .failure(error) }
            self?.returnedValue(result, scope: scope, onSuccess: onSuccess)
        }
    }

    private func returnedValue<Value>(
        _ result: Result<Value, any Error>, scope: Scope, onSuccess: @MainActor (Value) -> Void
    ) {
        isBusy = false
        switch result {
        case .success(let value):
            if isCurrent(scope) { onSuccess(value) }
        case .failure(let error):
            report(Notice(message: Self.message(for: error), scope: scope))
        }
    }

    /// Die einzige Stelle, an der ein Auftrag endet: Der Platz wird frei, **wenn der Aufruf zurückgekehrt ist** — immer, auch
    /// wenn sein Formular nicht mehr sichtbar ist. Die Wirkung auf ein Formular (Schließen, Quittieren) gilt nur, solange
    /// **dieser Formularvorgang** noch aktiv ist (Klasse R, AR-7).
    private func returned(
        _ result: Result<EPGReorderOutcome?, any Error>, scope: Scope, isReorder: Bool,
        onSuccess: (@MainActor () -> Void)?, onFailure: (@MainActor () -> Void)?
    ) {
        isBusy = false
        switch result {
        case .success(let outcome):
            // Das Formular schließt erst hier — nach der tatsächlichen Rückkehr, nie davor (F-01, F-05).
            if isCurrent(scope) { onSuccess?() }
            guard isReorder else { return }
            if outcome == .unchanged || rowsChangedSinceDrop {
                clearPendingOrder()
            } else {
                pendingIsConfirmed = true
            }
        case .failure(let error):
            if isReorder { clearPendingOrder() }
            onFailure?()
            report(Notice(message: Self.message(for: error), scope: scope))
        }
    }

    /// Eine alte Meldung dieses Bereichs gilt nicht mehr, sobald der Nutzer es erneut versucht.
    func clearNotice(in scope: Scope) {
        if notice?.scope == scope { notice = nil }
    }

    /// **Die eine Meldestelle.** Eine Meldung eines Formularvorgangs wird nur angenommen, solange dieser Vorgang der aktive
    /// ist; der Fehler eines geschlossenen oder ersetzten Formulars wird verworfen (R-1, R-2; Nutzerentscheid 2026-12-06:
    /// keine neue Meldungsfläche, kein neuer Text).
    func report(_ notice: Notice) {
        guard isCurrent(notice.scope) else { return }
        self.notice = notice
    }

    /// Gehört der Bereich zu einem Formular, ist dessen Vorgang noch der aktive? Alle anderen Bereiche gelten immer.
    private func isCurrent(_ scope: Scope) -> Bool {
        guard case .form(let session) = scope else { return true }
        return activeForm == session
    }

    // MARK: - Formularvorgang

    /// Ein Formular wird sichtbar — **mit einer neuen Kennung je Besuch** (auch beim Rückweg Detail → Adresse → Detail).
    func formDidAppear(_ session: EPGFormSession) {
        activeForm = session
    }

    /// Ein Formular verschwindet. Entfernt wird **nur der eigene** Vorgang und seine Meldung: Ist inzwischen ein anderes
    /// Formular erschienen (der Rückruf kam später), bleibt dessen Aktivierung stehen (R-3).
    func formDidDisappear(_ session: EPGFormSession) {
        if activeForm == session { activeForm = nil }
        if notice?.scope == .form(session) { notice = nil }
    }

    /// Die Meldung eines Formularvorgangs für die Zeile in genau diesem Formular.
    func formNotice(for session: EPGFormSession) -> Notice? {
        guard let notice, notice.scope == .form(session) else { return nil }
        return notice
    }

    private func reportSyncAllFailure(run id: UUID) {
        guard latestSyncAll == id else { return }
        report(Notice(message: .syncFailed, scope: .actions))
    }

    /// Der Fehler eines Einzel-Abrufs: nur, wenn er der jüngste ist (und sein Formularvorgang noch aktiv, siehe `report`).
    func reportSyncFailure(_ message: Message, attempt: UUID) {
        guard latestSync?.id == attempt, let session = latestSync?.session else { return }
        report(Notice(message: message, scope: .form(session)))
    }

    func beginSync(session: EPGFormSession, target: EPGRefreshTarget) -> UUID {
        let attempt = SyncAttempt(session: session, target: target)
        latestSync = attempt
        return attempt.id
    }

    private func clearPendingOrder() {
        pendingOrder = nil
        rowsChangedSinceDrop = false
        pendingIsConfirmed = false
    }

    // MARK: - Meldungen

    /// Jeder Fehler wird zu einer festen Meldung; was nicht erkannt wird, heißt „Speichern fehlgeschlagen“.
    static func message(for error: any Error) -> Message {
        switch error {
        case EPGSourceError.limitReached: .limitReached
        case EPGSourceError.unknownSource, EPGAdoptionError.unknownPlaylist, EPGAdoptionError.noLegacyField,
             ImportError.sourceRemoved: .unknownSource
        case EPGAdoptionError.addressMissingOnDevice: .addressMissing
        case EPGAdoptionError.credentialUnavailable: .keychainUnreadable
        case EPGAdoptionError.blockedOnAppleTV: .changeOnPhone
        case EPGSourceActionError.parentalLocked: .parentalLocked
        default: .saveFailed
        }
    }
}

extension EPGSourceWriteModel.Message {
    /// Der Text der Meldungszeile; lauter bestehende Schlüssel.
    @MainActor var text: Text {
        switch self {
        case .limitReached: Text(EPGSourcesText.limitReached)
        case .unknownSource: Text(EPGSourcesText.unknownSource)
        case .deletedElsewhere: Text(EPGSourcesText.deletedElsewhere)
        case .addressMissing: Text(EPGSourcesText.addressMissing)
        case .keychainUnreadable: Text(EPGSourcesText.keychainUnreadable)
        case .parentalLocked: Text(verbatim: ParentalSensitiveArea.lockedWriteMessage)
        case .changeOnPhone: Text(EPGSourcesText.changeOnPhone)
        case .saveFailed: Text(EPGSourcesText.saveFailed)
        case .syncFailed: Text(EPGSourcesText.providerFailed)
        }
    }

    @MainActor var string: String {
        switch self {
        case .limitReached: String(localized: "Höchstens 5 aktive Quellen.")
        case .unknownSource: String(localized: "Diese Quelle gibt es nicht mehr.")
        case .deletedElsewhere: String(localized: "Diese Quelle wurde auf einem anderen Gerät gelöscht.")
        case .addressMissing: String(localized: "Adresse fehlt auf diesem Gerät")
        case .keychainUnreadable: String(localized: "Der Schlüsselbund ist gerade nicht lesbar.")
        case .parentalLocked: ParentalSensitiveArea.lockedWriteMessage
        case .changeOnPhone: String(localized: "Am iPhone oder iPad ändern")
        case .saveFailed: String(localized: "Speichern fehlgeschlagen.")
        case .syncFailed: String(localized: "Aktualisierung fehlgeschlagen")
        }
    }
}
