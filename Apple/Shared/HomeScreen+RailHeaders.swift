import SwiftUI
import IPTVModels
import IPTVDesignSystem
import IPTVSync

// Antippbare Reihen-Überschriften (B-442/B-443): Ziel-Typen (`HomeRail.header`) + die
// `HomeContent`-Navigations-Helfer, die daraus die passende Übersicht bzw. das Gruppen-Grid
// bauen — ausgelagert aus `HomeScreen.swift`/`HomeScreen+ContinueWatching.swift`, damit weder
// Struct-Body noch Datei die SwiftLint-Schwellen reißen (T-007-Muster). Rein strukturelle
// Aufteilung, keine Verhaltensänderung.

// MARK: - Gebündelter Kanal-Join (B-472)

/// Schlüssel des gebündelten Kanal-Joins (B-472) — dieselbe Identität wie `cardIdentity`
/// (Quelle + Art + streamID). Lebt hier statt in `HomeScreen+ContinueWatching.swift`
/// (file_length-Cap dort, T-007-Muster dieser Datei).
struct ChannelLookupKey: Hashable {
    let streamID: String
    let sourceID: UUID
    let kindRawValue: String
}

/// Ergebnis eines gebündelten Kanal-Joins: sichtbare Zeilen für die Anzeige und die kleine
/// Teilmenge von Schlüsseln, deren Cache-Treffer ausschließlich per Anbieter-Marker verborgen
/// sind. So kann Weiterschauen den B-213-Episoden-Snapshot sicher auslassen, ohne pro Karte eine
/// zusätzliche Datenbankabfrage zu erzeugen.
struct ChannelLookupResult {
    let visible: [ChannelLookupKey: CachedChannel]
    let sourceHiddenKeys: Set<ChannelLookupKey>
}

extension HomeContent {
    func presentEpisodeStart(_ target: EpisodeResumeTarget, progress: WatchProgress) {
        if PlaybackStartDecision.requiresChoice(
            positionSeconds: progress.positionSeconds,
            durationSeconds: progress.durationSeconds,
            finished: progress.finished
        ) {
            pendingEpisodeStartChoice = target
            isShowingEpisodeStartChoice = true
        } else {
            episodeResumeTarget = target
        }
    }

    func startPendingEpisode(resumePolicy: PlaybackResumePolicy) {
        guard let target = pendingEpisodeStartChoice else { return }
        // Zweite Schreibstelle der Bühne (B-979 PR 3): Ein Ziel der Serien-Folien startet nur, wenn sein Auftrag noch aktuell
        // ist und sein Kontext gilt. „Weiterschauen“ (kein Auftrag) läuft unverändert.
        let stageVerdict = settleStageChoice()
        pendingEpisodeStartChoice = nil
        if stageVerdict == false { return }
        let started = EpisodeResumeTarget(item: target.item, source: target.source, resumePolicy: resumePolicy)
        #if DEBUG
        if let probe = StageSeriesPlayProbe.started[sceneID] {
            probe(started.item.streamID, started.resumePolicy)
            return
        }
        #endif
        episodeResumeTarget = started
    }

    /// Bündelt die Kanal-Lookups der Home-Joins (B-472): EINE `IN`-Abfrage je (Quelle, Art)-
    /// Bucket (`CachedChannelLookup`) statt einer Punktabfrage pro Zeile — zusammen mit dem
    /// neuen Composite-Index der eigentliche Performance-Fix (Spike 2026-07-14, Befund A×B).
    /// Erste Zeile je Schlüssel gewinnt (entspricht dem früheren `fetchLimit 1`-„erster Treffer").
    ///
    /// **`locks` ist Pflicht (B-876 PR 7b):** Das Sperr-Urteil fällt im Nachschlag selbst, in derselben
    /// Klammer wie die Zeilen. Eine gesperrte Zeile fehlt im Ergebnis — sie gilt weder als sichtbar
    /// noch als anbieterseitig ausgeblendet. Ein Lesefehler unter greifender Sperre lässt die Bucket-
    /// Zeilen aus (fail-closed); ohne greifende Sperre bleibt es bei der Komfort-Politik.
    func channelIndex(keys: [ChannelLookupKey], locks: ContentLockSnapshot) -> [ChannelLookupKey: CachedChannel] {
        channelLookupResult(keys: keys, locks: locks).visible
    }

