import Foundation
import SwiftData
import IPTVEPG
import IPTVModels

/// Jetzt/Gleich samt der Lesefassung, gegen die gelesen wurde (B-905 PR 3).
public struct ProgrammeNowNextRead: Sendable, Equatable {
    public let nowNext: NowNext
    /// `nil` nur, wenn es nichts zu fragen gab (weder Kennung noch Name) — dann hängt das leere
    /// Ergebnis an keiner Fassung.
    public let version: EPGReadVersion?
}

/// „Hat die Playlist überhaupt Programmdaten?" samt Lesefassung (B-905 PR 3).
public struct ProgrammePresenceRead: Sendable, Equatable {
    public let hasProgrammes: Bool
    public let version: EPGReadVersion
}

/// **Der Vergleichswert einer Lesung** (B-905, Plan §4.3): die Lesefassung und der Marker des eigenen
/// Bestands der aktiven Playlist.
///
/// Der eigene Marker steht zusätzlich darin, weil die bestehenden Rückgaben (`generation`,
/// `generations`) ihn auch dann tragen, wenn die Tabelle in §4.4 den eigenen Bestand nicht lesen
/// lässt. Bei geschlossenem Freigabeschalter ist der Wert genau der heutige: ein Marker.
///
/// **Kennungslisten (B-905 Stufe 2, Plan §21.5 L2):** `listedStores` sind die zusätzlichen, streng
/// gelesenen Bestände, deren Listenmarke gleich ihrem Marker ist — beides aus **derselben** gewählten
/// Meta-Zeile. Die Menge ist kein Teil der Lesefassung (`EPGReadVersion` bleibt öffentlich
/// unverändert), zählt aber zum Vergleichswert: Ändert sich eine Marke während eines Versuchs (etwa
/// G/G → G/nil durch die Kennungsumschreibung), wird wiederholt wie bei einem Umschwenk.
struct EPGReadSnapshot: Sendable, Equatable {
    let version: EPGReadVersion
    let ownGeneration: UUID?
    let listedStores: Set<EPGReadStore>

    init(version: EPGReadVersion, ownGeneration: UUID?, listedStores: Set<EPGReadStore> = []) {
        self.version = version
        self.ownGeneration = ownGeneration
        self.listedStores = listedStores
    }
}

extension ProgrammeStore {
    /// Liest die Lesefassung der Playlist und führt `read` konsistent dagegen aus (Plan §4.3).
    ///
    /// Vor und nach jeder Lesung wird der Schnappschuss erhoben; weicht er ab, wird wiederholt
    /// (`ProgrammeFetch.retryingOnChange`, dieselbe Politik wie `readConsistently`). Damit gehört das
    /// Ergebnis immer zu genau einer Fassung — auch wenn eine Räumregel oder ein Umschwenk mitten in
    /// der Lesung läuft (C25).
    ///
    /// **Kosten des Schnappschusses:** Schalter zu: eine Abfrage (der Marker, wie heute). Schalter auf:
    /// drei Abfragen (Playlists, Änderungszeilen, Meta-Zeilen). Je Versuch also 2 bzw. 6.
    func readScoped<Result>(
        playlist: UUID, _ read: (EPGReadSnapshot) throws -> Result
    ) throws -> (result: Result, snapshot: EPGReadSnapshot) {
        let outcome = try ProgrammeFetch.retryingOnChange(
            readToken: { try readSnapshot(playlist: playlist) },
            read: { snapshot -> Result in
                readAttemptCount += 1
                let result = try read(snapshot)
                try afterScopedReadForTesting?()
                return result
            }
        )
        return (outcome.result, outcome.token)
    }

    /// Erhebt die geordnete Liste aus Bestand und Marker. Reine Lesung: verändert den Kontext nicht.
    func readSnapshot(playlist: UUID) throws -> EPGReadSnapshot {
        guard readScopeGateIsOpen else {
            // Wörtlich der heutige Weg: eine Marker-Lesung des eigenen Bestands.
            readQueryCount += 1
            let generation = try ProgrammeFetch.activeGeneration(sourceID: playlist, in: modelContext)
            let input = EPGReadScopeInput(
                activePlaylist: playlist, gateIsOpen: false, settings: EPGSettings.fold([]),
                markers: [playlist: EPGStoreMarker(generation: generation, originIsCustom: false)],
                legacyFieldPlaylists: []
            )
            return EPGReadSnapshot(version: EPGReadScope.resolve(input), ownGeneration: generation)
        }
        let (input, listMarks) = try readScopeInput(playlist: playlist)
        let version = EPGReadScope.resolve(input)
        return EPGReadSnapshot(
            version: version, ownGeneration: input.markers[playlist]?.generation,
            listedStores: channelListsEnabled ? Self.listedStores(of: version, listMarks: listMarks) : []
        )
    }

