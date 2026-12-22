import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVSync

/// Weiterschauen-/Favoriten-Join, Hero-/Rails-Berechnung, Artwork-Laden und Selektion-/Routing-
/// Helfer für `HomeContent` — ausgelagert aus `HomeScreen.swift`, damit weder Datei noch
/// Struct-Body die SwiftLint-Schwellen reißen (T-007, Muster T-006/`SourceEditView+Actions.swift`).
/// Rein strukturelle Aufteilung, keine Verhaltensänderung.
///
/// `HomeContent` selbst ist deshalb (nur innerhalb des Moduls) nicht mehr `private`, ebenso die
/// hier gebrauchten Member/Nested-Types (`Sichtbarkeit`-Helfer, `EpisodeResumeTarget`) — `private`
/// bindet in Swift an die Datei, nicht an den Typ, eine `extension HomeContent` in einer anderen
/// Datei sähe sie sonst nicht (SE-0169-Hinweis wie in `SourceEditView.swift`).
extension HomeContent {
    // MARK: - Sichtbarkeit (Quellen/Profil)

    var visibleSourceIDs: Set<UUID> { Set(sources.map(\.id)) }

    var sourceNamesByID: [UUID: String] {
        Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.displayName) })
    }

    var sourcesByID: [UUID: Source] {
        Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
    }

    func sourceForChannel(_ channel: CachedChannel) -> Source? {
        channel.sourceID.flatMap { sourcesByID[$0] }
    }

    // MARK: - Weiterschauen (Join gegen den Kanal-Cache)

    /// Anzeige-Deckel der Weiterschauen-Reihe — greift NACH allen Filtern (Sichtbarkeit,
    /// Dedup, Kanal-Join), damit ältere gültige Einträge nicht hinter verworfenen Zeilen
    /// verschwinden (siehe `init`-Kommentar in `HomeScreen.swift`).
    static let continueWatchingLimit = 40

    /// Join gegen `CachedChannel` gebündelt statt per Punktabfrage (B-472): die frühere
    /// Pro-Zeile-Abfrage lief synchron im Body-Pfad und traf zusätzlich die Planner-Falle der
    /// Dreifach-Filter-Form (~91 ms/Lookup bei 138k, Spike 2026-07-14) — jetzt EINE `IN`-Abfrage
    /// je (Quelle, Art)-Bucket über `channelIndex(rows:)`. Serien-Fortschritt trägt die
    /// EPISODEN-ID als `streamID` (siehe `PlayableItem(episode:)`) — dafür existiert bewusst KEIN
    /// Cache-Eintrag (Architecture.md: Episoden werden nicht gecacht, nur die Serie selbst). Seit
    /// B-213 schließt der Titel-Snapshot am `WatchProgress` selbst (`displayTitle`) diese
    /// v1-Grenze aus PR #28: findet der Kanal-Join keinen Treffer UND handelt es sich um
    /// Episoden-Fortschritt mit Snapshot, zeigt die Zeile trotzdem — nur Zeilen ohne Snapshot
    /// (vor B-213 geschrieben) bleiben ausgelassen.
    var continueWatchingEntries: [ContinueWatchingEntry] {
        let epoch = currentLockEpoch
        let candidates = continueCandidates(locks: epoch.snapshot)
        // Unter greifender Sperre entscheidet das Urteil des Aufbaus (`continueEpisodeVerdicts`) über
        // Folgen ohne eigene Katalogzeile; ohne Urteil bleiben sie verborgen. Ohne greifende Sperre
        // gibt es keine Einschränkung (`nil`).
        let gate: ((ProgressKey) -> Bool)? = epoch.snapshot.isEnforcing
            ? { continueEpisodeVerdicts.allows($0, under: epoch) }
            : nil
        // Die Betriebsart wird je Auswertung einmal gelesen (die Wecker lassen den `body` neu rechnen, Plan §30.o F-16).
        _ = observedGroupingSwitch
        #if DEBUG
        _ = observedDebugGate
        #endif
        let mode = TitleListMode.current
        return continueWatchingEntries(
            from: candidates, unresolvedEpisodeAllowed: gate,
            titles: mode.isGrouping ? ContinueTitleMode(mode: mode, locks: epoch.snapshot) : nil
        )
    }

    /// Pass 1 und der gebündelte Kanal-Join (B-472), **mit Sperr-Urteil im Nachschlag** (B-876 PR 7b).
    /// Eigene Funktion, damit der Aufbau unter greifender Sperre zwischen Join und Emission das Urteil
    /// über die Folgen ohne Katalogzeile einschieben kann (`unresolvedEpisodeTargets`).
    func continueCandidates(locks: ContentLockSnapshot) -> ContinueCandidates {
        // Pass 1 — Kandidaten nach den bestehenden Filtern sammeln, noch OHNE Kanal-Join.
        // Dedup wie bei `favoriteChannels`: CloudKit kann auf dem synced
        // Modell Duplikate erzeugen (Regel 5, Repository bewusst duplikat-tolerant) — die Reihe
        // zeigt jeden Titel nur einmal, der jüngste Eintrag (Sortierung updatedAt) gewinnt.
        var seen = Set<ProgressKey>()
        var candidates: [(row: WatchProgress, key: ChannelLookupKey)] = []
        // B-877: Ausgeblendete Arten fallen HIER heraus, vor dem 40er-Deckel
        // unten — sonst verdrängten 40 neuere Filme bei ausgeblendeten Filmen eine ältere,
        // sichtbare Serie, und die Reihe bliebe leer.
        let sichtbareArten = Set(ContentSectionVisibility.visibleKinds())
        for row in watchProgressRows {
            guard sichtbareArten.contains(row.kind) else { continue }
            guard let sourceID = row.sourceID, visibleSourceIDs.contains(sourceID) else { continue }
            let key = ProgressKey(streamID: row.streamID, sourceID: sourceID, kindRawValue: row.kind.rawValue)
            guard seen.insert(key).inserted else { continue }
            // Jüngster Stand des Titels ist ein (aus der Profil-Ära verbliebener) Abschluss-Marker
            // („fertig geschaut", siehe `WatchProgress.finished`): Titel ausblenden — der Schlüssel
            // ist verbraucht, ältere Zeilen scheinen nicht durch.
            guard !row.finished else { continue }
            // Nutzer-Kuratierung (B-436): manuell aus Weiterschauen entfernte Titel bleiben draußen
            // (der synced Marker löscht nichts) — Re-Play (`record` → false) holt sie zurück.
            guard !row.hiddenFromContinueWatching else { continue }
            candidates.append((
                row: row,
                key: ChannelLookupKey(streamID: row.streamID, sourceID: sourceID, kindRawValue: row.kind.rawValue)
            ))
        }

        // Gebündelter Kanal-Join für ALLE Kandidaten (der Emissions-Deckel unten bleibt) —
        // die Fortschrittstabelle ist klein, die `IN`-Abfrage index-gestützt.
        // B-876 PR 8: Xtream-Folgen tragen die Folgen-Kennung, die im Katalog keine Zeile hat; ein
        // zufälliger Treffer wäre eine fremde Serie. Sie gehen **nicht** in den Join, sondern nur durch
        // das Urteil des Resolvers (`unresolvedEpisodeTargets`). M3U-Folgen sind eigene Katalogzeilen.
        let joinKeys = Self.catalogJoinKeys(candidates) { sourceKind(for: $0) == .m3uURL }
        let channelLookup = channelLookupResult(keys: joinKeys, locks: locks)
        return ContinueCandidates(
            candidates: candidates, lookup: channelLookup,
            sourceHiddenSeriesTitles: sourceHiddenEpisodeSeriesTitles(for: candidates.map(\.row))
        )
    }

    /// Pass 2 und die Bündelung. `unresolvedEpisodeAllowed`: nur unter greifender Sperre gesetzt — es
    /// entscheidet über Folgen, für die der Kanal-Join keine (erlaubte) Zeile fand. Eine Folge **mit**
    /// Zeile ist durch den Nachschlag bereits geprüft.
    ///
    /// **`titles` (B-908 P6-4a-2):** nur in Betriebsart gesetzt; dann faltet der Blocklauf Filme zu einer Karte je Titel
    /// (`HomeScreen+ContinueTitles.swift`). Ohne Wert gilt wörtlich der Weg darunter, Reihe, Übersicht und Apple-TV-Reihe
    /// lesen denselben Eintritt.
    func continueWatchingEntries(
        from prepared: ContinueCandidates, unresolvedEpisodeAllowed: ((ProgressKey) -> Bool)?,
        titles: ContinueTitleMode? = nil
    ) -> [ContinueWatchingEntry] {
        if let titles {
            return resolvingSeriesTitles(in: foldedContinueEntries(
                from: prepared, unresolvedEpisodeAllowed: unresolvedEpisodeAllowed, titles: titles
            ))
        }
        // Pass 2 — Emission in Fortschritts-Reihenfolge, Logik unverändert (PR #28/B-213/B-436).
        // B-511: OHNE Deckel sammeln, parallel die Serien-Identität je Eintrag — die Bündelung
        // läuft VOR dem Deckel, damit eine gebündelte Serie genau einen der 40 Plätze belegt.
        var result: [ContinueWatchingEntry] = []
        var identities: [ContinueWatchingSeriesIdentity?] = []
        let hiddenKeys = hiddenGroupKeys
        for (row, lookupKey) in prepared.candidates {
            guard let emission = continueEmission(
                row: row, lookupKey: lookupKey, prepared: prepared, hiddenKeys: hiddenKeys,
                unresolvedEpisodeAllowed: unresolvedEpisodeAllowed
            ) else { continue }
            result.append(emission.entry)
            identities.append(emission.seriesIdentity)
        }
        // B-511: eine Karte je Serie (jüngste offene Episode gewinnt — `candidates` ist bereits
        // „jüngster zuerst"), danach der bestehende Anzeige-Deckel.
        let kept = ContinueWatchingBundling.keptIndices(of: identities)
        return resolvingSeriesTitles(in: kept.prefix(Self.continueWatchingLimit).map { result[$0] })
    }

    /// Die Emissionsregel **einer** Zeile (B-908 P6-4a, verhaltensgleich aus `continueWatchingEntries(from:…)` herausgezogen):
    /// Sperr- und Ausblend-Prüfung, `shouldEmitContinueWatchingEpisode`, `isBlockedWithoutRow`, Folge oder Kanal.
    /// `nil` heißt: Die Zeile ergibt keine Karte. Der heutige Weg und der Weg der Titel-Faltung rufen dieselbe Funktion.
    func continueEmission(
        row: WatchProgress, lookupKey: ChannelLookupKey, prepared: ContinueCandidates,
        hiddenKeys: Set<HiddenGroupKey>, unresolvedEpisodeAllowed: ((ProgressKey) -> Bool)?
    ) -> ContinueEmission? {
        let channelLookup = prepared.lookup
        let channels = channelLookup.visible
        let progress: Double? = row.durationSeconds > 0
            ? min(max(row.positionSeconds / row.durationSeconds, 0), 1)
            : nil
        let remainingText = remainingMinutesCaption(row: row)
        // B-495: Serien-Fortschritt zur Detailseite — M3U cached Episoden als `.series`-Kanäle
        // (oft ohne Snapshot-Titel); Xtream ohne Snapshot bleibt aus (Legacy vor B-213).
        let episodeSeriesKey = SeriesProgressTitleKey(
            sourceID: lookupKey.sourceID, title: row.episodeSeriesTitle ?? ""
        )
        if !channelLookup.sourceHiddenKeys.contains(lookupKey),
           !prepared.sourceHiddenSeriesTitles.contains(episodeSeriesKey),
           shouldEmitContinueWatchingEpisode(
            row: row, cachedChannel: channels[lookupKey], sourceID: lookupKey.sourceID
        ) {
            // B-876 PR 7b: Ohne erlaubte Katalogzeile trägt die Folge nur ihr Urteil.
            if Self.isBlockedWithoutRow(row, lookupKey, hasRow: channels[lookupKey] != nil, gate: unresolvedEpisodeAllowed) {
                return nil
            }
            if let channel = channels[lookupKey] {
                let groupKey = HiddenGroupKey(
                    sourceID: lookupKey.sourceID,
                    kind: row.kind,
                    groupTitle: foldedGroupTitle(channel.groupTitle)
                )
                guard !hiddenKeys.contains(groupKey) else { return nil }
            }
            return ContinueEmission(
                entry: .episode(
                    row: row,
                    cachedChannel: channels[lookupKey],
                    progress: progress,
                    remainingText: remainingText,
                    // B-584: erst nach dem Deckel unten nachgeschlagen — nur für die Karten,
                    // die tatsächlich übrig bleiben.
                    seriesTitle: nil
                ),
                seriesIdentity: seriesIdentity(row: row, channel: channels[lookupKey])
            )
        } else if let channel = channels[lookupKey] {
            // B-426-Gap (B-436): gehört der Kanal zu einer ausgeblendeten Kategorie, verschwindet
            // er auch aus Weiterschauen (gefalteter Gruppentitel wie `CatalogSearcher`).
            let groupKey = HiddenGroupKey(
                sourceID: lookupKey.sourceID, kind: row.kind, groupTitle: foldedGroupTitle(channel.groupTitle)
            )
            guard !hiddenKeys.contains(groupKey) else { return nil }
            return ContinueEmission(
                entry: .channel(channel: channel, progress: progress, remainingText: remainingText), seriesIdentity: nil
            )
        }
        return nil
    }

    /// **B-584** — reicht Episoden ohne `episodeSeriesTitle` (M3U-Fall) den Serienname nach.
    ///
    /// Rein rechnerisch aus dem Episoden-Namen (`SeriesGrouping.seriesDisplayTitle`) — **keine**
    /// Datenbank-Abfrage. Der erste Anlauf schlug den Titel im Serien-Verzeichnis nach; das war
    /// gleich doppelt teuer: Die Abfrage filtert auf
    /// `sourceID + seriesKey`, wofür `CachedSeries` keinen passenden Index hat, und ein nachträglich
    /// ergänzter Index hätte Bestands-Installationen gar nicht erreicht — `#Index` allein ändert
    /// den SwiftData-Schema-Hash nicht (Architecture.md). Die Ableitung ist dieselbe Funktion, aus
    /// der das Verzeichnis beim Import gebaut wurde, also stimmen beide Wege überein, ohne dass
    /// der Startpfad überhaupt etwas lesen muss.
    private func resolvingSeriesTitles(in entries: [ContinueWatchingEntry]) -> [ContinueWatchingEntry] {
        entries.map { entry in
            guard case .episode(let row, let channel, let progress, let remainingText, _) = entry,
                  row.episodeSeriesTitle == nil,
                  let channel, channel.kind == .series,
                  case let derived = SeriesGrouping.seriesDisplayTitle(forEpisodeName: channel.name),
                  !derived.isEmpty
            else { return entry }
            return .episode(
                row: row, cachedChannel: channel, progress: progress,
                remainingText: remainingText, seriesTitle: derived
            )
        }
    }

    /// „Noch X Min"-Unterschrift der Weiterschauen-Karten (CINÉ-Redesign, B-460 Phase 2 —
    /// Screen 3a): aus den bereits vorhandenen `WatchProgress`-Rohwerten, keine neue Abfrage.
    /// `nil`, wenn die Dauer unbekannt ist oder praktisch nichts mehr übrig ist (rundet auf 0).
    func remainingMinutesCaption(row: WatchProgress) -> String? {
        guard row.durationSeconds > 0 else { return nil }
        let remainingSeconds = max(row.durationSeconds - row.positionSeconds, 0)
        let minutes = Int((remainingSeconds / 60).rounded())
        guard minutes > 0 else { return nil }
        return String(localized: "Noch \(minutes.formatted()) Min")
    }

    /// Ausblende-Menge über die sichtbaren Quellen (B-426/B-436), gefaltet wie in `CatalogSearcher`:
    /// leere Alt-Titel fallen in den „Ohne Gruppe"-Bucket (`nil`), damit Legacy-`""`-Zeilen das
    /// Ausblenden von „Ohne Gruppe" nicht überleben. CloudKit-Duplikate fallen im Set zusammen.
    var hiddenGroupKeys: Set<HiddenGroupKey> {
        var keys: Set<HiddenGroupKey> = []
        for row in hiddenGroups {
            guard let sourceID = row.sourceID, visibleSourceIDs.contains(sourceID) else { continue }
            keys.insert(HiddenGroupKey(
                sourceID: sourceID, kind: row.kind, groupTitle: foldedGroupTitle(row.groupTitle)
            ))
        }
        return keys
    }

    /// Leeren Gruppentitel in den `nil`-Bucket falten (Muster `CatalogSearcher`).
    func foldedGroupTitle(_ title: String?) -> String? {
        title.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// B-495: Xtream braucht Snapshot-Titel (B-213); M3U-Episoden im Cache oft ohne `displayTitle`.
    func shouldEmitContinueWatchingEpisode(
        row: WatchProgress, cachedChannel: CachedChannel?, sourceID: UUID
    ) -> Bool {
        guard row.kind == .series else { return false }
        if let title = row.displayTitle, !title.isEmpty { return true }
        return cachedChannel != nil && sourcesByID[sourceID]?.kind == .m3uURL
    }

    /// „Aus Weiterschauen entfernen" (B-436): setzt den synced Marker (kein Löschen) über einen
    /// frischen `WatchProgressRepository` — die @Query-getriebene Rail aktualisiert sich nach dem
    /// Save selbst. Fehlt die `sourceID`, passiert nichts (dieselbe stille Sackgasse wie beim
    /// Routing verwaister Karten). Muster `CatalogGroupGridScreen.toggleFavorite`.
    func hideFromContinueWatching(_ card: HomeCard, onFailure: (@MainActor () -> Void)? = nil) {
        let streamID: String
        let sourceID: UUID
        let kind: ChannelKind
        switch card.target {
        case .channel(let channel):
            guard let channelSourceID = channel.sourceID else { onFailure?(); return }
            streamID = channel.streamID
            sourceID = channelSourceID
            kind = channel.kind
        case .episode(let row):
            // B-511: eine gebündelte Serienkarte versteckt ALLE offenen Episoden der Serie —
            // sonst erschiene sofort dieselbe Karte mit der nächstälteren Episode wieder.
            hideSeriesFromContinueWatching(row, onFailure: onFailure)
            return
        case .series:
            // Serien-Favoriten erscheinen nie in der Weiterschauen-Reihe — nichts zu verstecken.
            onFailure?()
            return
        case .trending:
            // B-780 PR 3: Trend-Karten erscheinen nie in Weiterschauen — nichts zu verstecken.
            onFailure?()
            return
        }
        let container = modelContext.container
        Task {
            do {
                try await WatchProgressRepository.make(modelContainer: container)
                    .setHiddenFromContinueWatching(streamID: streamID, sourceID: sourceID, kind: kind)
            } catch {
                onFailure?()
                logQuietFailure(error, "HomeScreen+ContinueWatching.hideFromContinueWatching")
            }
        }
    }

    // Favoriten (quellenübergreifend): `HomeScreen+Favorites.swift` (B-463, Datei-Aufteilung
    // wegen der 400-Zeilen-Grenze — Muster dieser Datei selbst).

    // MARK: - Rails

    func cardIdentity(_ channel: CachedChannel) -> String {
        cardIdentity(sourceID: channel.sourceID, kindRawValue: channel.kindRawValue, streamID: channel.streamID)
    }

    func cardIdentity(row: WatchProgress) -> String {
        cardIdentity(sourceID: row.sourceID, kindRawValue: row.kindRawValue, streamID: row.streamID)
    }

    func cardIdentity(sourceID: UUID?, kindRawValue: String, streamID: String) -> String {
        "\(sourceID?.uuidString ?? "-")|\(kindRawValue)|\(streamID)"
    }

    /// Weiterschauen-Karten aus den bereits gejointen Einträgen — `store` explizit (Poster-Read
    /// im Hintergrund-Task statt im Body, B-472 Phase 2). Genutzt vom Rail-Bau (`makeHomeRails`)
    /// UND der Weiterschauen-Übersicht (`continueOverviewCards`).
    func continueCards(from entries: [ContinueWatchingEntry], store: RailArtworkStore?) -> [HomeCard] {
        let cards: [HomeCard] = entries.map { entry in
            switch entry {
            case .channel(let channel, let progress, let remainingText):
                return HomeCard(
                    id: cardIdentity(channel), target: .channel(channel),
                    item: catalogItem(for: channel, watchProgress: progress, store: store)
                        .withShortTitle(from: channel.name),
                    caption: remainingText
                )
            case .episode(let row, let cachedChannel, let progress, let remainingText, let seriesTitle):
                return HomeCard(
                    id: cardIdentity(row: row), target: .episode(row),
                    item: catalogItem(
                        forEpisode: row, watchProgress: progress, store: store,
                        cachedChannel: cachedChannel, resolvedSeriesTitle: seriesTitle
                    ),
                    caption: remainingText,
                    posterSeriesTitle: row.episodeSeriesTitle ?? seriesTitle
                )
            }
        }
        // Episoden-Karten bekommen ihr Szenenbild hier (Kanal-Karten schon in `catalogItem`).
        // Das Episodenbild zuerst: Es ist genauer als das Szenenbild der Serie (B-857).
        return cards.map { card in
            attachingCachedBackdrop(
                ContinueEpisodeArtworkPlan.attaching(
                    continueEpisodeArtwork[card.id], to: card,
                    isUnavailable: { (store ?? artworkStore)?.isPosterUnavailable($0) ?? false }
                ),
                store: store ?? artworkStore
            )
        }
    }

    /// Bestand-Rails (Weiterschauen/Favoriten) aus den bereits gejointen Einträgen (B-472 Phase 2):
    /// wird EINMAL pro Datenänderung im Hintergrund-Task gebaut (`rebuildRails`), nicht mehr als
    /// computed Property mehrfach im Body. Die Favoriten-REIHE ist auf `favoritesRailLimit`
    /// gedeckelt (User-Entscheid); die vollständige Liste bleibt über die Übersicht erreichbar.
    func makeHomeRails(
        continueEntries: [ContinueWatchingEntry], favorites: [HomeFavoriteEntry], store: RailArtworkStore?
    ) -> [HomeRail] {
        var result: [HomeRail] = []
        let continueRailCards = continueCards(from: continueEntries, store: store)
        if !continueRailCards.isEmpty {
            result.append(HomeRail(
                id: HomeRail.continueRailID, label: String(localized: "Weiterschauen"), cards: continueRailCards,
                header: .overview(.continueWatching)
            ))
        }
        let favoriteCards = favorites.prefix(Self.favoritesRailLimit).map { entry in
            favoriteCard(for: entry, store: store)
        }
        if !favoriteCards.isEmpty {
            result.append(HomeRail(
                id: HomeRail.favoritesRailID, label: String(localized: "Favoriten"), cards: Array(favoriteCards),
                header: .overview(.favorites)
            ))
        }
        return result
    }

    /// Karten für die „alle anzeigen"-Übersichten (B-442/B-443) — im Body bei der (seltenen)
    /// Navigation gebaut, bewusst NICHT Teil des heißen `railData`-Pfads. Favoriten UNGEDECKELT
    /// (der Rail-Deckel gilt nur der Start-Reihe); Weiterschauen folgt seinem eigenen
    /// Emissions-Deckel (`continueWatchingLimit`).
    var continueOverviewCards: [HomeCard] {
        let cards = continueCards(from: continueWatchingEntries, store: artworkStore)
        notifyProbeContinueOverview(cards)
        return cards
    }

    // `favoriteOverviewCards`/`favoriteCard`: `HomeScreen+Favorites.swift` (B-463).

    /// `store` explizit (B-472 Phase 2): der Poster-Nachschlag wird über den ÜBERGEBENEN Store
    /// gelesen, nicht über den `@State`-`artworkStore` — so entsteht die `@Observable`-Abhängigkeit
    /// im Hintergrund-Task (`rebuildRails`), der die fertigen `CatalogItem`s in `railData` legt,
    /// und NICHT mehr im View-Body. Default `nil` → `artworkStore` bleibt für die selten geöffneten
    /// Übersichts-Helfer (`favoriteOverviewCards`) gültig.
    func catalogItem(
        for channel: CachedChannel, watchProgress: Double? = nil, store: RailArtworkStore? = nil,
        backdropURL: String? = nil
    ) -> CatalogItem {
        let sourceName = channel.sourceID.flatMap { sourceNamesByID[$0] } ?? ""
        let resolvedStore = store ?? artworkStore
        return CatalogItemMapping.catalogItem(
            for: channel,
            sourceName: sourceName,
            posterURL: resolvedStore?.posterURL(for: channel),
            watchProgress: watchProgress,
            backdropURL: backdropURL ?? resolvedStore?.backdropURL(for: channel)
        )
    }

    /// Episoden-Karte (B-213): Titel kommt aus dem Snapshot (`displayTitle`, bereits die
    /// kombinierte Form „Serie — Episode"), Artwork cache-only über den mitgeführten
    /// Serientitel (`episodeSeriesTitle`) — siehe `RailArtworkStore.posterURL(seriesTitle:)`.
    /// `store` explizit wie `catalogItem(for:)` (B-472 Phase 2).
    func catalogItem(
        forEpisode row: WatchProgress, watchProgress: Double?, store: RailArtworkStore? = nil,
        cachedChannel: CachedChannel? = nil, resolvedSeriesTitle: String? = nil
    ) -> CatalogItem {
        let resolvedStore = store ?? artworkStore
        let storedTitle = row.displayTitle ?? cachedChannel?.name ?? row.streamID
        let tmdbPoster: String?
        // B-584: M3U-Episoden tragen keinen `episodeSeriesTitle` — dann gilt der aus dem
        // Verzeichnis nachgeschlagene Name (`resolvingSeriesTitles`).
        if let seriesTitle = row.episodeSeriesTitle ?? resolvedSeriesTitle {
            // B-584 (Gerätetest 2026-07-27): OHNE `providerPosterURL`. Das Logo einer M3U-Episode
            // ist häufig ein Folgen-Still, kein Serien-Cover — als Provider-Poster übergeben,
            // verwarf `posterURL(seriesTitle:)` den gecachten TMDB-Treffer („der Anbieter hat ja
            // schon ein Bild") und die Karte fiel auf ebendieses Still zurück. Die Rail LÄDT das
            // Serienposter bereits ohne dieses Argument (`HomeScreen+RailData`), nur das Anzeigen
            // fragte es anders ab als das Laden. Dieselbe Entscheidung wie B-544 für die
            // Serien-Karten des Grids — deshalb hatte dieselbe Serie dort ein Poster und hier nicht.
            tmdbPoster = resolvedStore?.posterURL(seriesTitle: seriesTitle)
        } else if let cachedChannel {
            tmdbPoster = resolvedStore?.posterURL(for: cachedChannel)
        } else {
            tmdbPoster = nil
        }
        let posterURL = tmdbPoster ?? cachedChannel?.logoURL
        let title = EpisodeDisplayTitle.continueCardTitle(
            storedDisplayTitle: storedTitle, seriesTitle: row.episodeSeriesTitle
        )
        return CatalogItemMapping.catalogItem(
            episodeStreamID: row.streamID, sourceID: row.sourceID, title: title,
            posterURL: posterURL, watchProgress: watchProgress
        )
    }

}

/// Die Karte einer Zeile samt ihrer Serien-Identität (nur Folgen), Ergebnis von `continueEmission`.
struct ContinueEmission {
    let entry: ContinueWatchingEntry
    let seriesIdentity: ContinueWatchingSeriesIdentity?
}

// Die Weiterschauen-Modelltypen (`ContinueWatchingEntry`, `ProgressKey`, `HomeCard`,
// `HomeCardTarget`) sowie `HomeRail` (inkl. `HomeOverviewTarget`/`DiscoverGroupTarget`/
// `HomeRailHeader`, B-442/B-443) leben in `HomeScreen+RailHeaders.swift` — file_length-Cap
// dieser Datei (T-007).
