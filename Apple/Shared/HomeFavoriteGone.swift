import Foundation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-908 P6-7c-2b (Plan §30.r.5.1 „Startseite“): Die Favoriten-Reihe der Startseite mit Titeln, die nur über entfernte Fassungen bestehen,
// auf dem Lesevertrag G1/G2. Gelesen wird **einmal je (Quelle, Art)** über die Gruppenlesung (`titleFavoriteGroup`, Bedarf
// `.cards(limit:)`, Hintergrund-Repository), übernommen wird **nur** über `TitleFavoriteSettle.settle`, gezeigt wird nur, was unter
// Schlüssel und Sperr-Epoche noch gilt (`TitleFavoriteHeld`). Die Startseite hat keinen eigenen Fehlerpfad und keine eigene Verwerfungs-
// funktion für entfernte Fassungen. Der Weg gilt nur bei offenem Schreib-Tor (E49) und nie unter greifender Sperre (L-28); sonst bleibt
// die Faltung wörtlich der Weg von P6-3c, ohne einen Abruf.

/// **Die übernommenen Gruppenlesungen eines Reihenbaus.** Eine Gruppe steht nur hier, wenn ihre Lesung gebündelt war und die entfernten
/// Fassungen ganz enthielt (`gone == .included`). Jede andere Gruppe (Fehler, Budget, ungebündelt, andere Marke, ersetzter Lauf) fehlt:
/// Für sie gilt der eigene Stand der Bestandsfaltung (E46), nie ein halber Gone-Anteil.
struct HomeFavoriteGone {
    var readings: [HomeFavoriteTitles.Group: TitleFavoriteGroupReading]

    static let none = HomeFavoriteGone(readings: [:])
}

extension HomeContent {
    /// **Der Abruf vor der Faltung** (Plan §30.r.5.1): je sichtbarer (Quelle, Art) mit Favoriten eine Gruppenlesung, nacheinander. Jede
    /// Antwort geht durch `TitleFavoriteSettle.settle`: Abbruch und Sperr-Epoche beenden den Aufbau (`nil`; der Nachfolger kommt aus dem
    /// Sperr-Weg im Auslöser), ein ersetzter Lauf (Schlüssel) ebenso, ein Lesefehler oder eine
    /// unlesbare Marke nur diese Gruppe. Eine abweichende Marke bekommt **eine** Wiederholung je Gruppe (nur im selben Aufbau; ein neuer
    /// Aufbau ist ein neuer Auftrag). Ohne Betriebsart und bei zugem Schreib-Tor wird nichts gelesen; unter greifender Sperre ruft
    /// `visibleHomeInputs(under:)` diese Funktion nie (L-28). Ein ersetzter Lauf endet wie Abbruch und Sperre (`nil`): Sein Nachfolger kommt
    /// aus dem Schlüssel selbst (`HomeDataChangeID.favoritesKey`).
    func readFavoriteGone(under run: RailBuildRun) async -> HomeFavoriteGone? {
        let (epoch, key) = (run.epoch, run.key)
        // Betriebsart und Schreib-Tor stammen aus dem Schlüssel des Aufbaus, nicht aus einer zweiten Lesung.
        guard let key, key.capture.mode.isGrouping, key.writeGate.isOpen else { return HomeFavoriteGone.none }
        let groups = goneGroups()
        guard !groups.isEmpty else { return HomeFavoriteGone.none }
        let star = TitleStarMode(mode: key.capture.mode, writeGate: key.writeGate)
        guard isRailBuildCurrent(run) else { return nil }
        let cache = await ChannelCacheRepository.makeBackground(modelContainer: modelContext.container)
        await probeAfterBackground()
        var retry = TitleFavoriteRetry<HomeFavoriteTitles.Group>()
        var readings: [HomeFavoriteTitles.Group: TitleFavoriteGroupReading] = [:]
        for group in groups {
            let request = TitleFavoriteGroupRequest(
                sourceID: group.sourceID, kind: group.kind, locks: epoch.snapshot, star: star,
                demand: .cards(limit: HomeFavoriteTitles.goneLimit)
            )
            let now = TitleFavoriteSettle.Now<FavoriteOverviewStamp?>(
                key: { currentFavoriteOverviewStamp }, lockEpoch: { currentLockEpoch },
                mark: { TitleListHiddenMark.fresh(sourceID: group.sourceID, in: modelContext) }
            )
            switch await readGroup(request, now: now, run: run, retry: &retry, on: cache) {
            case .stop: return nil
            case .adopt(let reading): if reading.stand != nil, reading.gone == .included { readings[group] = reading }
            case .base: break
            }
        }
        return HomeFavoriteGone(readings: readings)
    }

