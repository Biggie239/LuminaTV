import Foundation
import IPTVModels

/// **Was der Leser über einen Bestand weiß** (B-905): sein Marker und die Herkunft seiner sichtbaren
/// Daten — beides von der Meta-Zeile, die `SourceMetaSelection` für den Programmführer wählt (B-939).
struct EPGStoreMarker: Sendable, Equatable {
    /// Die sichtbare Generation; `nil` = der Bestand hat noch nie umgeschwenkt.
    let generation: UUID?
    /// Die sichtbaren Daten stammen von einer eigenen Adresse (`epgOriginRaw == custom`).
    let originIsCustom: Bool

    init(generation: UUID?, originIsCustom: Bool) {
        self.generation = generation
        self.originIsCustom = originIsCustom
    }

    init(row: CachedSourceMeta) {
        self.init(
            generation: row.activeProgrammeGeneration,
            originIsCustom: row.epgOriginRaw == M3UEPGAddressResolution.Origin.custom.storageRaw
        )
    }
}

extension EPGStorePolicy {
    /// **Die Werte der Tabelle für Playlist P** — die eine Stelle, an der sie aus Zustand und Markern
    /// entstehen. Die Auftragsprüfung (`EPGOrderState`) und die Lesereihenfolge (`EPGReadScope`) nutzen
    /// beide diese Funktion; zwei Fassungen könnten sonst für denselben Bestand Verschiedenes
    /// entscheiden.
    ///
    /// E ist die übernommene Quelle zu P. Bis die abgeleitete Kennung der Übernahme steht (PR 4), kann
    /// es theoretisch mehrere geben; dann zählt eine lebende vor einer gelöschten, sonst die erste der
    /// festen Reihenfolge von `fold`.
    static func facts(
        playlist: UUID, settings: EPGSettings, marker: (UUID) throws -> EPGStoreMarker?
    ) rethrows -> Facts {
        let provider: ProviderSwitch
        switch settings.providerEnabledByPlaylist[playlist] {
        case .some(true): provider = .explicitOn
        case .some(false): provider = .explicitOff
        case .none: provider = .unset
        }
        let own = try marker(playlist)
        return Facts(
            provider: provider,
            adoption: try adoption(of: playlist, settings: settings, marker: marker),
            // Nur für den Stellvertreter-Ausschluss: Hat der Leser einen Marker, wird nicht geräumt.
            ownStoreHasMarker: own?.generation != nil,
            ownDataIsCustom: own?.originIsCustom ?? false
        )
    }

    private static func adoption(
        of playlist: UUID, settings: EPGSettings, marker: (UUID) throws -> EPGStoreMarker?
    ) rethrows -> Adoption {
        let candidates = settings.entries.filter { $0.legacyPlaylistSourceID == playlist }
        guard let entry = candidates.first(where: { !$0.isDeleted }) ?? candidates.first else { return .notAdopted }
        if entry.isDeleted { return .deleted }
        guard entry.isEnabled else { return .disabled }
        // „Ersatz sichtbar" nur, wenn der Leser den Marker von E nimmt (dieselbe Auswahl wie er,
        // B-939) — sonst Bestandsschutz für P und kein R2.
        let hasMarker = try marker(entry.entryID)?.generation != nil
        return .enabled(effective: entry.isEffective, hasOwnMarker: hasMarker)
    }
}

/// Die Lage, aus der die Lesereihenfolge der aktiven Playlist gebildet wird — nur Werte.
struct EPGReadScopeInput: Sendable, Equatable {
    /// Die aktive Playlist A.
    var activePlaylist: UUID
    /// `EPGSourcesReleaseGate.isOfferedInThisBuild` — Tests schalten ihn ausdrücklich.
    var gateIsOpen: Bool
    /// Der Zustand der Quellen-Liste (`EPGSettings.fold` über alle Zeilen, Anbieter-Zeilen nur für
    /// lebende Playlists).
    var settings: EPGSettings
    /// Marker und Herkunft je Bestand; fehlt ein Eintrag, hat der Bestand keine Meta-Zeile.
    var markers: [UUID: EPGStoreMarker]
    /// **Playlists mit Marker-Altfeld:** `Source.epgOverrideSetAt` ist gesetzt — die synchronisierte
    /// Einstellung „eigene XMLTV-Adresse" (Plan §4.1, erste Frage). Unabhängig von der Übernahme.
    var legacyFieldPlaylists: Set<UUID>
}

