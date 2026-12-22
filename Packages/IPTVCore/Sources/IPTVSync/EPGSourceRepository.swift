import Foundation
import SwiftData
import IPTVModels

public enum EPGSourceError: Error, Equatable, Sendable {
    case unknownSource
    /// Schon fünf wirksame Quellen: Anlegen und Einschalten sind gesperrt (E4).
    case limitReached
    case invalidAddress
    case invalidName
    case invalidInterval
    /// Apple TV (B-905 PR 7a, P-08): Die Quelle lebt, hat aber noch keine Adressfassung (die Zeile ist unterwegs). Es wurde nichts
    /// geschrieben; „Adresse eingeben“ ist erst möglich, wenn die Fassung bekannt ist.
    case noAddressVersion
}

public extension Notification.Name {
    /// Signal nach einem bestätigten lokalen Adressschreiben auf Apple TV (Handeingabe oder Nachzug,
    /// B-905 PR 7b AT-4). Trägt bewusst keine Nutzlast und keine Adresse; die Oberfläche liest ihren
    /// Adress-Schnappschuss danach neu.
    static let epgLocalAddressDidStore = Notification.Name("IPTVSync.epgLocalAddressDidStore")
}

/// Erlaubte Intervalle in Stunden (E5); 0 heißt „Nur von Hand“.
public enum EPGRefreshInterval {
    public static let allowedHours: Set<Int> = [0, 6, 12, 24, 48]
}

