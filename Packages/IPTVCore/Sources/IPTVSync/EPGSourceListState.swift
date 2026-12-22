import Foundation
import IPTVModels

/// **Rohfakten über die Adressen dieses Geräts** (B-905 PR 6a, Plan §24.2 U2, §24.15 A-7).
///
/// Der Schnappschuss nennt nur, **welche Fassungen lokal liegen** und **ob das Altfeld einer Playlist eine
/// gültige Adresse trägt** — nie die Adresse selbst. Das Urteil „lokal / fehlt / unbekannt“ fällt erst
/// `EPGSourceListState.build` mit der **aktuellen** Zeile; ein Schnappschuss kann also nie eine Fassung als
/// geltend behaupten, die inzwischen abgelöst wurde.
public struct EPGSourceAddressSnapshot: Sendable, Equatable {
    /// Der Altfeld-Befund einer Playlist, **gebunden an die Zugangsdatenreferenz, die gelesen wurde** (A-7):
    /// Trägt dieselbe Zeile später eine andere Referenz, gilt der Befund nicht mehr (→ „unbekannt“).
    public struct LegacyFinding: Sendable, Equatable {
        public let credentialRef: UUID?
        public let isPresent: Bool

        public init(credentialRef: UUID?, isPresent: Bool) {
            self.credentialRef = credentialRef
            self.isPresent = isPresent
        }
    }

    /// Je lebender Quelle die Fassungen, die auf diesem Gerät liegen. Fehlt der Eintrag, wurde die Quelle nicht gelesen.
    public var localVersions: [UUID: Set<UUID>]
    /// Quellen, deren Fassungen sich nicht lesen ließen: Das ist nie „fehlt“.
    public var unreadableEntries: Set<UUID>
    /// Je Playlist mit nicht übernommenem Marker-Altfeld der Befund. Fehlt der Eintrag (Schlüsselbund nicht lesbar),
    /// ist die Adresse „unbekannt“.
    public var legacy: [UUID: LegacyFinding]

    public init(
        localVersions: [UUID: Set<UUID>] = [:], unreadableEntries: Set<UUID> = [], legacy: [UUID: LegacyFinding] = [:]
    ) {
        self.localVersions = localVersions
        self.unreadableEntries = unreadableEntries
        self.legacy = legacy
    }
}

/// Ob die Adresse einer Quelle auf diesem Gerät liegt. `unknown`: nicht gelesen oder nicht lesbar — nie „fehlt“.
public enum EPGSourceAddressState: Sendable, Equatable {
    case local, missing, unknown
}

/// Ein Hinweis unter dem Titel einer Anbieter-Zeile (Plan §24.3, U-12) — abgeleitet aus derselben Tabelle
/// (`EPGStorePolicy`), nach der auch der Import und der Leser entscheiden.
public enum EPGSourceRowNote: Sendable, Equatable {
    /// „Zeigt den bisherigen Stand, bis „…“ geladen ist“: Der Anbieter-Schalter steht auf der Vorgabe, die
    /// übernommene Quelle ist wirksam, hat aber noch keinen eigenen Bestand (Bestandsschutz).
    case keepsPreviousState(replacement: String)
    /// „Wartet, bis „…“ geladen ist“: Der Anbieter ist ausdrücklich an, dient aber als Stellvertreter, und die
    /// Adresse der Quelle liegt hier — sein Import schreibt nichts, bis die Quelle geladen ist.
    case waitsForReplacement(replacement: String)

    static func derive(facts: EPGStorePolicy.Facts, replacement: String) -> EPGSourceRowNote? {
        if EPGStorePolicy.holdsForReplacement(facts) { return .waitsForReplacement(replacement: replacement) }
        if facts.provider == .unset, case .enabled(effective: true, hasOwnMarker: false) = facts.adoption {
            return .keepsPreviousState(replacement: replacement)
        }
        return nil
    }
}

/// **Eine Zeile der Liste „TV-Programm“** — nur Werte, ohne Darstellung.
public struct EPGSourceRow: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable, Hashable {
        /// Das Programm, das der Anbieter einer Playlist mitliefert (Titel = Name der Playlist).
        case provider
        /// Eine Quelle der Liste (selbst angelegt oder übernommen).
        case own
        /// Ein nicht übernommenes Marker-Altfeld einer M3U-Playlist („XMLTV-Adresse von …“).
        case legacy
    }

    /// Anbieter-Zeile: Kennung der Playlist · eigene Quelle: ihre `entryID` · Altfeld: die abgeleitete Kennung der
    /// Übernahme (`EPGLegacyAdoption.entryID(forPlaylist:)`), die nach der Übernahme gleich bleibt.
    public let id: UUID
    public let kind: Kind
    /// Anbieter und Altfeld: die Playlist; eigene Quelle: ihre Herkunfts-Playlist, falls übernommen.
    public let playlistID: UUID?
    /// Playlist-Name (Anbieter, Altfeld) oder gespeicherter Name der Quelle (kann leer sein).
    public let name: String
    /// Eigene Quelle: Platz in der Liste (ab 1) für den Vorgabenamen „Eigene Quelle n“; sonst 0.
    public let position: Int
    public let isOn: Bool
    /// Eigene Quelle: unter den ersten fünf eingeschalteten. Anbieter und Altfeld zählen immer als wirksam.
    public let isEffective: Bool
    public let address: EPGSourceAddressState
    public let note: EPGSourceRowNote?
    /// Das Ziel des Statusbretts; `nil`, wenn die Quelle nicht wirksam ist (kein Abruf möglich).
    public let target: EPGRefreshTarget?
    public let lastRefreshAt: Date?
    /// Das gespeicherte Intervall in Stunden (0 = „Nur von Hand“); `nil`: nie gesetzt, es gilt die Vorgabe (12 Stunden).
    /// Altfeld-Zeilen tragen keins (B-905 PR 6c, F-15).
    public internal(set) var intervalHours: Int?
    /// Nur eigene Quellen: das gespeicherte Statuswort des letzten Abrufs. Anbieter-Fehler gibt es nur aus dem Brett
    /// dieser Sitzung (N-3).
    public let storedFailure: EPGProgrammeFailureWord?
}