    /// **Die Bestände mit gültiger Kennungsliste** (Plan §21.3, §21.5 L1/L2): nur zusätzliche, streng
    /// gelesene Bestände mit Marker, deren Listenmarke gleich diesem Marker ist. Der eigene Bestand
    /// (`.ownLegacy`) nie. Keine Abfrage: Die Marken stammen aus der Meta-Abfrage des Schnappschusses.
    static func listedStores(of version: EPGReadVersion, listMarks: [UUID: UUID]) -> Set<EPGReadStore> {
        Set(version.stores.filter { store in
            guard store.isAdditional, let generation = store.generation else { return false }
            return listMarks[store.storeID] == generation
        })
    }

    /// **Playlists mit Marker-Altfeld** (Regel 3) — der Marker zählt nur an der **maßgeblichen** Zeile je
    /// Playlist (`SourceRepository.authoritativeRow`), genau wie bei der Übernahme. Bei
    /// Duplikaten mit abweichenden Markern sind sich Anzeige und Übernahme so einig: sichtbar heißt
    /// übernehmbar. Ohne Datenbankabfrage, aus den ohnehin geladenen Zeilen.
    static func legacyFieldPlaylists(_ sources: [Source]) -> Set<UUID> {
        Set(Dictionary(grouping: sources, by: \.id).compactMap { id, rows in
            SourceRepository.authoritativeRow(in: rows)?.epgOverrideSetAt != nil ? id : nil
        })
    }

    /// Die drei Abfragen des offenen Schalters. Die Meta-Zeilen werden je Bestand mit derselben Regel
    /// gewählt wie überall (`SourceMetaSelection`, B-939) — nur hier aus einer Abfrage statt einer je
    /// Bestand. `listMarks` trägt die Listenmarke **derselben** gewählten Zeile wie der Marker (nur
    /// gesetzte Marken).
    private func readScopeInput(playlist: UUID) throws -> (input: EPGReadScopeInput, listMarks: [UUID: UUID]) {
        readQueryCount += 1
        let sources = try modelContext.fetch(FetchDescriptor<Source>())
        readQueryCount += 1
        let rows = try modelContext.fetch(FetchDescriptor<EPGSourceChange>()).map(EPGChangeRow.init)
        readQueryCount += 1
        let metas = try modelContext.fetch(FetchDescriptor<CachedSourceMeta>())

        let playlistIDs = Set(sources.map(\.id))
        let selected = Dictionary(grouping: metas, by: \.sourceID).compactMapValues { rows in
            SourceMetaSelection.selectMetaRow(for: .programme, among: rows)
        }
        let input = EPGReadScopeInput(
            activePlaylist: playlist,
            gateIsOpen: true,
            // Wie die Auftragsprüfung: kein Lesedeckel, Anbieter-Zeilen nur für lebende Playlists.
            settings: EPGSettings.fold(rows, livePlaylistIDs: playlistIDs),
            markers: selected.mapValues(EPGStoreMarker.init(row:)),
            legacyFieldPlaylists: Self.legacyFieldPlaylists(sources)
        )
        return (input, selected.compactMapValues(\.programmeChannelListGeneration))
    }

    // MARK: - Testnähte

    /// Öffnet oder schließt die Lesereihenfolge für diesen Store. In der App gilt immer
    /// `EPGSourcesReleaseGate.isOfferedInThisBuild`; nur Tests rufen das.
    func setReadScopeGateForTesting(_ isOpen: Bool) {
        readScopeGateIsOpen = isOpen
    }

    /// Schaltet die Kennungslisten für diesen Store ab (`false`) oder wieder an: Abgeschaltet nennt der
    /// Schnappschuss keinen gelisteten Bestand, und jede Lesung nimmt den Weg ohne Liste (Vorprobe wie
    /// in PR 3). Für Differenz- und Abfragezahl-Tests; in der App immer an.
    func setChannelListsEnabledForTesting(_ isEnabled: Bool) {
        channelListsEnabled = isEnabled
    }

    /// Läuft nach jeder Lesung und vor der Nachprüfung der Fassung — damit eine Änderung genau
    /// zwischen Vor- und Nachlesung deterministisch prüfbar ist (C25).
    func setAfterScopedReadForTesting(_ hook: (@Sendable () throws -> Void)?) {
        afterScopedReadForTesting = hook
    }

    /// Läuft innerhalb einer Seite nach jedem aufgelösten Sender — damit eine Änderung zwischen zwei
    /// Lookups derselben Seite deterministisch prüfbar ist (Rennen innerhalb der Seite, getrennt vom
    /// Wiederholungsnachweis über `setAfterScopedReadForTesting`).
    func setBetweenPageLookupsForTesting(_ hook: (@Sendable () throws -> Void)?) {
        betweenPageLookupsForTesting = hook
    }

    /// Setzt die Zähler zurück (Abfragen und Versuche).
    func resetReadCountersForTesting() {
        readQueryCount = 0
        readAttemptCount = 0
    }
}
