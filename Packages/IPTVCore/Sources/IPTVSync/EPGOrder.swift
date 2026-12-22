import Foundation
import SwiftData
import IPTVModels

/// Wozu ein Auftrag schreibt (B-905, R3-4).
enum EPGOrderPurpose: Sendable, Equatable {
    /// Ein Abruf schreibt neue Sendungen (Vollimport, stille Erneuerung, externer Abruf) — oder
    /// räumt auf dem Altweg, weil die Playlist keine Adresse mehr nennt.
    case `import`
    /// Der Leerpfad einer Räumregel (Plan §4.4). Geprüft wird unmittelbar vor dem Marker die
    /// **aktuelle** Bedingung dieser Regel statt der Import-Spalte der Tabelle.
    case clear(EPGStorePolicy.ClearRule)
}

/// **Ein Auftrag an einen EPG-Bestand** (B-905, Plan §7.2, Fehlerklasse B).
///
/// Bestand (`storeID` = `sourceID` einer Playlist oder `entryID` einer externen Quelle),
/// Auftragskennung, Zweck und — bei externen Quellen — die Adressfassung, die beim Anmelden galt.
/// Ein Auftrag entsteht nur beim Anmelden unter dem Tor (`beginProgrammeAttempt`); sein Ergebnis
/// wird nur übernommen, solange `isStillValid` gilt.
struct EPGOrder: Sendable, Equatable {
    let storeID: UUID
    let attemptID: UUID
    let purpose: EPGOrderPurpose
    /// Die geltende Adressfassung beim Anmelden; `nil` bei einer Playlist.
    let addressVersionID: UUID?
    /// **Stand des Freigabeschalters beim Anmelden** (B-905 PR 4, Plan §5.2 „Rückweg"). Geschlossen
    /// gilt für den eigenen Bestand einer Playlist der Weg von `release/2.0` vor B-905: Ein Import ist
    /// zugelassen wie früher (Besitzer lebt, Auftragskennung stimmt), ganz gleich, was die
    /// Änderungszeilen sagen; ein Räumauftrag nie. Externe Bestände prüfen unverändert.
    let sourcesGateIsOpen: Bool
    /// **Welchen Importweg der Auftrag erwartet** (B-905 PR 4, Plan §4.4). Der Import entscheidet vor
    /// dem Download (`legacyPath` oder `providerFeeds`) und meldet sich mit dieser Erwartung an; die
    /// Prüfung verlangt an jeder Schreibstelle, dass die Tabelle **jetzt** denselben Weg erlaubt.
    /// Kippt er dazwischen (etwa durch eine Übernahme aus iCloud), scheitert der Auftrag, statt das
    /// Altfeld nach der Übernahme noch einmal zu lesen. `nil`: nur „irgendein Schreiben erlaubt"
    /// (Xtream, bei dem beide Wege dieselbe Adresse meinen, und die Grundformen der Tests).
    var expectedWrite: EPGStorePolicy.ImportWrite?
    /// **Der Kopf-Stand, von dem dieser Auftrag abhängt** (B-905 PR 5a, Fix-Plan F2): die Generation des
    /// Hauptbuchs bei der Anmeldung (`EPGHeaderLedger`). `nil`: ungebunden (eigene Adresse, Xtream,
    /// externe Quellen). Ein Wertfeld, kein Schema.
    var headerGeneration: UInt64?

    /// **Die eine Prüffunktion** aller Schreibstellen (Plan §7.2). `context` muss ein **frischer**
    /// Kontext sein: Nur er sieht eben aus iCloud eingetroffene Zeilen und die zuletzt
    /// gespeicherte Auftragskennung, nicht den Zwischenstand eines Aktors.
    ///
    /// - Der Besitzer lebt (`epgStoreOwnerExists`).
    /// - Die gespeicherte Auftragskennung ist die eigene.
    /// - Der Bestand darf diesen Auftrag noch annehmen (`isAdmissible`).
    func isStillValid(in context: ModelContext, lookup: EPGOrderLookup = EPGOrderLookup()) throws -> Bool {
        guard try storedAttemptID(in: context) == attemptID else { return false }
        // Ein an den Kopf gebundener Auftrag gilt nur, solange sich der Kopf-Stand nicht geändert hat — auch
        // dann nicht, wenn die Änderung scheiterte oder die Kennung nicht erneuert wurde.
        if let headerGeneration, EPGHeaderLedger.snapshot(storeID).generation != headerGeneration { return false }
        return try isAdmissible(in: context, lookup: lookup)
    }