    private enum GroupOutcome {
        case adopt(TitleFavoriteGroupReading)
        case base
        case stop
    }

    /// Höchstens zwei Lesungen einer Gruppe: die erste und die eine Wiederholung bei abweichender Marke. **Vor jeder Abfrage** gilt der Auftrag
    /// noch (ein Warten dazwischen darf keine Abfrage mit altem Stand beginnen lassen); ein ersetzter Lauf endet wie Abbruch und Sperre.
    private func readGroup(
        _ request: TitleFavoriteGroupRequest, now: TitleFavoriteSettle.Now<FavoriteOverviewStamp?>, run: RailBuildRun,
        retry: inout TitleFavoriteRetry<HomeFavoriteTitles.Group>, on cache: ChannelCacheRepository
    ) async -> GroupOutcome {
        let group = HomeFavoriteTitles.Group(sourceID: request.sourceID, kind: request.kind)
        for _ in 0..<2 {
            guard isRailBuildCurrent(run) else { return .stop }
            let result = await groupResult(request, on: cache)
            switch TitleFavoriteSettle.settle(
                result, runKey: run.key, runEpoch: run.epoch, fach: group, now: now, retry: &retry, map: { $0 }
            ) {
            case .adopt(let reading): return .adopt(reading)
            case .retry: continue
            case .needsBase: return .base
            case .discard: return .stop
            }
        }
        return .base
    }

    /// Die Gruppen, die eine Lesung brauchen: sichtbare Quellen und Arten (nur Film und Serie) mit mindestens einer Favoritenzeile,
    /// in fester Reihenfolge.
    private func goneGroups() -> [HomeFavoriteTitles.Group] {
        let visibleKinds = Set(ContentSectionVisibility.visible().compactMap(\.channelKind))
        var groups = Set<HomeFavoriteTitles.Group>()
        for favorite in favorites {
            guard let sourceID = favorite.sourceID, visibleSourceIDs.contains(sourceID),
                  let kind = ChannelKind(rawValue: favorite.kindRawValue), kind != .live, visibleKinds.contains(kind)
            else { continue }
            groups.insert(HomeFavoriteTitles.Group(sourceID: sourceID, kind: kind))
        }
        return groups.sorted { $0.sortKey < $1.sortKey }
    }

    /// Die Gruppenlesung als `Result`: Der Fehler geht ungeprüft an `settle`, nie über `try?` in einen leeren Stand.
    private func groupResult(
        _ request: TitleFavoriteGroupRequest, on cache: ChannelCacheRepository
    ) async -> Result<TitleFavoriteGroupReading, any Error> {
        #if DEBUG
        if let hook = probeGroupReadHook {
            do { if let reading = try await hook(request) { return .success(reading) } } catch { return .failure(error) }
        }
        #endif
        do { return .success(try await cache.titleFavoriteGroup(request)) } catch { return .failure(error) }
    }
}

