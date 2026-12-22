import Foundation
import SwiftData
import IPTVModels

/// **Die Hülle der Favoriten-Liste mit einem Eintrag je Titel** (B-908 P6-3a, Plan §30.b C; seit G1b eine dünne Hülle über
/// `titleFavoriteGroup`, Plan §30.r.2.2 Regel 11). Die Lesung selbst — Wächter, **eine** Klammer je Art, beide Serienformen darin,
/// Gruppenfehler bei entfernten Fassungen — steht in `ChannelCacheRepository+TitleFavoriteGroup.swift`. Hier bleiben die öffentliche
/// Signatur, die Favoriten-Zeilen als Werte und die Prüfnähte.
///
/// **Eine Faltung, ein Eintrag je Titel:** Stream- und Verzeichnisform werden **gemeinsam** gefaltet. Gleiche Identität
/// ergibt einen Eintrag (Vertreter: früheste `addedAt`), die Reihenfolge ist durchgehend „zuletzt favorisiert zuerst“. Die
/// Mitglieder eines solchen Eintrags liegen in **zwei Decks** (Stream-Deck und Verzeichnis-Deck, getrennte Löschmengen).
///
/// **Eine Lesung ohne Marke ist nie gebündelt** (`TitleFavoriteListing.Reading`).
extension ChannelCacheRepository {
    /// `includeGone` ersetzt hier das Schreib-Tor der Betriebsart (`TitleStarMode`), bis die Flächen die Gruppenlesung direkt rufen.
    public func favoriteTitleListing(
        kind: ChannelKind, sourceID: UUID, locks: ContentLockSnapshot, mode: TitleListMode, includeGone: Bool = false
    ) async throws -> TitleFavoriteListing.Reading {
        try await favoriteTitleListing(
            kind: kind, sourceID: sourceID, locks: locks, mode: mode, includeGone: includeGone, seams: FavoriteListingSeams()
        )
    }

