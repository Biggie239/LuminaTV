import SwiftUI
import OSLog
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-3c (Plan §30.b C „Startseite“, §30.o): Die Favoriten der Startseite mit einer Karte je Titel. Hinter dem
// Lese-Tor und dem Nutzerschalter („Doppelte Titel zusammenfassen“) erscheinen mehrere Fassungen desselben Titels als
// **eine** Karte; ohne Betriebsart bleibt jede Zeile wörtlich der heutige Weg.

extension HomeContent {
    /// **Der Auslöser der Startseite** (O10): Betriebsart, Katalogzähler und Katalog-Generation, `nil` ohne Betriebsart. Er
    /// steht im Änderungs-Fingerabdruck (`HomeDataChangeID.titleList`), die beiden Wecker stoßen nur das Neuzeichnen an.
    var titleListTrigger: TitleListTrigger? {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        return TitleListTrigger.current(sourceID: activeSourceID, parentalControl: parentalControl, repair: .shared)
    }

    /// Die Erfassung der gefalteten Übersicht für eine Betriebsart (`nil` ohne Betriebsart), **synchron frisch** gelesen.
    func favoriteOverviewStamp(mode: TitleListMode?) -> FavoriteOverviewStamp? {
        guard let mode else { return nil }
        return FavoriteOverviewStamp(
            capture: .fresh(sourceID: activeSourceID, parentalControl: parentalControl, mode: mode, repair: .shared),
            sourceID: activeSourceID, visibleSources: visibleSourceIDs,
            favorites: favorites.map(\.fingerprint),
            hiddenGroups: hiddenGroups.map { "\($0.sourceID?.uuidString ?? "-")|\($0.kind.rawValue)|\($0.groupTitle ?? "-")" },
            visibleKindsRevision: contentSectionVisibilityRevision, seriesHealRevision: seriesHealRevision,
            writeGate: homeWriteGate
        )
    }

    /// Die Erfassung von jetzt für die Übersicht: die Betriebsart wird hier frisch gelesen (nie aus dem Reihenbau).
    var currentFavoriteOverviewStamp: FavoriteOverviewStamp? {
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        let mode = TitleListMode.current
        return favoriteOverviewStamp(mode: mode.isGrouping ? mode : nil)
    }
}

/// **Die Erfassung der gefalteten Übersicht** (Plan §30.b A, Grundsatz 3): alles, wovon die Faltung abhängt und was sich
/// ändern kann, ohne dass der Reihenbau schon neu veröffentlicht hat. Betriebsart samt Tor-Generation, Sperrzähler und
/// Katalogzähler (`TitleListCapture`), aktive Quelle, sichtbare Quellen, die Favoriten (Kennung und Datum, also auch
/// Hinzufügen und Entfernen), die Ausblendung, die sichtbaren Inhaltsbereiche und der Serien-Heilungszähler.
struct FavoriteOverviewStamp: Equatable {
    let capture: TitleListCapture
    let sourceID: UUID?
    let visibleSources: Set<UUID>
    let favorites: [FavoriteChannel.Fingerprint]
    let hiddenGroups: [String]
    let visibleKindsRevision: Int
    let seriesHealRevision: Int
    /// B-908 P6-7c-2b: Das Schreib-Tor samt Generation entscheidet, ob entfernte Fassungen zählen (Grundsatz 5).
    let writeGate: TitleGroupingReleaseGate.Snapshot
}

/// Die gefalteten Favoriten der Übersicht mit der Erfassung, unter der sie entstanden (`HomeRailData.favoriteOverview`).
struct FavoriteOverviewSnapshot {
    let entries: [HomeContent.HomeFavoriteEntry]
    let stamp: FavoriteOverviewStamp
}