extension HomeContent.VisibleHomeInputs {
    /// Die Karten „nur entfernt“ der Reihe als gehaltener Wert: Schlüssel ist die Erfassung der Faltung, Epoche die des Aufbaus.
    func favoriteGone(under epoch: ContentLockEpoch) -> TitleFavoriteHeld<FavoriteOverviewStamp?, Set<String>>? {
        guard let overview = favoriteOverview, !goneCardIDs.isEmpty else { return nil }
        return TitleFavoriteHeld(key: overview.stamp, builtFor: epoch, value: goneCardIDs)
    }
}

extension HomeContent {
    /// Veröffentlicht die Reihen eines Aufbaus, **solange er der aktuelle ist** (`isRailBuildCurrent(_:)`), und quittiert an der Prüfnaht
    /// (B-908 P6-3c); `false` heißt verworfen.
    func publish(_ data: HomeRailData, run: RailBuildRun, titleMode: TitleListMode?) async -> Bool {
        await probeSite("publish")
        guard isRailBuildCurrent(run) else {
            notifyProbeRebuilt(published: false, titleMode: titleMode)
            return false
        }
        // B-972: Karten, die man gerade sieht, behalten Bild und Wertung.
        var data = data
        data.heroSlides = keepingShownStage(data.heroSlides, run: run)
        data.stageKey = run.stageKey
        railData = holdsShownCards
            ? data.keepingShown(from: railData, isUnavailable: { artworkStore?.isPosterUnavailable($0) ?? false })
            : data
        notifyProbeRebuilt(published: true, titleMode: titleMode)
        return true
    }
}

/// **Der Auftrag eines Aufbaus:** die Lese-Epoche und die Erfassung der Favoriten (`nil` ohne Betriebsart), beide vom Beginn des Aufbaus.
struct RailBuildRun {
    let epoch: ContentLockEpoch
    let key: FavoriteOverviewStamp?
    /// Woraus die Bühne dieses Aufbaus entstand (`HomeContent.stageBuildKey`, B-972).
    var stageKey: HomeContent.RailRebuildTaskID?
}

extension HomeContent {
    /// **Ein Aufbau schreibt nur, solange er der aktuelle ist:** nicht abgebrochen, Sperr-Epoche unverändert (`isRailBuildCurrent(_:)`) und die
    /// Erfassung der Favoriten (Quelle, Art, Betriebsart, Tore samt Generation, Sperrzähler, Katalog, Favoriten-Abdrücke, Ausblendungen,
    /// Sichtbarkeit) die, mit der er begann. Steht an jeder Wirkstelle des Aufbaus: Abfrage, Veröffentlichung, Bilderkette, Durchgang 2.
    func isRailBuildCurrent(_ run: RailBuildRun) -> Bool {
        isRailBuildCurrent(run.epoch) && currentFavoriteOverviewStamp == run.key
    }
}

extension HomeContent {
    /// **Die Versuchskette einer Karte, Schritt für Schritt** (wie `RailArtworkStore.resolvedPosterKey(anyOf:)`: der erste Treffer gewinnt,
    /// danach wird nicht weitergesucht): Vor **jedem einzelnen Start** eines Nachschlags gilt der Auftrag des Aufbaus noch
    /// (`isRailBuildCurrent(_:)`). Ein nachrückender Job aus dem Fenster (`BoundedArtworkRun`) oder der zweite Schritt einer Kette beginnt
    /// nach einem Torwechsel also nicht mehr, auch wenn der Task noch nicht abgebrochen ist.
    static func resolvedPosterKey(
        of chain: [EnrichmentIdentity], in store: RailArtworkStore, isCurrent: @MainActor () -> Bool
    ) async -> EnrichmentDisplayKey? {
        for identity in chain {
            guard !Task.isCancelled, isCurrent() else { return nil }
            if let key = await store.resolvedPosterKey(identity) { return key }
        }
        return nil
    }
}

