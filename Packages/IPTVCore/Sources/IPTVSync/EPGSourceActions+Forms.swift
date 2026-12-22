import Foundation
import IPTVModels

extension EPGSourceRepository {
    /// Die Formular-Handlungen mit Prüfung **auf dem Aktor**: nach dem Warten auf ihn, vor der ersten Änderung. Zwischen der
    /// Prüfung und der Änderung liegt kein `await` (B-905 PR 6c, Plan §24.15 A-1).
    func guardedCreate(name: String, address: String, writeGuard: EPGWriteGuard) async throws -> UUID {
        try await writeGuard.require()
        // Nie ein Name aus dem Paket oder aus der Adresse (B-4): Die Oberfläche liefert den lokalisierten Vorgabenamen.
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw EPGSourceError.invalidName }
        return try create(name: name, address: address)
    }

    func guardedRename(entryID: UUID, name: String, writeGuard: EPGWriteGuard) async throws {
        try await writeGuard.require()
        try rename(entryID: entryID, name: name)
    }

    func guardedSetInterval(entryID: UUID, hours: Int, writeGuard: EPGWriteGuard) async throws {
        try await writeGuard.require()
        try setInterval(entryID: entryID, hours: hours)
    }

    func guardedSetAddress(entryID: UUID, address: String, writeGuard: EPGWriteGuard) async throws {
        try await writeGuard.require()
        try setAddress(entryID: entryID, address: address)
    }

    /// Apple TV: dieselbe Prüfung auf dem Aktor, danach der lokale Schreibweg — kein `await` dazwischen (§25 T5).
    func guardedSaveLocalAddress(
        entryID: UUID, address: String, writeGuard: EPGWriteGuard
    ) async throws -> EPGLocalWriteResult {
        try await writeGuard.require()
        return try saveLocalAddress(entryID: entryID, address: address)
    }

    /// Löschzeile, danach die Fassungen (`delete`). Scheitert nur das Räumen, bleibt die Löschung gültig.
    func guardedDelete(entryID: UUID, writeGuard: EPGWriteGuard) async throws {
        try await writeGuard.require()
        try delete(entryID: entryID)
    }
}

/// **Die Formular-Handlungen der Fassade** (B-905 PR 6c, Plan §24.6): Hinzufügen, Name, Adresse, Intervall, Löschen und der
/// Abruf je Zeile. Dieselben Regeln wie die Listen-Handlungen: geschlossen `notOffered`, die Prüfung beim Auslösen, die
/// frische Prüfung an der Schreibstelle nach jedem Warten, Übernehmen oder gewöhnlich schreiben unter der Sperre der Playlist.
///
/// **Eine Altfeld-Zeile übernimmt bei jeder echten Änderung** (Name, Adresse, Intervall, Löschen); ein bloßer **Abruf**
/// übernimmt nie und schreibt nichts (N-11). Fehlt die Adresse auf diesem Gerät, sind Löschen und „Adresse eingeben“
/// erlaubt, alles andere gesperrt (A-5; das entscheidet die Schreibstelle).
extension EPGSourceActions {
    // MARK: - Hinzufügen

    /// Legt eine Quelle an und startet sofort ihren ersten Abruf (N-6). `name` ist nie leer: Die Oberfläche liefert den
    /// lokalisierten Vorgabenamen, das Paket erfindet keinen (B-4).
    public func create(name: String, address: String, proceed: @escaping SourceWriteProceed) async throws -> UUID {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let since = backgroundEpoch
        let epoch = ActivityQuiesce.current.epoch
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        let entryID = try await sources.guardedCreate(name: name, address: address, writeGuard: writeGuard)
        startFollowUpSync(entryID: entryID, since: since, epoch: epoch)
        return entryID
    }

    // MARK: - Eine Quelle ändern

    public func rename(
        entryID: UUID, name: String, legacyPlaylist: UUID?, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        try await change(
            Target(entryID: entryID, legacyPlaylist: legacyPlaylist, adoptionName: adoptionName),
            action: .rename(name), proceed: proceed
        ) { id, writeGuard in try await self.sources.guardedRename(entryID: id, name: name, writeGuard: writeGuard) }
    }