/// **Der Zustand der Liste „TV-Programm“ als reine Funktion** der beobachteten Zeilen und des Adress-Schnappschusses
/// (B-905 PR 6a, Plan §24.2 U1/U2). Kein Speicherzugriff, keine Uhr, keine Adresse.
public struct EPGSourceListState: Sendable, Equatable {
    /// Alle lebenden Playlists in Anzeigereihenfolge (`createdAt`).
    public let providerRows: [EPGSourceRow]
    /// Eigene Quellen in der Ordnung von `EPGSettings.fold`, danach die nicht übernommenen Marker-Altfelder.
    public let ownRows: [EPGSourceRow]

    /// Die Kurzwert-Zahl der Übersicht: eingeschaltete, wirksame Zeilen des Abschnitts „Eigene Quellen“.
    public var effectiveOwnCount: Int { ownRows.filter { $0.isOn && $0.isEffective }.count }

    /// Alle Zeilenkennungen in Anzeigereihenfolge: der Auslöser für eine neue Adresslesung.
    public var rowIDs: [UUID] { providerRows.map(\.id) + ownRows.map(\.id) }

    /// Kennung **und Art** jeder Zeile unter „Eigene Quellen“ in Anzeigereihenfolge. Eine Übernahme ändert die Kennung
    /// nie (`EPGLegacyAdoption.entryID`), nur die Art (Altfeld → eigene Quelle): `rowIDs` allein sähe sie nicht.
    /// Ende der vorläufigen Reihenfolge (A-5).
    public var ownRowSignature: [OwnRowSignature] { ownRows.map { OwnRowSignature(id: $0.id, kind: $0.kind) } }

    public struct OwnRowSignature: Sendable, Hashable {
        public let id: UUID
        public let kind: EPGSourceRow.Kind
    }

    /// - Parameters:
    ///   - sources: alle Playlist-Zeilen (auch Duplikate derselben Kennung; maßgeblich ist eine Zeile je Kennung).
    ///   - changes: **alle** Änderungszeilen (kein Deckel, Plan §3.2 Punkt 10).
    ///   - metas: alle Meta-Zeilen; je Bestand gilt die Zeile, die der Programm-Leser wählt (B-939).
    ///   - addresses: der zuletzt angenommene Schnappschuss; `nil`, solange keiner gelesen wurde (alles „unbekannt“).
    public static func build(
        sources: [Source], changes: [EPGSourceChange], metas: [CachedSourceMeta], addresses: EPGSourceAddressSnapshot?
    ) -> EPGSourceListState {
        Builder(sources: sources, changes: changes, metas: metas, addresses: addresses).build()
    }

    /// Die Rechnung hinter `build`: einmal je Aufruf, rein aus den übergebenen Werten.
    private struct Builder {
        let playlists: [Source]
        let settings: EPGSettings
        let metasBySource: [UUID: [CachedSourceMeta]]
        let addresses: EPGSourceAddressSnapshot?

        init(sources: [Source], changes: [EPGSourceChange], metas: [CachedSourceMeta], addresses: EPGSourceAddressSnapshot?) {
            let grouped = Dictionary(grouping: sources, by: \.id)
            playlists = grouped.values.compactMap { SourceRepository.authoritativeRow(in: $0) }.sorted {
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return epgUUIDPrecedes($0.id, $1.id)
            }
            settings = EPGSettings.fold(changes.map { EPGChangeRow($0) }, livePlaylistIDs: Set(grouped.keys))
            metasBySource = Dictionary(grouping: metas, by: \.sourceID)
            self.addresses = addresses
        }

        func build() -> EPGSourceListState {
            let legacyPlaylists = playlists.filter { isUnadoptedLegacyField($0) }
                .sorted { epgUUIDPrecedes($0.id, $1.id) }
            let own = settings.liveEntries.enumerated().map { ownRow($1, position: $0 + 1) }
            return EPGSourceListState(
                providerRows: playlists.map(providerRow),
                ownRows: own + legacyPlaylists.map(legacyRow)
            )
        }