extension FavoriteChannel {
    /// Der **vollständige** Abdruck einer Favoritenzeile: ID, Quelle, Art, Stream- und Verzeichnisanker samt Gruppe, Titelkennung, Datum.
    /// Eine am Ort geänderte Kennung oder ein geänderter Anker ist ein anderer Auftrag (D-24). **Typisierte, vergleichbare Felder** (Optionalwerte
    /// bleiben unterscheidbar: eine fehlende Gruppe ist nie eine Gruppe namens „-“), keine zusammengesetzte Zeichenkette.
    struct Fingerprint: Equatable {
        let id: UUID
        let sourceID: UUID?
        let kindRawValue: String
        let streamID: String
        let seriesKey: String?
        let seriesGroupTitle: String?
        let titleKey: String?
        let addedAt: Date
    }

    var fingerprint: Fingerprint {
        Fingerprint(
            id: id, sourceID: sourceID, kindRawValue: kindRawValue, streamID: channelStreamID, seriesKey: seriesKey,
            seriesGroupTitle: seriesGroupTitle, titleKey: titleKey, addedAt: addedAt
        )
    }
}

extension HomeRailData {
    /// **Die Reihen, die unter Epoche und Schlüssel gezeigt werden dürfen.** Gilt die Epoche (`shown(under:)`), aber nicht mehr der Schlüssel
    /// der Karten „nur entfernt“ (Betriebsart, Schreib-Tor, Favoriten, Katalog, Ausblendung), oder lässt die Epoche die Daten nicht mehr
    /// zu, verschwinden **nur diese Karten**, sofort und ohne neuen Aufbau; alles andere bleibt. Jeder Leser, der Karten anzeigt, vorwärmt
    /// oder veröffentlicht, liest `HomeContent.shownRailData` und damit hier.
    func shown(under current: ContentLockEpoch, favoritesKey: () -> FavoriteOverviewStamp?) -> HomeRailData {
        let permitted = shown(under: current)
        guard let held = favoriteGone, held.value(under: favoritesKey(), lockEpoch: current) == nil else { return permitted }
        var result = permitted
        result.homeRails = permitted.homeRails.compactMap { rail in
            guard rail.id == HomeRail.favoritesRailID else { return rail }
            var rail = rail
            rail.cards.removeAll { held.value.contains($0.id) }
            return rail.cards.isEmpty ? nil : rail
        }
        result.favoriteGone = nil
        return result
    }
}

/// **Die Plätze der Gruppen mit Lesung** (Plan §30.r.5.1): Eine Gruppe mit gültiger Lesung folgt der Ordnung und den Mitgliedern der
/// Lesung (die Faltung steht im Paket, hier wird nicht neu gefaltet). Die Karte eines Eintrags mit eigener Zeile ist die der Startseite
/// (Anker des Vertreters); die Karte eines Titels „nur entfernt“ kommt aus dem Schnappschuss der Lesung (M3U-Serie) oder aus der
/// Katalogzeile der Ansicht, **nur bei Gleichheit aller Felder** der Vertreterzeile (`CatalogRowKey`). Fehlt eine Karte oder weicht ein Feld
/// ab, entfällt die **ganze Gruppe** (L-56): Ihre Zeilen laufen über den Weg von P6-3c, ohne entfernte Fassungen.
@MainActor
enum HomeFavoriteGonePlacement {
    typealias Group = HomeFavoriteTitles.Group
    typealias Entry = HomeFavoriteTitles.Entry
    typealias Candidate = HomeFavoriteTitles.Candidate

    /// Eine Karte mit dem Datum ihres Titels und ihrem Rang bei gleichem Datum (Reihenfolge der Kandidaten, Titel „nur entfernt“ danach).
    struct Placed {
        let entry: Entry
        let date: Date
        let order: Int
        let isGone: Bool
    }

    struct Placement {
        var placed: [Placed] = []
        /// Die Kandidaten ohne Platz aus einer Lesung: Gruppen ohne gültige Lesung und Zeilen, die die Lesung nicht kennt.
        var rest: [Candidate] = []
    }