    /// Wie `channelIndex(keys:)`, behält zusätzlich aber die ausschließlich per Anbieter-Marker
    /// ausgeblendeten Schlüssel bei. Dies ist für den B-213-Episoden-Fallback nötig: dort kann
    /// ein gespeicherter Titel sonst einen fehlenden Kanal-Join absichtlich überbrücken.
    func channelLookupResult(keys: [ChannelLookupKey], locks: ContentLockSnapshot) -> ChannelLookupResult {
        struct Bucket: Hashable {
            let sourceID: UUID
            let kindRawValue: String
        }
        var buckets: [Bucket: [String]] = [:]
        for key in keys {
            buckets[Bucket(sourceID: key.sourceID, kindRawValue: key.kindRawValue), default: []]
                .append(key.streamID)
        }
        var index: [ChannelLookupKey: CachedChannel] = [:]
        var sourceHiddenKeys = Set<ChannelLookupKey>()
        for (bucket, streamIDs) in buckets {
            let kind = ChannelKind(rawValue: bucket.kindRawValue) ?? .live
            for channel in (try? CachedChannelLookup.channels(
                in: modelContext,
                streamIDs: streamIDs,
                sourceID: bucket.sourceID,
                kind: kind,
                locks: locks,
                includingSourceHidden: true
            )) ?? [] {
                let key = ChannelLookupKey(
                    streamID: channel.streamID, sourceID: bucket.sourceID, kindRawValue: bucket.kindRawValue
                )
                if ChannelGroupVisibility.isVisibleGroupTitle(channel.groupTitle) {
                    if index[key] == nil { index[key] = channel }
                    sourceHiddenKeys.remove(key)
                } else if index[key] == nil {
                    sourceHiddenKeys.insert(key)
                }
            }
        }
        return ChannelLookupResult(visible: index, sourceHiddenKeys: sourceHiddenKeys)
    }
}

// MARK: - Ziel-Typen

/// Ziel eines Weiterschauen-/Favoriten-Überschrift-Taps — öffnet die art-gemischte, quellen-
/// gescopte Übersicht (`HomeRailOverviewScreen`) mit ALLEN Karten der Rail statt nur des
/// sichtbaren Ausschnitts.
enum HomeOverviewTarget: String, Identifiable {
    case continueWatching
    case favorites

    var id: String { rawValue }
}

/// Ziel eines Entdecken-Überschrift-Taps — navigiert exakt wie ein Tap in der Filme-/Serien-
/// Gruppenliste (`CatalogGridScreen.groupDestination`) zum selben Gruppen-Grid.
struct DiscoverGroupTarget: Identifiable, Hashable {
    let sourceID: UUID
    let groupTitle: String?
    let kind: ChannelKind

    var id: String { "\(sourceID)|\(kind.rawValue)|\(groupTitle ?? "-")" }
}

/// Vereint beide Ziel-Arten für `HomeRail.header` — `HomeContent.railStrip(for:)` leitet daraus
/// die Aktion der „Alle anzeigen“-Kachel ab (`seeAllAction(for:)`).
enum HomeRailHeader {
    case overview(HomeOverviewTarget)
    case discoverGroup(DiscoverGroupTarget)
}

struct HomeRail: Identifiable {
    /// Stabile ID der Weiterschauen-Rail — steuert das „Entfernen"-Kontextmenü (B-436). Zentral,
    /// damit Bau-Stelle (`homeRails`) und Rail-Verzweigung (`HomeScreen.railStrip`) nicht driften.
    static let continueRailID = "continue"
    /// Stabile ID der Favoriten-Rail (B-442/B-443: Lookup der Übersichts-Karten in `HomeContent`).
    static let favoritesRailID = "favorites"

    let id: String
    let label: String
    /// `var` (B-481): der gezielte Poster-Refresh ersetzt einzelne `cards[c].item` in-place.
    var cards: [HomeCard]
    /// Ziel der Reihenübersicht (B-442/B-443), seit B-965 geöffnet über die „Alle anzeigen“-Kachel
    /// am Reihenende: `nil` = keine Kachel. Entdecken/Weiterschauen/Favoriten setzen dies jeweils
    /// beim Bau (`homeRails`/`discoverRails`).
    let header: HomeRailHeader?