/// **Die Faltung der Favoriten der Startseite**, statisch über Kontext, Werte und Hände: Die Ansicht ruft sie nur. Sie
/// läuft **synchron nach dem heutigen Join** (der Join urteilt je Zeile über das Sperr-Urteil, Abweichung 17), also faltet
/// sie nur Zeilen, die schon zeigbar sind: Eine gesperrte oder ausgeblendete Zeile verbraucht keine Kennung und
/// unterdrückt nichts. Die Identität kommt allein aus `TitleListAnchors` (`.requireListedRow`, eigene Klammer je Quelle und
/// Art); die Reihenfolge und den Vertreter bestimmt `TitleFavoriteListing.fold` (frühester Stern).
@MainActor
enum HomeFavoriteTitles {
    typealias Entry = HomeContent.HomeFavoriteEntry

    /// Ein Favorit nach dem Join: die Karte und die Zeile, die ihn gemerkt hat.
    struct Candidate {
        let entry: Entry
        let favoriteID: UUID
        let addedAt: Date
        let storedTitleKey: String?
        /// Kanonische Verzeichnisform eines M3U-Serienfavoriten (Serienschlüssel gefüllt, Stream-Kennung leer).
        let isDirectoryForm: Bool
    }

    /// Die Abrufe der Faltung. Produktiv die Ankerfunktionen, in Tests gezählt oder ersetzt.
    struct Hands {
        var channels: @MainActor ([TitleListAnchors.Row], UUID, ChannelKind) throws -> TitleListAnchors.Reading
        var directories: @MainActor ([SeriesDirectoryRef], UUID) throws -> TitleListAnchors.DirectoryReading
        /// Die Katalogzeilen der Ansicht für die Vertreter „nur entfernt“: **ein** gebündelter Nachschlag je Faltung, nie ein Zustand.
        var cards: @MainActor ([ChannelLookupKey]) -> [ChannelLookupKey: CachedChannel] = { _ in [:] }
    }

    /// **Der Reihendeckel** (Plan §30.r.5.1): Karten „nur entfernt“ gibt es nur für die ersten Plätze der Lesung einer Gruppe (so viele wie die
    /// Reihe zeigt); die Lesung baut Schnappschüsse nur dafür, die Faltung hier nimmt nur diese.
    static let goneLimit = HomeContent.favoritesRailLimit

    /// So viele Favoriten bekommen höchstens eine Identität (derselbe Deckel wie die Basisleser des Favoriten-Tabs, aus dem
    /// Paket bezogen, nicht doppelt); die übrigen bleiben eigene Karten wie heute.
    static let lookupCap = ChannelCacheRepository.favoriteLookupCap

    struct Group: Hashable {
        let sourceID: UUID
        let kind: ChannelKind
    }

    /// Das Ergebnis der Faltung: alle Karten in Reihenfolge und darunter die Karten „nur entfernt“ (ohne eigene Favoritenzeile).
    struct Folded {
        var entries: [Entry]
        var goneEntries: [Entry] = []
    }

    /// Die Karten des Bestands: Ohne Betriebsart und ohne gelesene Gruppe wörtlich der heutige Weg.
    static func fold(_ candidates: [Candidate], mode: TitleListMode?, hands: Hands) -> [Entry] {
        folded(candidates, mode: mode, hands: hands, gone: [:]).entries
    }

    /// Ohne Betriebsart (`mode == nil`) wörtlich der heutige Weg: dieselben Karten in derselben Reihenfolge, **kein Abruf**.
    /// `gone` sind die übernommenen Gruppenlesungen (nur bei offenem Schreib-Tor, nie unter Sperre; `HomeFavoriteGone`): Eine Gruppe mit
    /// Lesung folgt **der Ordnung der Lesung** (die Faltung steht im Paket), jede andere Gruppe und jede Zeile, die die Lesung nicht
    /// kennt, bleibt der Weg von P6-3c ohne entfernte Fassungen (E46, Grenze L-56).
    static func folded(
        _ candidates: [Candidate], mode: TitleListMode?, hands: Hands, gone: [Group: TitleFavoriteGroupReading]
    ) -> Folded {
        guard mode != nil else { return Folded(entries: candidates.map(\.entry)) }
        let placement = HomeFavoriteGonePlacement.place(candidates, readings: gone, cards: hands.cards)
        guard !placement.placed.isEmpty else { return Folded(entries: foldBase(candidates, hands: hands).map(\.entry)) }
        let order = Dictionary(candidates.enumerated().map { ($1.favoriteID, $0) }, uniquingKeysWith: { first, _ in first })
        let rest = foldBase(placement.rest, hands: hands).map {
            HomeFavoriteGonePlacement.Placed(entry: $0.entry, date: $0.date, order: order[$0.favoriteID] ?? Int.max, isGone: false)
        }
        return HomeFavoriteGonePlacement.merge(placement.placed + rest)
    }