    /// Der Teil der Prüfung, der schon **vor** dem Schreiben der Auftragskennung gilt — das
    /// Anmelden (Plan §7.2 Punkt 1) nutzt ihn, weil die eigene Kennung dort erst entsteht.
    /// `isStillValid` ist diese Prüfung plus der Kennungsvergleich.
    ///
    /// - Externe Quelle: Zweck `import`, eingeschaltet, wirksam (unter den ersten fünf), geltende
    ///   Adressfassung unverändert.
    /// - Eigener Bestand einer Playlist: `import` nur, wenn die Tabelle in §4.4 das Schreiben noch
    ///   erlaubt; `clear(R1/R2)` nur, solange die Räumregel **jetzt** gilt.
    ///
    /// `lookup.addresses` (B-905 PR 4, „Erst Quelle laden"): Mit dem Adressspeicher scheitert auch ein
    /// Import, dessen Playlist während des Downloads zum Stellvertreter einer ladbaren Quelle wird.
    ///
    /// **Rückweg:** Bei geschlossenem Schalter liest die Prüfung für eine Playlist keine Änderungszeile —
    /// ein Lesefehler dort kann den Altimport nicht abbrechen.
    func isAdmissible(in context: ModelContext, lookup: EPGOrderLookup = EPGOrderLookup()) throws -> Bool {
        guard try epgStoreOwnerExists(storeID, in: context) else { return false }
        if !sourcesGateIsOpen, try Self.isPlaylist(storeID, in: context) { return purpose == .import }
        let state = try EPGOrderState.read(in: context, lookup: lookup)
        if state.playlistIDs.contains(storeID) {
            let facts = try state.facts(playlist: storeID, in: context, lookup: lookup)
            switch purpose {
            case .import: return admitsImport(EPGStorePolicy.importWrite(facts))
            case .clear(.r1): return EPGStorePolicy.r1Applies(facts)
            case .clear(.r2): return EPGStorePolicy.r2Applies(facts)
            }
        }
        guard purpose == .import, let entry = state.settings.entry(storeID), !entry.isDeleted else {
            return false
        }
        return entry.isEnabled && entry.isEffective && entry.addressVersionID == addressVersionID
    }

    /// Erlaubt die Tabelle den Weg, den dieser Auftrag erwartet? Ohne Erwartung genügt jedes Schreiben.
    private func admitsImport(_ allowed: EPGStorePolicy.ImportWrite) -> Bool {
        guard allowed != .nothing else { return false }
        guard let expectedWrite else { return true }
        return allowed == expectedWrite
    }

    /// Ist der Bestand der einer Playlist? Eine Abfrage ohne die Änderungszeilen — der Rückweg liest
    /// sie nicht, wie `release/2.0`.
    static func isPlaylist(_ storeID: UUID, in context: ModelContext) throws -> Bool {
        try context.fetchCount(FetchDescriptor<Source>(predicate: #Predicate { $0.id == storeID })) > 0
    }

    /// Die geltende Adressfassung eines Bestands; `nil` für eine Playlist oder eine unbekannte Quelle.
    static func currentAddressVersion(
        of storeID: UUID, in context: ModelContext, lookup: EPGOrderLookup = EPGOrderLookup()
    ) throws -> UUID? {
        try lookup.beforeChangeRowRead?()
        let rows = try context.fetch(
            FetchDescriptor<EPGSourceChange>(predicate: #Predicate { $0.entryID == storeID })
        ).map(EPGChangeRow.init)
        guard !rows.isEmpty else { return nil }
        return EPGSettings.fold(rows).entry(storeID)?.addressVersionID
    }

    /// Die gespeicherte Auftragskennung — von der Zeile, die der Programm-Leser wählt
    /// (`SourceMetaSelection`, B-939); dort schreiben auch die Statusschreiber.
    private func storedAttemptID(in context: ModelContext) throws -> UUID? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: storeID, in: context)?
            .lastProgrammeAttemptID
    }
}

/// Der Zustand, den die Prüfung liest: alle Änderungszeilen (ohne Deckel, Plan §3.2 Punkt 10) und
/// die vorhandenen Playlists.
struct EPGOrderState {
    let playlistIDs: Set<UUID>
    let settings: EPGSettings

