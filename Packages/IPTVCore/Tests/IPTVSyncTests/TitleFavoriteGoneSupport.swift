#if DEBUG
import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Die Bühne der entfernten Fassung (B-908 P6-7a): die `FavoriteBed` der drei Ankerformen, bei der M3U-Serie samt Stempel der
/// Verzeichnis-Ableitung (ohne ihn gilt die Heilung als offen, F-9). Anker „90“ und folgende haben keine Katalogzeile.
/// **Alle Titel und Kennungen sind erfunden.**
struct GoneRig: Sendable {
    let bed: FavoriteBed
    let form: TitleForm

    /// Dieselbe Bühne um ein vorhandenes Beet (Bestandstests, die die entfernte Fassung mitlesen).
    init(wrapping bed: FavoriteBed, form: TitleForm) {
        self.bed = bed
        self.form = form
    }

    init(_ form: TitleForm, versions: [String] = ["11", "12"], lock: ContentLockSnapshot = .off, source: UUID = UUID()) throws {
        self.form = form
        bed = try FavoriteBed(source: source, versions: versions, lock: lock, form: form)
        if form == .directory { try stampDerivation(SeriesGrouping.derivationVersion) }
    }

    /// Der Stempel der Verzeichnis-Ableitung (`nil` räumt ihn).
    func stampDerivation(_ version: Int?) throws {
        let context = ModelContext(bed.container)
        let rows = try context.fetch(FetchDescriptor<CachedSeriesDerivation>())
        rows.forEach(context.delete)
        if let version { context.insert(CachedSeriesDerivation(sourceID: bed.source, version: version)) }
        try context.save()
    }

    /// Setzt den Kennungs-Stempel der Art über einen eigenen Kontext auf 0 (wie ein Heiler im Hintergrund).
    static func invalidateStamp(form: TitleForm, container: ModelContainer) {
        if form == .directory {
            TitleListWorld.setDirectoryStamp(0, container: container)
        } else {
            TitleListWorld.setStamp(0, kind: form.kind, container: container)
        }
    }

    /// Eine Favoritenzeile auf dem Anker `id` mit der Kennung des Titels (`key`), in der Ankerform der Bühne.
    @discardableResult
    func removed(_ id: String, key: String? = "t:603") throws -> UUID { try bed.anchor(id, key: key) }

    func deck(locks: ContentLockSnapshot = .off) async throws -> TitleFavoriteDeck { try await bed.favoriteDeck(entry: "11", locks: locks) }

    /// Der Leser des Katalogs unter offenem (oder geschlossenem) Lese-Tor; `log` sammelt die Zählnaht des Lesers.
    func gone(
        _ deck: TitleFavoriteDeck, locks: ContentLockSnapshot = .off, userEnabled: Bool = true, gate: Bool = true,
        seam: ChannelCacheRepository.DeckReadProbe = .init(), log: FavoriteTestLog? = nil
    ) async throws -> TitleFavoriteGone {
        let repository = ChannelCacheRepository.make(modelContainer: bed.container)
        let probe = TitleFavoriteGoneRead.Probe(read: { log?.add("\($0)") })
        return try await TitleGroupingReadGate.$testOverride.withValue(gate) {
            try await TitleFavoriteGoneRead.Probe.$current.withValue(probe) {
                try await repository.titleFavoriteGone(deck: deck, locks: locks, userEnabled: userEnabled, probe: seam)
            }
        }
    }

    /// Der Rumpf des Lesers ohne Tore und ohne Sperrstand, in einem eigenen Kontext (für Decks, die unter Sperre gelesen sind).
    func rawRead(_ deck: TitleFavoriteDeck) throws -> TitleFavoriteGone {
        try TitleFavoriteGoneRead.read(
            deck: deck, scope: .init(sourceID: bed.source, kind: deck.kind, activeGeneration: deck.generation),
            in: ModelContext(bed.container)
        )
    }

    /// Die Anker der Menge als Fassungsnamen („90“), sortiert.
    func ids(_ gone: TitleFavoriteGone) -> [String] {
        (Array(gone.streams) + gone.directories.map { String(($0.groupTitle ?? "").dropFirst()) }).sorted()
    }

    /// Die Fassungsnamen der Mitglieder laut Regel über alle gespeicherten Zeilen.
    func members(_ deck: TitleFavoriteDeck, _ gone: TitleFavoriteGone) throws -> [String] {
        try TitleFavoriteMembership.members(rows: bed.rows(), deck: deck, gone: gone).map {
            $0.channelStreamID.isEmpty ? String(($0.seriesGroupTitle ?? "").dropFirst()) : $0.channelStreamID
        }.sorted()
    }

    /// Dasselbe Deck mit anderer Generation (eine Menge einer anderen Klammer gehört nicht dazu).
    static func retagged(_ deck: TitleFavoriteDeck, generation: UUID) -> TitleFavoriteDeck {
        switch deck {
        case .stream(let deck):
            .stream(TitleVersionDeck(entry: deck.entry, scope: deck.scope, generation: generation, versions: deck.versions))
        case .directory(let deck):
            .directory(SeriesDirectoryDeck(entry: deck.entry, titleKey: deck.titleKey, generation: generation, versions: deck.versions))
        }
    }
}
#endif