        // MARK: Zeilen

        private func providerRow(_ playlist: Source) -> EPGSourceRow {
            let id = playlist.id
            let adopted = settings.entries.first { !$0.isDeleted && $0.legacyPlaylistSourceID == id }
            var facts = EPGStorePolicy.facts(playlist: id, settings: settings) { marker(of: $0) }
            // Wie der Import (`EPGOrderState.facts`): die Adresse der Quelle zählt nur beim ausdrücklich eingeschalteten
            // Anbieter, der als Stellvertreter dient.
            if facts.provider == .explicitOn, EPGStorePolicy.servesAsProxy(facts), let adopted {
                facts.replacementAddressIsLocal = ownAddressState(adopted) == .local
            }
            let isOn: Bool
            if let explicit = settings.providerEnabledByPlaylist[id] {
                isOn = explicit
            } else if isUnadoptedLegacyField(playlist) {
                // §5.1: Mit einer eigenen Adresse im Altfeld ist der Anbieter-Schalter ohne ausdrückliche Wahl aus;
                // `EPGSettings` kennt das Altfeld nicht und liefert hier „an“ (B-5).
                isOn = false
            } else {
                isOn = EPGStorePolicy.providerIsEffectivelyOn(facts)
            }
            return EPGSourceRow(
                id: id, kind: .provider, playlistID: id, name: playlist.displayName, position: 0, isOn: isOn,
                isEffective: true, address: .local,
                note: adopted.flatMap { EPGSourceRowNote.derive(facts: facts, replacement: $0.name.isEmpty ? playlist.displayName : $0.name) },
                target: .provider(playlist: id), lastRefreshAt: lastRefresh(of: id),
                intervalHours: settings.providerIntervalByPlaylist[id], storedFailure: nil
            )
        }

        private func ownRow(_ entry: EPGSettings.Entry, position: Int) -> EPGSourceRow {
            EPGSourceRow(
                id: entry.entryID, kind: .own, playlistID: entry.legacyPlaylistSourceID, name: entry.name,
                position: position, isOn: entry.isEnabled, isEffective: entry.isEffective,
                address: ownAddressState(entry), note: nil,
                target: entry.isEffective ? .external(entryID: entry.entryID) : nil,
                lastRefreshAt: lastRefresh(of: entry.entryID), intervalHours: entry.intervalHours,
                storedFailure: meta(of: entry.entryID)?.programmeFailureWord
            )
        }

        private func legacyRow(_ playlist: Source) -> EPGSourceRow {
            EPGSourceRow(
                id: EPGLegacyAdoption.entryID(forPlaylist: playlist.id), kind: .legacy, playlistID: playlist.id,
                name: playlist.displayName, position: 0, isOn: true, isEffective: true,
                address: legacyAddressState(playlist), note: nil, target: .provider(playlist: playlist.id),
                lastRefreshAt: lastRefresh(of: playlist.id), intervalHours: nil, storedFailure: nil
            )
        }

        // MARK: Urteile mit der aktuellen Zeile

        /// Das Urteil fällt hier, mit der geltenden Zeile — nie im Schnappschuss (U-05).
        private func ownAddressState(_ entry: EPGSettings.Entry) -> EPGSourceAddressState {
            guard let addresses, !addresses.unreadableEntries.contains(entry.entryID),
                  let local = addresses.localVersions[entry.entryID] else { return .unknown }
            return entry.resolvableAddressVersion(localVersions: local) == nil ? .missing : .local
        }

        /// Der Befund gilt nur zur gelesenen Referenz (A-7): eine andere Referenz derselben Playlist heißt „unbekannt“.
        private func legacyAddressState(_ playlist: Source) -> EPGSourceAddressState {
            guard let finding = addresses?.legacy[playlist.id], finding.credentialRef == playlist.credentialRef else {
                return .unknown
            }
            return finding.isPresent ? .local : .missing
        }

        /// Marker-Altfeld einer M3U-Playlist (`epgOverrideSetAt` der maßgeblichen Zeile), nicht übernommen.
        private func isUnadoptedLegacyField(_ playlist: Source) -> Bool {
            playlist.kind == .m3uURL && playlist.epgOverrideSetAt != nil
                && !settings.adoptedPlaylistIDs.contains(playlist.id)
        }

        // MARK: Meta

        /// Die Zeile, die der Programm-Leser wählt (B-939) — dieselbe Wahl wie Import und Lesereihenfolge.
        private func meta(of storeID: UUID) -> CachedSourceMeta? {
            metasBySource[storeID].flatMap { SourceMetaSelection.selectMetaRow(for: .programme, among: $0) }
        }

        private func marker(of storeID: UUID) -> EPGStoreMarker? { meta(of: storeID).map(EPGStoreMarker.init(row:)) }

        private func lastRefresh(of storeID: UUID) -> Date? { meta(of: storeID)?.lastProgrammeRefreshAt }
    }
}