    static func read(in context: ModelContext, lookup: EPGOrderLookup = EPGOrderLookup()) throws -> EPGOrderState {
        let playlists = Set(try context.fetch(FetchDescriptor<Source>()).map(\.id))
        try lookup.beforeChangeRowRead?()
        let rows = try context.fetch(FetchDescriptor<EPGSourceChange>()).map(EPGChangeRow.init)
        return EPGOrderState(playlistIDs: playlists, settings: EPGSettings.fold(rows, livePlaylistIDs: playlists))
    }

    /// Die Werte für `EPGStorePolicy` zu Playlist `playlist`. Ohne Änderungszeilen ergibt das
    /// „Vorgabe, nicht übernommen" — der Altweg wie heute. Gebaut von `EPGStorePolicy.facts`, derselben
    /// Funktion, mit der die Lesereihenfolge (B-905 PR 3) entscheidet.
    ///
    /// `lookup.addresses`: der Adressspeicher dieses Geräts. Nur mit ihm kennt der Import die Ausnahme „Erst
    /// Quelle laden" (`replacementAddressIsLocal`); gefragt wird er nur, solange P Stellvertreter bei
    /// „ausdrücklich an" ist. Ein Lesefehler wird geworfen — die Aufrufer behandeln ihn wie eine
    /// unlesbare Tabelle (alter Stand bleibt).
    func facts(
        playlist: UUID, in context: ModelContext, lookup: EPGOrderLookup = EPGOrderLookup()
    ) throws -> EPGStorePolicy.Facts {
        var facts = try EPGStorePolicy.facts(playlist: playlist, settings: settings) {
            try Self.marker(of: $0, in: context)
        }
        guard let addresses = lookup.addresses, facts.provider == .explicitOn, EPGStorePolicy.servesAsProxy(facts),
              let entry = settings.entries.first(where: { $0.legacyPlaylistSourceID == playlist && !$0.isDeleted })
        else { return facts }
        let local = Set(try addresses.versions(entryID: entry.entryID))
        facts.replacementAddressIsLocal = entry.resolvableAddressVersion(localVersions: local) != nil
        return facts
    }

    /// Marker und Herkunft von der Zeile, die der Programm-Leser wählt (`SourceMetaSelection`, B-939).
    private static func marker(of sourceID: UUID, in context: ModelContext) throws -> EPGStoreMarker? {
        try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: sourceID, in: context)
            .map(EPGStoreMarker.init(row:))
    }
}

/// **Was die Auftragsprüfung außer dem Store liest** (B-905 PR 4): den Adressspeicher dieses Geräts für
/// „Erst Quelle laden" und eine Test-Naht vor jeder Lesung der Änderungszeilen. Produktiv baut ihn nur
/// `ChannelCacheRepository.orderLookup` — dort ist der Adressspeicher immer gesetzt.
struct EPGOrderLookup: Sendable {
    var addresses: (any EPGAddressStoring)?
    /// Läuft unmittelbar vor jeder Abfrage der Änderungszeilen; ein Wurf ist ein Lesefehler. Produktiv `nil`.
    var beforeChangeRowRead: (@Sendable () throws -> Void)?

    init(addresses: (any EPGAddressStoring)? = nil, beforeChangeRowRead: (@Sendable () throws -> Void)? = nil) {
        self.addresses = addresses
        self.beforeChangeRowRead = beforeChangeRowRead
    }
}