    /// Titel und Quell-Kategorie der Überschrift (B-965).
    var labelParts: RailLabelParts { RailLabelParts(label: label) }
}

// MARK: - Weiterschauen-Modelltypen
//
// Aus `HomeScreen+ContinueWatching.swift` hierher verschoben (CINÉ-Redesign, B-460 Phase 2) —
// die zusätzliche `caption`-Unterschrift hätte dort die file_length-Schwelle gerissen (T-007-Muster).

/// Weiterschauen-Eintrag: entweder ein gecachter Kanal (Live/VOD, Normalfall) oder eine
/// Serien-Episode (B-213/B-495: mit oder ohne Snapshot-Titel; M3U cached Episoden oft ohne
/// `displayTitle`, der Kanal-Join liefert dann `cachedChannel` für Titel/Gruppe/Artwork).
/// `remainingText` (CINÉ-Redesign, B-460 Phase 2): vorberechnete „Noch X Min"-Unterschrift aus
/// den `WatchProgress`-Rohwerten (`remainingMinutesCaption`) — `nil`, wenn die Dauer unbekannt ist.
enum ContinueWatchingEntry {
    case channel(channel: CachedChannel, progress: Double?, remainingText: String?)
    /// `seriesTitle`: nachgeschlagener Serienname für Episoden ohne `episodeSeriesTitle` (B-584,
    /// M3U-Fall) — `nil`, wenn keiner zu ermitteln war.
    case episode(
        row: WatchProgress, cachedChannel: CachedChannel?, progress: Double?, remainingText: String?,
        seriesTitle: String?
    )
}

/// Weiterschauen-Identität = streamID+Quelle+Kind (dieselben Lektionen wie bei Favoriten).
struct ProgressKey: Hashable {
    let streamID: String
    let sourceID: UUID
    let kindRawValue: String
}

/// Karte = Ziel + Anzeige-Wert nebeneinander: die Auswahl liefert
/// direkt das Ziel zurück — kein Rück-Lookup über generierte Anzeige-IDs mehr. `id` ist die
/// persistente Identität (Quelle+Art+StreamID) für die ForEach-Stabilität. `target` trägt
/// entweder einen echten Kanal ODER (B-213) eine Episoden-Fortschrittszeile ohne Cache-Eintrag.
struct HomeCard: Identifiable {
    let id: String
    let target: HomeCardTarget
    /// `var` (B-481): gezielter Poster-Refresh ersetzt nur `item` (siehe `applyResolvedPoster`).
    ///
    /// **Schreibzugriffe von außen** (Poster-Refresh, Szenenbild-Zustellung) werden Feld für Feld in die undekorierte
    /// Basis (`episodeBase`) gespiegelt, sofern die Karte eine hat — sonst ginge ihre Änderung bei der nächsten
    /// Neu-Auswertung der Folgenbilder verloren.
    var item: CatalogItem {
        didSet { mirrorExternalChange(from: oldValue) }
    }
    /// **Die undekorierte Karte** einer Weiterschauen-Folge (B-902 PR 5b): `item` vor den Folgenbildern.
    /// Die Bildplätze der Karte sind eine **reine Funktion von (Basis, aktuellem Ergebnis)**
    /// (`ContinueEpisodeArtworkPlan.attaching`) — nie wird eine bereits dekorierte Karte weiter dekoriert. `nil`, solange
    /// die Karte nie dekoriert wurde.
    private(set) var episodeBase: CatalogItem?
    private var isDecorating = false
    /// Unterschrift unter dem Poster (CINÉ-Redesign, B-460 Phase 2 — Screen 3a): nur die
    /// Weiterschauen-Rail setzt sie („Noch X Min"); Favoriten/Entdecken bleiben ohne.
    var caption: String?
    /// **B-584** — Serienname, unter dem das Poster dieser Karte im Artwork-Cache liegt.
    /// Nötig, weil `posterKey(for:)` die Karte beim EINTREFFEN eines Posters wiederfinden muss
    /// (`applyResolvedPoster`) und der Titel bei M3U-Episoden NICHT am `WatchProgress` steht,
    /// sondern erst nachgeschlagen wird (`resolvingSeriesTitles`). Ohne ihn blieb die Karte beim
    /// Folgen-Still stehen, bis ein vollständiger Neuaufbau den inzwischen warmen Cache las —
    /// am Gerät sichtbar als „Poster erst nach dem Umweg über die Übersicht".
    var posterSeriesTitle: String?
    /// **B-783** — die Anbieter-Wertung dieser Karte als fertiger Anzeigetext, `nil` = kein
    /// Abzeichen.
    ///
    /// **Im Schnappschuss und nicht im View-Body erfragt.** Die Startseite liest seit B-472 nur
    /// noch fertige Kartendaten. Seit B-822 PR 5a-2 steht die Wertung in der Katalogzeile und wird
    /// beim Kartenbau mitgegeben — es gibt keinen späteren Nachschlag und keine Zustellung mehr.
    var ratingText: String?
    /// **B-780 PR 3** — Rangziffer der Trend-Reihen (1…20), `nil` für jede andere Karte. Die
    /// Reihenfolge IST der Rang (`TrendingWeekSnapshot.movies`/`.series`), deshalb wird sie beim
    /// Kartenbau einmal festgehalten statt am Index der Reihe abgelesen.
    var rank: Int?