    /// Der Weg von P6-3c: Identitäten über die Ankerabrufe, Faltung über `TitleFavoriteListing.fold`; je Karte das Datum ihres Titels.
    private static func foldBase(_ candidates: [Candidate], hands: Hands) -> [Base] {
        let identities = identities(of: candidates, hands: hands)
        guard !identities.isEmpty else { return candidates.map { Base(entry: $0.entry, date: $0.addedAt, favoriteID: $0.favoriteID) } }
        let byID = Dictionary(candidates.map { ($0.favoriteID, $0.entry) }, uniquingKeysWith: { first, _ in first })
        return foldedFavorites(of: candidates, identities: identities).compactMap { id, date in
            byID[id].map { Base(entry: $0, date: date, favoriteID: id) }
        }
    }

    /// Eine Karte des Bestandsweges mit dem Datum ihres Titels.
    private struct Base {
        let entry: Entry
        let date: Date
        let favoriteID: UUID
    }

    /// Die Kennungen der Vertreter-Zeilen mit dem Datum ihres Titels, in der Reihenfolge der Faltung. **Nur die Kennungen verlassen diese
    /// Funktion:** Die Anker, die sie der Faltung gibt, sind erfundene Werte nur zur Entdopplung (`FoldOnlyAnchor`) und nie zu lesen.
    private static func foldedFavorites(of candidates: [Candidate], identities: [UUID: TitleListIdentity]) -> [(UUID, Date)] {
        let rows = candidates.map { candidate in
            TitleFavoriteListing.Row(
                id: candidate.favoriteID, anchor: FoldOnlyAnchor.make(for: candidate.entry),
                storedTitleKey: candidate.storedTitleKey, addedAt: candidate.addedAt
            )
        }
        return TitleFavoriteListing.fold(rows: rows) { identities[$0.id] }.compactMap { entry in entry.memberIDs.first.map { ($0, entry.sortDate) } }
    }

    /// Der Anker, den `TitleFavoriteListing.Row` für die Entdopplung verlangt. Er trägt Quelle und Art im Schlüssel, damit
    /// zwei Favoriten gleicher Kennung aus anderer Quelle oder Art keine Dublette sind. **Kein echter Anker:** Er führt zu
    /// keiner Zeile und zu keinem Entfernen; zurück zur Karte führt allein die Kennung der Zeile.
    private enum FoldOnlyAnchor {
        static func make(for entry: Entry) -> FavoriteAnchor {
            switch entry {
            case .channel(let channel): .stream("\(channel.sourceID?.uuidString ?? "-")\u{1F}\(channel.kindRawValue)\u{1F}\(channel.streamID)")
            case .series(let series): .series(seriesKey: "\(series.sourceID?.uuidString ?? "-")\u{1F}\(series.seriesKey)", groupTitle: series.groupTitle)
            }
        }
    }

