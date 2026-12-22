import Foundation
import SwiftData
import IPTVModels

/// **Die Lage lesen** (B-905 PR 5b, Plan §23): Fakten für Planung, Handstart und Anschluss — immer über einen frischen Kontext.
extension EPGRefreshCoordinator {
    // MARK: - Lage lesen

    /// Liest die Lage über einen frischen Kontext. Ein nicht lesbarer Zustand wirft. `tolerant` (nur die Automatik):
    /// Ein Lesefehler lässt nur das betroffene Ziel entfallen, ohne Wort (K-10, C24). Sonst — Handstart, Neuprüfung —
    /// ist jeder Lesefehler ein Fehler und kein „es gibt das Ziel nicht“ (E-7).
    func readFacts(activePlaylist: UUID?, tolerant: Bool) throws -> EPGRefreshFacts {
        let context = ModelContext(container)
        let lookup = dependencies.cache.orderLookup
        let state = try EPGOrderState.read(in: context, lookup: lookup)
        func metaRow(_ id: UUID) throws -> CachedSourceMeta? {
            try SourceMetaSelection.selectMetaRow(for: .programme, sourceID: id, in: context)
        }
        var provider: EPGRefreshFacts.Provider?
        if let active = activePlaylist, state.playlistIDs.contains(active) {
            do {
                let facts = try state.facts(playlist: active, in: context, lookup: lookup)
                let row = try metaRow(active)
                provider = EPGRefreshFacts.Provider(
                    playlist: active, importWrite: EPGStorePolicy.importWrite(facts),
                    intervalHours: state.settings.providerIntervalByPlaylist[active],
                    lastRefreshAt: row?.lastProgrammeRefreshAt, lastAttemptAt: row?.lastProgrammeAttemptAt
                )
            } catch {
                if !tolerant { throw error }
            }
        }
        var externals: [EPGRefreshFacts.External] = []
        for entry in state.settings.effectiveEntries {
            let row: CachedSourceMeta?
            do {
                row = try metaRow(entry.entryID)
            } catch {
                if !tolerant { throw error }
                continue
            }
            externals.append(EPGRefreshFacts.External(
                entryID: entry.entryID, intervalHours: entry.intervalHours,
                lastRefreshAt: row?.lastProgrammeRefreshAt, lastAttemptAt: row?.lastProgrammeAttemptAt,
                hasOwnMarker: row.map(EPGStoreMarker.init(row:))?.generation != nil,
                address: Self.addressAvailability(of: entry, addresses: lookup.addresses),
                replacesActivePlaylist: activePlaylist != nil && entry.legacyPlaylistSourceID == activePlaylist
            ))
        }
        return EPGRefreshFacts(provider: provider, externals: externals)
    }

    /// Ob die Adresse einer Quelle lokal vorliegt; ein Lesefehler heißt `unreadable`, nie `missing`.
    static func addressAvailability(
        of entry: EPGSettings.Entry, addresses: (any EPGAddressStoring)?
    ) -> EPGAddressAvailability {
        guard let addresses else { return .unreadable }
        guard let local = try? Set(addresses.versions(entryID: entry.entryID)) else { return .unreadable }
        return entry.resolvableAddressVersion(localVersions: local) == nil ? .missing : .local
    }

    /// Dasselbe für eine Quelle, die erst aus ihren Zeilen gelesen wird (unter dem Tor der Zulassung).
    static func addressAvailability(
        of entryID: UUID, in context: ModelContext, addresses: (any EPGAddressStoring)?
    ) -> EPGAddressAvailability {
        guard let rows = try? context.fetch(
            FetchDescriptor<EPGSourceChange>(predicate: #Predicate { $0.entryID == entryID })
        ).map(EPGChangeRow.init) else { return .unreadable }
        guard let entry = EPGSettings.fold(rows).entry(entryID) else { return .missing }
        return addressAvailability(of: entry, addresses: addresses)
    }

    /// Gibt es das Ziel als wirksames Ziel (für den Handstart, K-08)? Wirft, wenn sich die Lage nicht lesen lässt.
    func isEffective(_ target: EPGRefreshTarget) throws -> Bool {
        switch target {
        case .external(let entryID):
            return try readFacts(activePlaylist: nil, tolerant: false).externals.contains { $0.entryID == entryID }
        case .provider(let playlist):
            return try readFacts(activePlaylist: playlist, tolerant: false).provider != nil
        }
    }

    /// Die geltende Adressfassung eines Ziels (A-3); ein nicht lesbarer Zustand ist `unreadable`, nie „keine Fassung“.
    func currentVersion(of target: EPGRefreshTarget) -> EPGCurrentVersion {
        guard case .external(let entryID) = target else { return .notVersioned }
        let context = ModelContext(container)
        guard let state = try? EPGOrderState.read(in: context, lookup: dependencies.cache.orderLookup) else { return .unreadable }
        return .readable(state.settings.entry(entryID)?.addressVersionID)
    }

    /// Gibt es das Ziel überhaupt noch (nicht gelöscht)? Davon hängt ab, ob sein Statuseintrag bleibt (K-20).
    func targetExists(_ target: EPGRefreshTarget) -> Bool {
        let context = ModelContext(container)
        guard let state = try? EPGOrderState.read(in: context, lookup: dependencies.cache.orderLookup) else { return true }
        switch target {
        case .external(let entryID):
            guard let entry = state.settings.entry(entryID) else { return false }
            return !entry.isDeleted
        case .provider(let playlist):
            return state.playlistIDs.contains(playlist)
        }
    }
}