    init(
        id: String, target: HomeCardTarget, item: CatalogItem, caption: String? = nil,
        posterSeriesTitle: String? = nil, ratingText: String? = nil, rank: Int? = nil
    ) {
        self.id = id
        self.target = target
        self.item = item
        self.caption = caption
        self.posterSeriesTitle = posterSeriesTitle
        self.ratingText = ratingText
        self.rank = rank
    }

    /// Setzt `item` aus der **undekorierten Basis** neu zusammen: `transform` bekommt immer die Basis, nie das bisher
    /// dekorierte `item`.
    mutating func decorate(_ transform: (CatalogItem) -> CatalogItem) {
        let base = episodeBase ?? item
        episodeBase = base
        isDecorating = true
        item = transform(base)
        isDecorating = false
    }

    /// Ändert nur die **gezeigten** Bilder (B-972); die undekorierte Basis bleibt die des neuen Aufbaus.
    mutating func show(_ change: (inout CatalogItem) -> Void) {
        episodeBase = episodeBase ?? item
        isDecorating = true
        change(&item)
        isDecorating = false
    }

    private mutating func mirrorExternalChange(from old: CatalogItem) {
        guard !isDecorating, var base = episodeBase else { return }
        if item.posterURLString != old.posterURLString || item.posterIsArtwork != old.posterIsArtwork {
            base.posterURLString = item.posterURLString
            base.posterIsArtwork = item.posterIsArtwork
        }
        if item.backdropURLString != old.backdropURLString { base.backdropURLString = item.backdropURLString }
        if item.providerBackdropURLString != old.providerBackdropURLString {
            base.providerBackdropURLString = item.providerBackdropURLString
        }
        episodeBase = base
    }
}

enum HomeCardTarget {
    case channel(CachedChannel)
    case episode(WatchProgress)
    /// B-463: M3U-Serienfavorit — die Karte repräsentiert eine SERIE (Verzeichnis-Snapshot),
    /// Tap führt zum Seriendetail (kein Kanal-Datensatz, kein Direct-Play).
    case series(CachedSeriesSnapshot)
    /// **B-780 PR 3** — Trend-Karte („Diese Woche im Trend"): trägt den TMDB-Eintrag selbst, kein
    /// Kanal-Datensatz. Ob sie auf einen Katalogtitel, ein Auswahlblatt oder die reine TMDB-Seite
    /// führt, entscheidet `TrendingSelectionRouting` erst beim Tippen (`HomeScreen+Trending.swift`).
    case trending(TrendingCardRef)