    /// Die Identität je Favorit (Kennung der Zeile). Ein Lesefehler oder eine Lesung ohne Marke heißt: keine Identität,
    /// also eigene Karten (der heutige Weg). **Eine Lesung ohne Marke ist nie gebündelt.**
    private static func identities(of candidates: [Candidate], hands: Hands) -> [UUID: TitleListIdentity] {
        var streams: [Group: [(Candidate, TitleListAnchors.Row)]] = [:]
        var directories: [UUID: [(Candidate, SeriesDirectoryRef)]] = [:]
        for candidate in candidates.prefix(lookupCap) {
            switch candidate.entry {
            case .channel(let channel):
                guard channel.kind != .live, let sourceID = channel.sourceID else { continue }
                streams[Group(sourceID: sourceID, kind: channel.kind), default: []].append((
                    candidate, TitleListAnchors.Row(streamID: channel.streamID, storedTitleKey: candidate.storedTitleKey)
                ))
            case .series(let series):
                guard candidate.isDirectoryForm, let ref = SeriesDirectoryRef(series) else { continue }
                directories[ref.sourceID, default: []].append((candidate, ref))
            }
        }
        return streamIdentities(streams, hands: hands).merging(directoryIdentities(directories, hands: hands)) { first, _ in first }
    }

    private static func streamIdentities(
        _ groups: [Group: [(Candidate, TitleListAnchors.Row)]], hands: Hands
    ) -> [UUID: TitleListIdentity] {
        var result: [UUID: TitleListIdentity] = [:]
        for (group, items) in groups {
            guard let reading = try? hands.channels(items.map(\.1), group.sourceID, group.kind), reading.hiddenMark != nil else { continue }
            for (candidate, row) in items {
                if let identity = reading.identities[row.streamID] { result[candidate.favoriteID] = identity }
            }
        }
        return result
    }

    private static func directoryIdentities(
        _ groups: [UUID: [(Candidate, SeriesDirectoryRef)]], hands: Hands
    ) -> [UUID: TitleListIdentity] {
        var result: [UUID: TitleListIdentity] = [:]
        for (sourceID, items) in groups {
            guard let reading = try? hands.directories(items.map(\.1), sourceID), reading.hiddenMark != nil else { continue }
            for (candidate, ref) in items {
                // K1: Die Regel „gespeicherte Kennung leer oder gleich“ gibt es nur einmal (`TitleFavoriteMembership`); die
                // Startseite ruft sie auf und vergleicht nie selbst. Eine fremde gespeicherte Kennung heißt eigene Karte.
                guard let identity = reading.identities[ref],
                      TitleFavoriteMembership.storedKeyAgrees(candidate.storedTitleKey, titleKey: identity.titleKey)
                else { continue }
                result[candidate.favoriteID] = identity
            }
        }
        return result
    }
}

extension HomeFavoriteTitles.Hands {
    /// Die produktiven Hände: eigene Klammern auf dem Kontext der Ansicht; jeder Aufruf geht an `observe` (die Prüfnaht).
    @MainActor
    static func live(
        in context: ModelContext, locks: ContentLockSnapshot, mode: TitleListMode, observe: @escaping @MainActor (Bool) -> Void
    ) -> Self {
        Self(
            channels: { rows, sourceID, kind in
                observe(true)
                return try TitleListAnchors.channels(
                    in: context, rows: rows, sourceID: sourceID, kind: kind, locks: locks, mode: mode, listing: .requireListedRow
                )
            },
            directories: { refs, sourceID in
                observe(false)
                return try TitleListAnchors.directories(
                    in: context, refs: refs, sourceID: sourceID, locks: locks, mode: mode, listing: .requireListedRow
                )
            }
        )
    }
}

extension HomeFavoriteTitles {
    /// Messpunkt „Aufbau der Übersicht in Betriebsart“ (je Auswertung der Übersicht, nur mit Betriebsart): ein fester Name,
    /// keine Inhalte (Plan §30.o, F-16). Er misst den Aufbau der Karten, nicht das Öffnen der Seite.
    enum Signpost {
        private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "HomeFavoritesOverview")

        static func begin() -> OSSignpostIntervalState {
            signposter.beginInterval("FavoritesOverviewBuild", id: signposter.makeSignpostID())
        }

        static func end(_ state: OSSignpostIntervalState) { signposter.endInterval("FavoritesOverviewBuild", state) }
    }
}