    static func place(
        _ candidates: [Candidate], readings: [Group: TitleFavoriteGroupReading],
        cards: ([ChannelLookupKey]) -> [ChannelLookupKey: CachedChannel]
    ) -> Placement {
        guard !readings.isEmpty else { return Placement(rest: candidates) }
        let index = representativeIndex(readings, cards: cards)
        var result = Placement()
        var covered = Set<Group>()
        let byGroup = Dictionary(grouping: candidates.enumerated().map { (offset: $0, candidate: $1) }) { groupOf($0.candidate) }
        for (group, reading) in readings.sorted(by: { $0.key.sortKey < $1.key.sortKey }) {
            let own = byGroup[group] ?? []
            guard let placed = placed(group: group, reading: reading, own: own, base: candidates.count, index: index) else { continue }
            covered.insert(group)
            result.placed += placed.cards
            result.rest += own.map(\.candidate).filter { !placed.absorbed.contains($0.favoriteID) }
        }
        result.rest += candidates.filter { candidate in groupOf(candidate).map { !covered.contains($0) } ?? true }
        return result
    }

    /// Nach Datum absteigend, bei gleichem Datum nach Rang; eine Fassung steht nie zweimal da (auch nicht, wenn eine Kandidatenzeile mit
    /// fremder gespeicherter Kennung zugleich die erste freie Fassung eines Titels „nur entfernt“ ist).
    static func merge(_ placed: [Placed]) -> HomeFavoriteTitles.Folded {
        // Die eigene Karte bleibt: Ein Titel „nur entfernt“, dessen erste freie Fassung schon als eigene Karte dasteht, entfällt (sonst
        // verschwänden beide, sobald das Tor schließt und die Karte „nur entfernt“ ausgeblendet wird).
        let own = Set(placed.filter { !$0.isGone }.map { cardKey($0.entry) })
        var seen = Set<String>()
        var folded = HomeFavoriteTitles.Folded(entries: [])
        for item in placed.sorted(by: { $0.date == $1.date ? $0.order < $1.order : $0.date > $1.date })
        where !(item.isGone && own.contains(cardKey(item.entry))) && seen.insert(cardKey(item.entry)).inserted {
            folded.entries.append(item.entry)
            if item.isGone { folded.goneEntries.append(item.entry) }
        }
        return folded
    }

    // MARK: - Eine Gruppe

    /// Die Karten einer Gruppe in der Ordnung der Lesung und die Zeilen, die sie abdeckt; `nil`, wenn eine Karte fehlt (Gruppe entfällt).
    private static func placed(
        group: Group, reading: TitleFavoriteGroupReading, own: [(offset: Int, candidate: Candidate)], base: Int,
        index: [ChannelLookupKey: CachedChannel]
    ) -> (cards: [Placed], absorbed: Set<UUID>)? {
        var cards: [Placed] = []
        var absorbed = Set<UUID>()
        let byAnchor = Dictionary(own.map { (anchorKey(of: $0.candidate.entry), $0) }, uniquingKeysWith: { first, _ in first })
        for (place, entry) in reading.listing.entries.enumerated() {
            absorbed.formUnion(entry.memberIDs)
            if entry.representativeIsMember {
                guard let match = byAnchor[entry.representative.key] else { return nil }
                cards.append(Placed(entry: match.candidate.entry, date: entry.sortDate, order: match.offset, isGone: false))
            } else if place < HomeFavoriteTitles.goneLimit {
                guard let card = goneCard(entry, group: group, reading: reading, index: index) else { return nil }
                cards.append(Placed(entry: card, date: entry.sortDate, order: base + place, isGone: true))
            }
        }
        return (cards, absorbed)
    }