    /// B-602: Datum der Karte, sofern es eines gibt — Grundlage der „NEU"-Markierung. Kein
    /// zusätzlicher Zugriff: Der Datensatz steckt bereits in der Karte.
    ///
    /// **Seit B-708 auch bei M3U-Quellen belegt:** Wo der Anbieter kein Einstelldatum liefert,
    /// zählt der eigene Erst-Sichtungs-Zeitpunkt. Die Regel dahinter liegt am Modell
    /// (`newBadgeDate`), nicht hier — sie wird an sieben Bildschirmen gebraucht.
    ///
    /// **Serien tragen seit B-726 ein eigenes Datum.** Vorher stand hier „ein M3U-Serienverzeichnis
    /// hat naturgemäß keins" — das war richtig, solange das Verzeichnis keinen Stempel kannte, und
    /// wurde mit B-726 stillschweigend falsch. Genau daran hing der Fund: Die Rasterkarte las den
    /// neuen Wert direkt, diese geteilte Lesart nicht — das Abzeichen wäre auf Startseite, Suche und
    /// Favoriten unsichtbar geblieben, obwohl der Wert im Schnappschuss steckte.
    ///
    /// Eine Weiterschauen-Karte (`episode`) bleibt bewusst unmarkiert: Sie zeigt keinen Zugang,
    /// sondern den eigenen Fortschritt.
    var newBadgeDate: Date? {
        switch self {
        case .channel(let channel): channel.newBadgeDate
        case .series(let series): series.newBadgeDate
        case .episode: nil
        // B-780 PR 3: Trend-Karten tragen nie NEU (kein Einstelldatum) — die Kachelecke oben
        // links gehört dort der Rangziffer (Design-Entscheid, „oben links ist auf Trend-Karten
        // frei").
        case .trending: nil
        }
    }
}

// MARK: - Navigations-Helfer (`HomeContent`)