/// **Schreibseite der EPG-Quellen-Liste** (B-905, Plan §3.1–3.3).
///
/// **Jede Methode fügt nur Zeilen ein.** Keine ändert oder löscht eine vorhandene `EPGSourceChange`;
/// der Zustand ist `EPGSettings.fold` über alle Zeilen. Gelesen wird immer die **ganze** Menge,
/// in einem ungeteilten Abruf ohne Deckel (Plan §3.2 Punkt 10) — sonst könnte eine Löschzeile
/// außerhalb der Auswahl liegen. Die Zählervergabe sieht denselben vollständigen Bestand.
///
/// **Adressen:** jede Eingabe erzeugt eine neue Fassung im Schlüsselbund, danach folgt die Zeile.
/// Davor steht der gerätelokale Vermerk „Anlegen läuft“ (R3-2): Endet die App dazwischen, räumt
/// `recoverPendingWrites` die verwaiste Fassung beim nächsten Start.
///
/// Von Hand als `ModelActor` ausgeschrieben, weil der Actor Abhängigkeiten mitbringt.
public actor EPGSourceRepository: ModelActor {
    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor

    static let logThreshold = 50_000

    let addressStore: any EPGAddressStoring
    let clock: @Sendable () -> Date
    /// Test-Naht: läuft nach dem Schreiben der Fassung, vor dem Einfügen der Zeile.
    var beforeRowInsert: (@Sendable () throws -> Void)?

    public init(
        modelContainer: ModelContainer,
        addressStore: any EPGAddressStoring,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        let context = ModelContext(modelContainer)
        self.modelExecutor = DefaultSerialModelExecutor(modelContext: context)
        self.modelContainer = modelContainer
        self.addressStore = addressStore
        self.clock = clock
    }

    public static func make(
        modelContainer: ModelContainer,
        addressStore: any EPGAddressStoring = EPGAddressStore.live()
    ) -> EPGSourceRepository {
        EPGSourceRepository(modelContainer: modelContainer, addressStore: addressStore)
    }

    func setBeforeRowInsert(_ hook: (@Sendable () throws -> Void)?) { beforeRowInsert = hook }

    // MARK: - Lesen

    /// **Alle Zeilen, in einem einzigen ungeteilten Abruf.** Eine SQL-Abfrage liefert eine konsistente
    /// Sicht; Seiten mit Offset über eine nicht eindeutige Sortierung könnten bei gleichzeitigen
    /// Änderungen (Löschen der Anbieter-Zeilen mit einer Playlist, Eintreffen aus iCloud) Zeilen
    /// auslassen oder doppelt liefern. Die Zeilenmenge wächst nur mit Nutzerhandlungen (Plan §3.2
    /// Punkt 10); es gibt keinen Deckel und keinen Offset.
    func readAllRows() throws -> [EPGChangeRow] {
        let rows = try modelContext.fetch(FetchDescriptor<EPGSourceChange>()).map(EPGChangeRow.init)
        if rows.count > Self.logThreshold {
            Log.epgSources.notice("epg-change-rows count=\(rows.count, privacy: .public)")
        }
        return rows
    }

    /// Der Zustand aus allen Zeilen; Anbieter-Zeilen wirken nur für vorhandene Playlists (A18).
    public func settings() throws -> EPGSettings {
        let rows = try readAllRows()
        let playlists = Set(try modelContext.fetch(FetchDescriptor<Source>()).map(\.id))
        return EPGSettings.fold(rows, livePlaylistIDs: playlists)
    }

    /// Die Adresse dieser Gerätes für eine lebende Quelle; `nil` = „Adresse fehlt auf diesem Gerät“.
    public func address(entryID: UUID) throws -> String? {
        guard let entry = try settings().entry(entryID), !entry.isDeleted else { return nil }
        let local = Set(try addressStore.versions(entryID: entryID))
        guard let version = entry.resolvableAddressVersion(localVersions: local) else { return nil }
        return try addressStore.load(entryID: entryID, version: version)
    }

    // MARK: - Schreiben (nur Einfügen)

    @discardableResult
    public func create(name: String?, address: String) throws -> UUID {
        let text = try validatedAddress(address)
        let state = try settings()
        guard state.liveEntries.filter(\.isEnabled).count < EPGSettings.maxEffectiveSources else {
            throw EPGSourceError.limitReached
        }
        let live = state.liveEntries
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayName = trimmed.isEmpty ? "Eigene Quelle \(live.count + 1)" : trimmed
        let sortIndex = (live.map(\.sortIndex).filter { $0 != Int.max }.max() ?? -1) + 1
        let entryID = UUID()
        let now = clock()
        try insertWithNewAddressVersion(entryID: entryID, address: text) { version in
            [EPGChangeRow(
                kind: .create, entryID: entryID, counter: 0, createdAt: now, displayName: displayName,
                addressVersionID: version, flag: true, sortIndex: sortIndex
            )]
        }
        return entryID
    }

    public func rename(entryID: UUID, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw EPGSourceError.invalidName }
        let state = try liveState(entryID)
        try insert([EPGChangeRow(
            kind: .name, entryID: entryID, counter: state.nextCounter(entryID: entryID, attribute: .name),
            createdAt: clock(), displayName: trimmed
        )])
    }

    public func setEnabled(entryID: UUID, enabled: Bool) throws {
        let state = try liveState(entryID)
        guard let entry = state.entry(entryID), entry.isEnabled != enabled else { return }
        if enabled, state.liveEntries.filter(\.isEnabled).count >= EPGSettings.maxEffectiveSources {
            throw EPGSourceError.limitReached
        }
        try insert([EPGChangeRow(
            kind: .enabled, entryID: entryID,
            counter: state.nextCounter(entryID: entryID, attribute: .enabled),
            createdAt: clock(), flag: enabled
        )])
    }

    public func setInterval(entryID: UUID, hours: Int) throws {
        guard EPGRefreshInterval.allowedHours.contains(hours) else { throw EPGSourceError.invalidInterval }
        let state = try liveState(entryID)
        try insert([EPGChangeRow(
            kind: .interval, entryID: entryID,
            counter: state.nextCounter(entryID: entryID, attribute: .interval),
            createdAt: clock(), intervalHours: hours
        )])
    }

    /// Neue Reihenfolge der lebenden Quellen: genannte zuerst in dieser Folge, nicht genannte danach in
    /// bisheriger Folge. Je Quelle mit geändertem Platz eine eigene `order`-Zeile (A9).
    /// - Returns: `true`, wenn Zeilen eingefügt wurden; `false`, wenn die Folge schon so war (unbekannte Kennungen
    ///   werden übergangen). Nur dieses bestätigte Ergebnis beendet die vorläufige Reihenfolge der Oberfläche (A-5).
    @discardableResult
    public func reorder(entryIDs: [UUID]) throws -> Bool {
        let state = try settings()
        let live = state.liveEntries
        let liveIDs = Set(live.map(\.entryID))
        var seen = Set<UUID>()
        var ordered = entryIDs.filter { liveIDs.contains($0) && seen.insert($0).inserted }
        ordered += live.map(\.entryID).filter { !seen.contains($0) }
        let now = clock()
        var rows: [EPGChangeRow] = []
        for (position, id) in ordered.enumerated() where live.first(where: { $0.entryID == id })?.sortIndex != position {
            rows.append(EPGChangeRow(
                kind: .order, entryID: id, counter: state.nextCounter(entryID: id, attribute: .order),
                createdAt: now, sortIndex: position
            ))
        }
        guard !rows.isEmpty else { return false }
        try insert(rows)
        return true
    }

    /// Fügt die Löschzeile ein und räumt danach alle Adressfassungen der Quelle. Scheitert nur das
    /// Räumen, bleibt die Löschung gültig; ein späterer Abgleich holt es nach (`purgeVersions`).
    public func delete(entryID: UUID) throws {
        _ = try liveState(entryID)
        try insert([EPGChangeRow(kind: .delete, entryID: entryID, counter: 1, createdAt: clock())])
        do {
            try addressStore.deleteAll(entryID: entryID)
        } catch {
            logQuietFailure(error, "epg-address-delete-all")
        }
    }

    /// **Nur über `EPGAddressChange`**: Ein Adresswechsel muss den laufenden Auftrag
    /// unter demselben Tor ungültig machen, unter dem ein Abruf sich anmeldet. Deshalb nicht öffentlich.
    func setAddress(entryID: UUID, address: String) throws {
        let text = try validatedAddress(address)
        let state = try liveState(entryID)
        let counter = state.nextCounter(entryID: entryID, attribute: .address)
        let now = clock()
        try insertWithNewAddressVersion(entryID: entryID, address: text) { version in
            [EPGChangeRow(
                kind: .address, entryID: entryID, counter: counter, createdAt: now, addressVersionID: version
            )]
        }
    }

    /// **Apple TV** (Plan §3.3): schreibt die Adresse gerätelokal unter die **geltende** Fassung der
    /// Quelle. Es entsteht keine Zeile; die Fassung bleibt dieselbe, deshalb trägt die Auftragskennung
    /// die Unterscheidung (Plan §7.2 Punkt 5, R3-3 — Aufrufer ist `EPGAddressChange`). Auf iPhone und
    /// iPad lehnt der Speicher das Überschreiben ab (`localOverwriteNotAllowed`). **Nur über
    /// `EPGAddressChange`**, deshalb nicht öffentlich.
    func saveLocalAddress(entryID: UUID, address: String) throws -> EPGLocalWriteResult {
        let text = try validatedAddress(address)
        let state = try liveState(entryID)
        // B-14, P-08: Eine lebende Quelle ohne Fassung (die Zeile ist unterwegs) ist nicht „unbekannt“; es ist vor der ersten
        // Änderung entschieden, nichts zu schreiben.
        guard let version = state.entry(entryID)?.addressVersionID else { return .noVersion }
        guard let local = addressStore as? any EPGLocalAddressOverwriting else {
            throw EPGAddressStoreError.localOverwriteNotAllowed
        }
        try local.saveLocal(entryID: entryID, version: version, address: text)
        // §25 AT-3: Auch nach dem Schlüsselbundzugriff kann eine Löschzeile aus iCloud eingetroffen sein (der Räumversuch des
        // Löschens lief davor). Dann bleibt kein Konto einer gelöschten Quelle zurück. Nur eine **gelesene** Löschung räumt:
        // Ein Lesefehler darf das Konto einer lebenden Quelle nicht entfernen.
        guard try settings().entry(entryID)?.isDeleted == false else {
            do { try addressStore.delete(entryID: entryID, version: version) } catch {
                logQuietFailure(error, "epg-local-write-gone-remove")
            }
            return .storedThenGone
        }
        NotificationCenter.default.post(name: .epgLocalAddressDidStore, object: nil)
        return .stored
    }

    /// Anbieter-EPG einer Playlist ein- oder ausschalten — unter dem Nutzerdaten-Tor mit
    /// Lebensdauer-Prüfung der Playlist.
    public func setProviderEnabled(playlist: UUID, enabled: Bool) async throws {
        try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .syncedUserData) {
            try requireSourceExists(playlist, in: modelContext)
            let state = try settings()
            try insert([EPGChangeRow(
                kind: .providerEnabled, entryID: playlist,
                counter: state.nextCounter(entryID: playlist, attribute: .providerEnabled),
                createdAt: clock(), flag: enabled
            )])
        }
    }

    public func setProviderInterval(playlist: UUID, hours: Int) async throws {
        guard EPGRefreshInterval.allowedHours.contains(hours) else { throw EPGSourceError.invalidInterval }
        try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .syncedUserData) {
            try requireSourceExists(playlist, in: modelContext)
            let state = try settings()
            try insert([EPGChangeRow(
                kind: .providerInterval, entryID: playlist,
                counter: state.nextCounter(entryID: playlist, attribute: .providerInterval),
                createdAt: clock(), intervalHours: hours
            )])
        }
    }

    // MARK: - Wiederaufnehmbarer Rückbau (R3-2)

    /// **Räumt Fassungen, deren Zeile nie eingefügt wurde** — der Start-Aufruf der Wiederaufnahme (Plan §23.5).
    /// Der Kern (`EPGPendingRecovery`) liest über einen frischen Kontext: Zu jedem gerätelokalen Vermerk
    /// „Anlegen läuft“ nennt lokal eine Zeile die Fassung, dann bleibt sie; sonst wird sie gelöscht. Der Vermerk fällt
    /// erst, wenn die Fassung nachweislich geklärt ist; scheitert das Löschen, bleibt er für den nächsten Start.
    /// Fassungen, die irgendeine Instanz dieses Prozesses gerade schreibt (`EPGInFlightVersions`), werden übergangen.
    /// - Returns: Zahl der gelöschten verwaisten Fassungen.
    @discardableResult
    public func recoverPendingWrites() throws -> Int {
        try EPGPendingRecovery.recover(addressStore: addressStore, container: modelContainer).removed
    }

    // MARK: - Intern

    private func validatedAddress(_ raw: String) throws -> String {
        guard EPGFeedAddress.validated(raw) != nil else { throw EPGSourceError.invalidAddress }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func liveState(_ entryID: UUID) throws -> EPGSettings {
        let state = try settings()
        guard let entry = state.entry(entryID), !entry.isDeleted else { throw EPGSourceError.unknownSource }
        return state
    }

    func insert(_ rows: [EPGChangeRow]) throws {
        for row in rows { modelContext.insert(row.makeModel()) }
        try modelContext.saveUnlessResetting()
    }

    func clearPendingQuietly(entryID: UUID, version: UUID) {
        do { try addressStore.clearPending(entryID: entryID, version: version) } catch {
            logQuietFailure(error, "epg-pending-clear")
        }
    }

    /// Test-Naht: legt Zeilen unverändert an, wie sie CloudKit von einem anderen Gerät lieferte
    /// (auch doppelt, auch ohne `create`). Kein Produktionsweg.
    func insertDeliveredRows(_ rows: [EPGChangeRow]) throws {
        for row in rows { modelContext.insert(row.makeModel()) }
        try modelContext.save()
    }
}

/// Der Ausgang des lokalen Schreibens auf Apple TV (B-905 PR 7a, §25 AT-3): Was in Kennung, Konto und Folgeabruf geschah, hängt
/// an genau diesen drei Ausgängen — jeder andere Fehler wirft.
enum EPGLocalWriteResult: Sendable, Equatable {
    /// Vor der ersten Änderung entschieden: Die lebende Quelle hat keine Fassung. Nichts geschrieben, die Kennung geht zurück.
    case noVersion
    /// Die Adresse steht lokal unter der geltenden Fassung.
    case stored
    /// Geschrieben, danach eine Fernlöschung erkannt und das Konto entfernt: Die Kennung bleibt entwertet (AS-5).
    case storedThenGone
}