    /// Die Karte eines Titels „nur entfernt“: Der Vertreter ist die erste freie Fassung der Lesung.
    private static func goneCard(
        _ entry: TitleFavoriteListing.Entry, group: Group, reading: TitleFavoriteGroupReading, index: [ChannelLookupKey: CachedChannel]
    ) -> Entry? {
        guard let identity = entry.identity else { return nil }
        switch entry.representative {
        case .stream(let streamID):
            guard let row = reading.representatives[identity.titleKey], row.sourceID == group.sourceID, row.kind == group.kind,
                  row.streamID == streamID,
                  let channel = index[ChannelLookupKey(streamID: streamID, sourceID: group.sourceID, kindRawValue: group.kind.rawValue)],
                  channel.sourceID == row.sourceID, channel.kind == row.kind, channel.generation == row.generation,
                  channel.importOrder == row.importOrder, channel.titleKey == row.titleKey,
                  FavoriteRepository.foldedSeriesGroup(channel.groupTitle) == row.groupTitle
            else { return nil }
            return .channel(channel)
        case .series(let seriesKey, let groupTitle):
            let ref = SeriesDirectoryRef(sourceID: group.sourceID, groupTitle: groupTitle, seriesKey: seriesKey)
            return reading.listing.series.first { ref.matches($0) }.map(Entry.series)
        }
    }

    /// **Ein** gebündelter Nachschlag für alle Vertreter „nur entfernt“ auf den ersten Plätzen aller Lesungen (nie für Plätze dahinter).
    private static func representativeIndex(
        _ readings: [Group: TitleFavoriteGroupReading], cards: ([ChannelLookupKey]) -> [ChannelLookupKey: CachedChannel]
    ) -> [ChannelLookupKey: CachedChannel] {
        var keys: [ChannelLookupKey] = []
        for (group, reading) in readings {
            for entry in reading.listing.entries.prefix(HomeFavoriteTitles.goneLimit) where !entry.representativeIsMember {
                if case .stream(let streamID) = entry.representative {
                    keys.append(ChannelLookupKey(streamID: streamID, sourceID: group.sourceID, kindRawValue: group.kind.rawValue))
                }
            }
        }
        return keys.isEmpty ? [:] : cards(keys)
    }

    // MARK: - Zuordnung

    /// Die Gruppe, zu der die Karte eines Kandidaten gehört; `nil` für Live und Zeilen ohne Quelle.
    private static func groupOf(_ candidate: Candidate) -> Group? {
        switch candidate.entry {
        case .channel(let channel):
            guard channel.kind != .live, let sourceID = channel.sourceID else { return nil }
            return Group(sourceID: sourceID, kind: channel.kind)
        case .series(let series):
            return series.sourceID.map { Group(sourceID: $0, kind: .series) }
        }
    }

    /// Der Anker der Karte (Kanal-Kennung oder Verzeichnisidentität), vergleichbar mit dem Vertreter eines Eintrags.
    private static func anchorKey(of entry: Entry) -> String {
        switch entry {
        case .channel(let channel): FavoriteAnchor.stream(channel.streamID).key
        case .series(let series): FavoriteAnchor.series(seriesKey: series.seriesKey, groupTitle: series.groupTitle).key
        }
    }

    /// Die Kennung der **Karte** (nicht der Zeile): zwei Einträge mit gleicher Kennung wären zwei gleiche Karten in einer Reihe.
    private static func cardKey(_ entry: Entry) -> String {
        switch entry {
        case .channel(let channel): "c|\(channel.sourceID?.uuidString ?? "-")|\(channel.kindRawValue)|\(channel.streamID)"
        case .series(let series): "s|\(series.id)"
        }
    }
}

private extension FavoriteAnchor {
    /// Ein vergleichbarer Schlüssel (`FavoriteAnchor` ist nicht `Hashable`).
    var key: String {
        switch self {
        case .stream(let id): "s\u{1F}\(id)"
        case .series(let seriesKey, let groupTitle): "d\u{1F}\(seriesKey)\u{1F}\(FavoriteRepository.foldedSeriesGroup(groupTitle) ?? "")"
        }
    }
}

private extension HomeFavoriteTitles.Group {
    /// Eine feste Reihenfolge der Gruppen (Lesung und Platzierung).
    var sortKey: String { "\(sourceID.uuidString)|\(kind.rawValue)" }
}