extension HomeContent {
    #if !os(tvOS)
    /// Hero-Banner eines Slides — aus dem `HomeScreen`-Body ausgelagert (SwiftLint-Schwelle).
    /// B-462: „NEU"-Badge nur bei ehrlichem Provider-Datum (Xtream `added`); M3U hat keins
    /// und zeigt nie ein Badge (Produktentscheid 2026-07-16).
    ///
    /// B-974 (Nutzerentscheid 2026-12-17): Der Infoblock trägt dieselben Elemente wie der Detailkopf, samt
    /// „Abspielen“; die Werte liegen fertig an der Folie (`HeroStageFields`). Ein Tipp neben den Knopf öffnet die
    /// Details (B-499). Nur iOS/iPadOS; die Apple TV hat `TVHomeHeroStage`.
    func heroBanner(
        for slide: HeroSlide, in slides: [HeroSlide], metrics: HomeStageMetrics, hold: @escaping (UUID, Bool) -> Void
    ) -> some View {
        let store = artworkLoaderProvider.sharedArtworkStore
        let drawn = drawnSlide(slide) { metrics.imageRequest(for: $0, isUnavailable: store.isPosterUnavailable) != nil }
        return HeroBannerView(
            item: drawn.item,
            metrics: metrics,
            showsNewBadge: HeroNewBadgeDecision.isNew(addedAt: slide.content.newBadgeDate),
            meta: drawn.stageMeta,
            ratings: drawn.stageRatings(currentGeneration: mdblistKeyGeneration),
            // B-889-Rückfall: Der Speicher ist beobachtet — meldet die Bühne ein totes Bild, rechnet sie
            // neu und zeigt das nächste der Kette.
            isImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.isPosterUnavailable($0) },
            onImageUnavailable: { artworkLoaderProvider.sharedArtworkStore.markPosterUnavailable($0, kind: $1) },
            onTap: { openHeroSlideDetails(slide) },
            actions: {
                HomeStagePlayButton(
                    slide: slide, slides: slides, controls: metrics.controls,
                    isPlayerClosed: selectedChannel == nil && episodeResumeTarget == nil,
                    onPlay: { playHeroSlide($0, resumePolicy: $1, hold: hold) },
                    onHold: hold
                )
            }
        )
        // Eine andere Folie auf der Bühne beendet den Serien-Auftrag der bisherigen (B-979 PR 3).
        .onChange(of: slide.id) { _, id in stageSeriesPlayer.slideShown(id) }
        // Beim Erscheinen (auch nach dem Besuch einer Detailseite) und bei einem Wechsel des MDBList-Schlüssels den
        // gespeicherten Stand neu lesen; nach dem Trennen verschwinden die Fremdwertungen sofort. Kein Netz.
        .task(id: mdblistKeyGeneration) {
            await reresolveHeroSlides(store: artworkLoaderProvider.sharedArtworkStore)
            guard !Task.isCancelled else { return }
            stageDisplay.finishReread(latest: adoptingDetailTitles(shownRailData.heroSlides))
        }
        // B-972: Die erste Folie schon unter der Startanimation. Deren Ende ändert diesen Auslöser nicht, der Lauf geht
        // weiter; der Lauf der sichtbaren Folie darunter wartet auf ihn und wiederholt, was ihm nicht gelang.
        .task(id: HomeStageEnrichmentTrigger(
            slideID: slide.id, keyGeneration: mdblistKeyGeneration, isActive: mayLoadShownSlide(slide.id)
        )) {
            guard !isStageActive, mayLoadShownSlide(slide.id) else { return }
            await enrichSlide(slide, occasion: .underLaunchAnimation)
        }
        // B-974 Teil 2: Laufzeit, FSK und Wertungen für die sichtbare Folie nachladen, danach (B-972) für die nächste.
        .task(id: HomeStageEnrichmentTrigger(
            slideID: slide.id, keyGeneration: mdblistKeyGeneration, isActive: isStageActive
        )) {
            guard isStageActive else { return }
            await enrichSlide(slide, occasion: .shown)
            await enrichNextSlide(after: slide.id)
        }
    }
    #endif

    /// Die Folie, wie sie auf der Bühne steht (B-972, `HomeStageDisplay`).
    func drawnSlide(_ slide: HeroSlide, showsImage: (CatalogItem) -> Bool) -> HeroSlide {
        stageDisplay.draw(
            slide, isHeld: holdsShownCards, ratingsGeneration: mdblistKeyGeneration, showsImage: showsImage
        )
    }

    /// Leitet aus `HomeRail.header` die Aktion der „Alle anzeigen“-Kachel ab (B-965) — setzt je
    /// Ziel-Art das passende Wert-Ziel (B-442/B-443).
    func seeAllAction(for header: HomeRailHeader?) -> (() -> Void)? {
        guard let header else { return nil }
        return {
            switch header {
            case .overview(let target):
                overviewTarget = target
            case .discoverGroup(let target):
                discoverGroupTarget = target
            }
        }
    }

    /// Weiterschauen-/Favoriten-Übersicht (B-442/B-443): Karten werden hier beim (seltenen)
    /// Öffnen frisch gebaut — bewusst NICHT aus dem gedeckelten `railData`-Reihen-Snapshot
    /// (B-472 Phase 2), damit die Favoriten-Übersicht ALLE Favoriten zeigt, während die
    /// Start-Reihe nur `favoritesRailLimit` rendert.
    @ViewBuilder
    func overviewDestination(for target: HomeOverviewTarget) -> some View {
        switch target {
        case .continueWatching:
            HomeRailOverviewScreen(
                title: String(localized: "Weiterschauen"),
                cards: continueOverviewCards,
                onSelect: { card in select(card) },
                menu: { card in
                    Button(role: .destructive) {
                        hideFromContinueWatching(card)
                    } label: {
                        Label("Aus Weiterschauen entfernen", systemImage: "eye.slash")
                    }
                }
            )
        case .favorites:
            HomeRailOverviewScreen(
                title: String(localized: "Favoriten"),
                cards: favoriteOverviewCards,
                showsNewBadge: { HeroNewBadgeDecision.isNew(addedAt: $0.target.newBadgeDate) },
                onSelect: { card in select(card) }
            )
        }
    }

    /// Entdecken-Übersicht (B-443): navigiert exakt wie `CatalogGridScreen.groupDestination`
    /// zum selben Gruppen-Grid — M3U-Serien zum Serien-Verzeichnis (B-425), sonst zum Kanal-Grid.
    /// `channelCount: nil` (B-533 ② Task 3): `DiscoverGroupTarget` trägt keinen Gesamtzähler —
    /// der tvOS-Header blendet die Zähler-Zeile dann aus, statt eine unvollständige Zahl zu zeigen.
    @ViewBuilder
    func discoverGroupDestination(for target: DiscoverGroupTarget) -> some View {
        if target.kind == .series, sourceKind(for: target.sourceID) == .m3uURL {
            SeriesGroupGridScreen(sourceID: target.sourceID, groupTitle: target.groupTitle, channelCount: nil)
        } else {
            CatalogGroupGridScreen(
                sourceID: target.sourceID, groupTitle: target.groupTitle, kind: target.kind, channelCount: nil
            )
        }
    }

    func sourceKind(for sourceID: UUID) -> SourceKind? {
        sources.first(where: { $0.id == sourceID })?.kind
    }
}