    /// Die Prüfnähte der Lesung (nur Tests): eine einspritzbare Marker-Lesung der Klammer (s. `ChannelFetch.readConsistently`), ein
    /// einspritzbarer Lesefehler für die Kanal-Zeilen ohne Sperre und ein kleineres Budget für den Gone-Teil.
    struct FavoriteListingSeams {
        var generationReader: ChannelFetch.GenerationReader?
        var fetch: (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])?
        #if DEBUG
        /// Läuft unmittelbar nach der Erfassung der Favoriten-Tabelle (vor jeder Klammer): Ein Test ändert dort die Tabelle oder bricht ab.
        var afterCapture: (@Sendable () -> Void)?
        /// Ein kleineres Budget (`TitleGoneBudget.capacity`) für den Gone-Teil, damit „Budget überschritten“ ohne riesigen Bestand prüfbar ist.
        var goneBudgetCapacity: Int?
        #endif
    }

    /// Mit Prüfnähten (`FavoriteListingSeams`).
    func favoriteTitleListing(
        kind: ChannelKind, sourceID: UUID, locks: ContentLockSnapshot, mode: TitleListMode, includeGone: Bool = false,
        seams: FavoriteListingSeams
    ) async throws -> TitleFavoriteListing.Reading {
        let star = TitleStarMode(mode: mode, writeGate: TitleGroupingReleaseGate.snapshot, titleWideOverride: includeGone)
        let request = TitleFavoriteGroupRequest(
            sourceID: sourceID, kind: kind, locks: locks, star: star, demand: .cards(limit: nil)
        )
        return try await titleFavoriteGroup(request, seams: seams).listing
    }

    // MARK: - Die Zeilen

    /// Eine Favoriten-Zeile samt der Form, die über die Mitgliedschaft in einem Verzeichnis-Deck entscheidet.
    struct FavoriteListingRow {
        let row: TitleFavoriteListing.Row
        /// Kanonische Verzeichnisform (Serienschlüssel gefüllt, Stream-Kennung leer). Eine Mischzeile ist nie Mitglied.
        let isDirectoryForm: Bool
        /// Die Quelle der Zeile und ihre rohe Stream-Kennung (leer bei der Verzeichnisform): daraus leiten die Leser ihre Schlüssel ab.
        let sourceID: UUID
        let streamID: String
    }

    /// **Die Schlüssel beider Formen aus derselben Erfassung** (B-908 G1b, Plan §30.r.2.2 Regel 2): geordnet („zuletzt favorisiert zuerst“,
    /// wie die Zeilen) und je Identität einmal, mit den Regeln der Basisleser (`orderedFavoriteKeys`: jede Zeile der Quelle, auch Alt- und
    /// Mischzeilen mit ihrer rohen Stream-Kennung; `orderedFavoriteSeriesKeys`: jede Zeile mit Serienschlüssel, Leergruppe gefaltet). Die
    /// Favoriten-Tabelle wird dafür nicht noch einmal gelesen.
    static func favoriteKeys(
        of rows: [FavoriteListingRow], kind: ChannelKind
    ) -> (streams: [FavoriteLookupKey], series: [FavoriteSeriesKey]) {
        var seenStreams = Set<FavoriteLookupKey>()
        var seenSeries = Set<FavoriteSeriesKey>()
        var streams: [FavoriteLookupKey] = []
        var series: [FavoriteSeriesKey] = []
        for entry in rows {
            let stream = FavoriteLookupKey(streamID: entry.streamID, sourceID: entry.sourceID)
            if seenStreams.insert(stream).inserted { streams.append(stream) }
            guard kind == .series, case .series(let seriesKey, let group) = entry.row.anchor else { continue }
            let key = FavoriteSeriesKey(sourceID: entry.sourceID, groupTitle: group, seriesKey: seriesKey)
            if seenSeries.insert(key).inserted { series.append(key) }
        }
        return (streams, series)
    }

    /// Alle Favoriten-Zeilen der Art in der Quelle, „zuletzt favorisiert zuerst“. Die Tabelle ist klein; gedeckelt wird bei
    /// den zeigbaren Zeilen (`favoriteLookupCap`), nicht hier.
    func favoriteListingRows(kind: ChannelKind, sourceID: UUID) throws -> [FavoriteListingRow] {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate<FavoriteChannel> { $0.kindRawValue == kindRaw },
            sortBy: [SortDescriptor(\FavoriteChannel.addedAt, order: .reverse)]
        )
        descriptor.includePendingChanges = false
        return try modelContext.fetch(descriptor).compactMap { favorite -> FavoriteListingRow? in
            guard favorite.sourceID == sourceID else { return nil }
            let anchor: FavoriteAnchor
            let isDirectoryForm: Bool
            if let seriesKey = favorite.seriesKey {
                anchor = .series(seriesKey: seriesKey, groupTitle: FavoriteRepository.foldedSeriesGroup(favorite.seriesGroupTitle))
                isDirectoryForm = !seriesKey.isEmpty && favorite.channelStreamID.isEmpty
            } else {
                anchor = .stream(favorite.channelStreamID)
                isDirectoryForm = false
            }
            return FavoriteListingRow(
                row: TitleFavoriteListing.Row(
                    id: favorite.id, anchor: anchor, storedTitleKey: favorite.titleKey, addedAt: favorite.addedAt
                ),
                isDirectoryForm: isDirectoryForm, sourceID: sourceID, streamID: favorite.channelStreamID
            )
        }
    }

    // MARK: - Zusammenbau

    /// Was der Zusammenbau braucht, ohne Abruf: die Zeilen und **welche** Streams und Verzeichnis-Refs gezeigt werden (Werte, keine Karten).
    struct FavoriteListingInput {
        let sourceID: UUID
        let rows: [FavoriteListingRow]
        let shownStreams: Set<String>
        let shownDirectories: Set<SeriesDirectoryRef>

        init(sourceID: UUID, rows: [FavoriteListingRow], shownStreams: Set<String>, shownDirectories: Set<SeriesDirectoryRef>) {
            self.sourceID = sourceID
            self.rows = rows
            self.shownStreams = shownStreams
            self.shownDirectories = shownDirectories
        }

        /// Aus den Karten der Basisleser (ungebündelter Weg).
        init(sourceID: UUID, rows: [FavoriteListingRow], channels: [CachedChannelSnapshot], series: [CachedSeriesSnapshot]) {
            self.init(
                sourceID: sourceID, rows: rows, shownStreams: Set(channels.map(\.streamID)),
                shownDirectories: Set(series.compactMap { SeriesDirectoryRef($0) })
            )
        }

        /// Die Zeilen, die die Basisleser zeigen, in der Reihenfolge der Tabelle („zuletzt favorisiert zuerst“), über
        /// **beide** Formen. Ein Verzeichnis-Anker gilt über `SeriesDirectoryRef`, der die Gruppe selbst faltet.
        var shownRows: [TitleFavoriteListing.Row] {
            rows.map(\.row).filter { row in
                switch row.anchor {
                case .stream(let id):
                    shownStreams.contains(id)
                case .series(let key, let group):
                    shownDirectories.contains(SeriesDirectoryRef(sourceID: sourceID, groupTitle: group, seriesKey: key))
                }
            }
        }
    }
}