    public func setInterval(
        entryID: UUID, hours: Int, legacyPlaylist: UUID?, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        try await change(
            Target(entryID: entryID, legacyPlaylist: legacyPlaylist, adoptionName: adoptionName),
            action: .setInterval(hours: hours), proceed: proceed
        ) { id, writeGuard in
            try await self.sources.guardedSetInterval(entryID: id, hours: hours, writeGuard: writeGuard)
        }
    }

    /// „Adresse ändern“ und „Adresse eingeben“. Der Wechsel macht den laufenden Auftrag der alten Fassung ungültig
    /// (`EPGAddressChange`) und startet den Abruf der **neuen** sofort (N-6, A-3).
    public func setAddress(
        entryID: UUID, address: String, legacyPlaylist: UUID?, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        let since = backgroundEpoch
        let epoch = ActivityQuiesce.current.epoch
        let changed = try await change(
            Target(entryID: entryID, legacyPlaylist: legacyPlaylist, adoptionName: adoptionName),
            action: .setAddress(address), proceed: proceed
        ) { id, writeGuard in
            var addressChange = EPGAddressChange(sources: self.sources, cache: self.cache)
            addressChange.writeGuard = writeGuard
            if let coordinator = self.makeCoordinator?() {
                addressChange.localChangeNote = { await coordinator.noteLocalAddressChange(.external(entryID: $0)) }
            }
            // Apple TV (B-905 PR 7a, §25 B-1, T1): eine eigene Quelle schreibt die Adresse nur gerätelokal unter ihre geltende
            // Fassung — nie eine `address`-Zeile, nie ein synchronisierbares Konto. Eine Altfeld-Zeile übernimmt Apple TV nie
            // (`adopt` verweigert dort mit `blockedOnAppleTV`, noch vor jeder Änderung); ist sie am iPhone inzwischen
            // übernommen, landet die Handlung hier auf der übernommenen Quelle.
            if self.isAppleTV {
                try await addressChange.saveLocalAddress(entryID: id, address: address)
            } else {
                try await addressChange.setAddress(entryID: id, address: address)
            }
        }
        startFollowUpSync(entryID: changed, since: since, epoch: epoch)
    }

    /// „Quelle löschen“: **erst die Löschzeile, dann der Räumversuch der Fassungen, dann der Abbruch des Laufs** (§24.18
    /// AS-6, Nutzerentscheid S-3; ersetzt A-6). Eine abgewiesene oder gescheiterte Löschung bricht nie einen Lauf ab. Scheitert
    /// nur das Entfernen der Fassungen, bleibt die Löschung gültig und der Lauf wird trotzdem abgebrochen; der Abgleich räumt
    /// später auf, fremde Fassungen bleiben.
    public func delete(
        entryID: UUID, legacyPlaylist: UUID?, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        try await change(
            Target(
                entryID: entryID, legacyPlaylist: legacyPlaylist, adoptionName: adoptionName, tolerating: .unknownSource
            ),
            action: .delete, proceed: proceed
        ) { id, writeGuard in
            // Die Prüfung der Fassade und die Löschzeile stehen in `guardedDelete`; wirft es, läuft nichts ab.
            try await self.sources.guardedDelete(entryID: id, writeGuard: writeGuard)
            await self.makeCoordinator?().cancel(.external(entryID: id))
        }
    }

    // MARK: - Anbieter

    /// Intervall des Anbieter-Programms einer Playlist; trägt sie ein Marker-Altfeld, übernimmt die Handlung es.
    public func setProviderInterval(
        playlist: UUID, hours: Int, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        try await adopt(
            playlist: playlist, action: .setProviderInterval(hours: hours), name: adoptionName, writeGuard: writeGuard,
            providerFallback: true
        )
    }

    // MARK: - Abruf