// MARK: - Rail-Streifen (B-595)

/// Verschoben aus `HomeScreen.swift` (B-595): Die Datei überschritt zwei SwiftLint-Grenzen.
/// Reine Verschiebung, kein Verhaltensunterschied — die Methode war bereits dateiübergreifend
/// sichtbar und ruft ausschließlich Member auf, die ohnehin in anderen Dateien liegen.
extension HomeContent {
    /// Nur die Weiterschauen-Rail (id `continue`) bekommt das „Entfernen"-Kontextmenü (B-436) —
    /// alle anderen Rails (Favoriten, Entdecken) rendern über den menü-losen Init unverändert.
    /// Die beiden Zweige liefern verschiedene `Menu`-Typen; `@ViewBuilder` fasst sie zusammen.
    /// `onSeeAll` (B-442/B-443/B-965) kommt aus `rail.header` — `nil` (Trend-Reihen) heißt: keine
    /// „Alle anzeigen“-Kachel. Nicht `private` (B-533 ①, SE-0169-Hinweis wie
    /// andernorts) — `tvContentStack` rendert Rails seit Task 3 über eigene
    /// Custom-Views, nicht mehr über diese Methode.
    @ViewBuilder
    func railStrip(for rail: HomeRail, leadingInset: CGFloat, trailingInset: CGFloat) -> some View {
        let onSeeAll = seeAllAction(for: rail.header)
        let labelParts = rail.labelParts
        if rail.id == HomeRail.continueRailID {
            // B-898 R3 (A9): Weiterschauen als Querkarten mit Fortschritt und „Noch 31 Min“. Ohne
            // Querbild steht das Plakat eingepasst auf der Fläche, ohne beides die Titelfläche
            // (`LandscapeCardImagePlan`). Karten, Rand und Abstände kommen aus dem Raster.
            ContentRailStrip(
                label: labelParts.title, subtitle: labelParts.subtitle, entries: rail.cards,
                kind: .landscape,
                grid: layoutMetrics.grid,
                // B-602: Weiterschauen bleibt bewusst OHNE Markierung — dort geht es
                // ums Fortsetzen, nicht um Neuheit.
                item: { $0.item }, onSelect: { card in select(card) },
                onSeeAll: onSeeAll,
                caption: { $0.caption },
                menu: { card in
                    Button(role: .destructive) {
                        hideFromContinueWatching(card)
                    } label: {
                        Label("Aus Weiterschauen entfernen", systemImage: "eye.slash")
                    }
                }
            )
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
        } else {
            ContentRailStrip(
                label: labelParts.title, subtitle: labelParts.subtitle, entries: rail.cards,
                grid: layoutMetrics.grid,
                hidesCardTitle: true,
                showsNewBadge: { HeroNewBadgeDecision.isNew(addedAt: $0.target.newBadgeDate) },
                // B-783: Wertungs-Abzeichen auch auf der Startseite (Nutzerentscheid 2026-09-04).
                ratingText: { $0.ratingText },
                // B-780 PR 3: Rangziffer der Trend-Reihen — `nil` für jede andere Karte dieses
                // Zweigs (Favoriten/Entdecken), keine sichtbare Änderung dort.
                rankText: { $0.rank.map(String.init) },
                item: { $0.item }, onSelect: { card in select(card) },
                onPosterUnavailable: { railPosterFailed($1, kind: $2, card: $0, railID: rail.id) },
                onSeeAll: onSeeAll
            )
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
        }
    }
}