/// **Die Lesereihenfolge der aktiven Playlist A** (B-905, Plan §4.2) — rein, nur Werttypen.
///
/// 1. **Eigener Bestand von A**, wenn die Tabelle in §4.4 „lesen" sagt (`EPGStorePolicy.reads`). Immer
///    an erster Stelle, immer über den unveränderten heutigen Pfad samt generationslosen Zeilen und
///    Altpool (`.ownLegacy`).
/// 2. **Jede wirksame Quelle in Listenreihenfolge:** mit eigenem Marker ihr Bestand; sonst als
///    **Stellvertreter** der eigene Bestand ihrer Herkunfts-Playlist, wenn dieser einen Marker und die
///    Herkunft `custom` hat; sonst nichts.
/// 3. **Nicht übernommene Marker-Altfelder anderer Playlists** am Ende: deren eigener Bestand, wenn er
///    einen Marker und die Herkunft `custom` hat. Die Einstellung kommt aus `epgOverrideSetAt`, nie aus
///    der Herkunft der Daten (C16); eine Adresse nur auf einem Apple TV hat keinen solchen Marker und
///    bleibt an ihre Playlist gebunden (C17). Reihenfolge: Kennung (`epgUUIDPrecedes`), damit sie auf
///    jedem Gerät dieselbe ist.
/// 4. **Zusätzliche Bestände (2 und 3) werden streng gelesen** (`.strict`): nur mit Marker, nur genau
///    diese Kennung und Generation, nie der Altpool.
/// 5. Jeder Bestand höchstens einmal. Höchstens fünf zusätzliche Bestände; der eigene zählt nicht mit.
/// 6. **Freigabeschalter aus:** nur der eigene Bestand von A mit dem heutigen Pfad, gleich was sonst
///    vorliegt (C23).
enum EPGReadScope {
    /// Höchstens so viele zusätzliche Bestände (Regel 2 und 3 zusammen).
    static let maxAdditionalStores = EPGSettings.maxEffectiveSources

    static func resolve(_ input: EPGReadScopeInput) -> EPGReadVersion {
        let playlist = input.activePlaylist
        let own = EPGReadStore(
            storeID: playlist, access: .ownLegacy(generation: input.markers[playlist]?.generation)
        )
        guard input.gateIsOpen else { return EPGReadVersion(stores: [own]) }

        var builder = Builder()
        let facts = EPGStorePolicy.facts(playlist: playlist, settings: input.settings) { input.markers[$0] }
        if EPGStorePolicy.reads(facts) { builder.appendOwn(own) }

        // Regel 2: wirksame Quellen in Listenreihenfolge (`effectiveEntries` ist bereits geordnet und
        // enthält höchstens fünf).
        for entry in input.settings.effectiveEntries {
            if let generation = input.markers[entry.entryID]?.generation {
                builder.appendStrict(entry.entryID, generation: generation)
                continue
            }
            guard let origin = entry.legacyPlaylistSourceID, let marker = input.markers[origin],
                  let generation = marker.generation, marker.originIsCustom
            else { continue }
            builder.appendStrict(origin, generation: generation)
        }

        // Regel 3: nicht übernommene Marker-Altfelder anderer Playlists.
        let legacyFields = input.legacyFieldPlaylists
            .filter { $0 != playlist && !input.settings.adoptedPlaylistIDs.contains($0) }
            .sorted(by: epgUUIDPrecedes)
        for other in legacyFields {
            guard let marker = input.markers[other], let generation = marker.generation, marker.originIsCustom
            else { continue }
            builder.appendStrict(other, generation: generation)
        }
        return EPGReadVersion(stores: builder.stores)
    }

    /// Sammelt die Bestände unter Regel 5: jeder höchstens einmal, höchstens fünf zusätzliche.
    private struct Builder {
        private(set) var stores: [EPGReadStore] = []
        private var seen = Set<UUID>()
        private var additional = 0

        mutating func appendOwn(_ store: EPGReadStore) {
            guard seen.insert(store.storeID).inserted else { return }
            stores.append(store)
        }

        mutating func appendStrict(_ storeID: UUID, generation: UUID) {
            guard additional < EPGReadScope.maxAdditionalStores, !seen.contains(storeID) else { return }
            seen.insert(storeID)
            additional += 1
            stores.append(EPGReadStore(storeID: storeID, access: .strict(generation: generation)))
        }
    }
}