    /// „Jetzt synchronisieren“ für ein Ziel. Ein Abruf schreibt nie eine Änderungszeile: Eine Altfeld-Zeile läuft über
    /// `.provider(playlist)` und wird **nicht** übernommen (N-11). Das Ergebnis setzt keinen Zustand (U7).
    ///
    /// `carried` (B-905 PR 9): Ein Systemauftrag trägt diesen Abruf. Die Fassade merkt sich die Hintergrund-Epoche **der Art**
    /// beim Auslösen (`admissionEpoch(carried:)`, AO9-1) — ein getragener Aufrufer liest nie den Zähler der nicht getragenen.
    /// **Jugendschutz (AO9-9, gewollt):** Die Prüfung des Schreibschutzes gilt nur am Einstieg; eine Sperre im Hintergrund beendet
    /// einen schon getragenen Abruf nicht.
    ///
    /// `since`: Die Epoche der Art, die der Aufrufer **vor** der Phasenprüfung des Trägers gemerkt hat
    /// (`EPGSyncCarrier.carry(epoch:_:)`, G-22); ohne Angabe liest die Fassade sie hier beim Auslösen.
    public func syncNow(
        _ target: EPGRefreshTarget, carried: Bool = false, since: UInt64? = nil, proceed: @escaping SourceWriteProceed
    ) async throws -> EPGRunResult? {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        guard let coordinator = makeCoordinator?() else { throw EPGSourceActionError.notOffered }
        let since = since ?? coordinator.admissionEpoch(carried: carried)
        try await EPGWriteGuard.capture(proceed: proceed).require()
        return await coordinator.syncNow(target, since: since, carried: carried)
    }

    /// „Abbrechen“: ein wartender Lauf läuft nie, ein laufender endet. Kein Wort, kein Fehlerstatus.
    public func cancelSync(_ target: EPGRefreshTarget) async throws {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        await makeCoordinator?().cancel(target)
    }

    // MARK: - Intern

    /// Die Zeile, auf die eine Formular-Handlung zielt: bei einer Altfeld-Zeile (`legacyPlaylist`) mit dem lokalisierten Namen
    /// der Übernahme; `tolerating`: ein Fehler, der auf einer inzwischen übernommenen Quelle kein Fehler ist (Löschen).
    private struct Target {
        let entryID: UUID
        let legacyPlaylist: UUID?
        let adoptionName: String
        var tolerating: EPGSourceError?
    }

    /// Eine Änderung an einer Quelle: gewöhnlich über `existing`, oder — bei einer Altfeld-Zeile — als Übernahme mit dieser
    /// Handlung; ist das Altfeld inzwischen übernommen, führt `existing` sie auf der übernommenen Quelle aus.
    /// - Returns: die Kennung der Quelle, auf der die Handlung wirkte.
    @discardableResult
    private func change(
        _ target: Target, action: EPGAdoptionAction, proceed: @escaping SourceWriteProceed,
        existing: (UUID, EPGWriteGuard) async throws -> Void
    ) async throws -> UUID {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        guard let playlist = target.legacyPlaylist else {
            try await existing(target.entryID, writeGuard)
            return target.entryID
        }
        let adopted = EPGLegacyAdoption.entryID(forPlaylist: playlist)
        let outcome = try await adopt(
            playlist: playlist, action: action, name: target.adoptionName, writeGuard: writeGuard
        )
        if case .alreadyAdopted = outcome {
            do { try await existing(adopted, writeGuard) } catch let error as EPGSourceError where error == target.tolerating {}
        }
        return adopted
    }

    var backgroundEpoch: UInt64 { makeCoordinator?().backgroundEpoch ?? 0 }

    /// Die Epoche der Art (`EPGRefreshCoordinator.admissionEpoch(carried:)`) für den Träger-Aufruf; ohne Koordinator 0.
    public func admissionEpoch(carried: Bool) -> UInt64 { makeCoordinator?().admissionEpoch(carried: carried) ?? 0 }

    /// Der erste Abruf nach Hinzufügen oder Adresswechsel (N-6): in einer eigenen Aufgabe, die keiner Ansicht gehört. Das
    /// Ergebnis setzt keinen Zustand (U7); die Hintergrund-Epoche beim Auslösen gilt (A-2), ein Folgeabruf nach dem
    /// Hintergrund startet nicht. **Beide Epochen — Hintergrund und Reset — stammen vom Einstieg der Handlung** (§24.18 AK-4):
    /// Ein Reset, der zwischen Einstieg und dem Start dieser Aufgabe vollständig durchlief, lässt den Abruf nicht mehr zu.
    func startFollowUpSync(entryID: UUID, since: UInt64, epoch: UInt64) {
        guard let coordinator = makeCoordinator?() else { return }
        Task { _ = await coordinator.syncNow(.external(entryID: entryID), since: since, epoch: epoch) }
    }
}
