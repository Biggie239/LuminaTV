import Foundation
import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync

// B-780 PR 3, seit B-902 PR 6: Trend-Reihen („Diese Woche im Trend") aus den TMDB-Wochenlisten.
//
// Bündelt in EINER Datei (Befund G des Plans: höchstens zwei neue App-Dateien über beide PRs):
// - `TrendingRailStore` — app-weiter Sitzungsspeicher (Lader, Datei, Abgleich-Memo, `revision`).
// - Reihenbau + Tor (`HomeContent`-Erweiterung, aufgerufen aus `rebuildRails`).
// - Routing der Tap-Ausgänge (Treffer/Mehrfachtreffer) inkl. Dialog-Zustand.
// - `TrendingSelectionRouting`: die reine Entscheidungsfunktion dahinter, ohne View/Store —
//   getestet in `TrendingSelectionRoutingHostedTests`.
// Was NICHT hier hineingehört: Netz-/Datei-/Abgleich-Logik selbst — die lebt im Paket
// (`TMDBTrendingListLoader`, `TrendingListFileStore`, `TrendingCatalogResolver`, IPTVMetadata/IPTVSync).

// MARK: - Karten-Referenz

/// Was eine Karte über sich selbst weiß — bewusst OHNE die volle Liste (die läge sonst bis zu
/// 20-fach dupliziert in den Karten einer Reihe). Der Store hält die aktuell gültige Liste selbst und
/// schlägt bei Bedarf (Tap) gegen SEINE eigene, garantiert dazu passende Kopie nach.
struct TrendingCardRef: Sendable {
    let entry: TrendingEntry
    let mediaType: TitleMediaType
    let sourceID: UUID
}

// MARK: - App-weiter Sitzungsspeicher

/// **App-weiter Sitzungsspeicher der Trend-Reihen** (B-780 PR 3, TMDB-Wochenlisten seit B-902 PR 6) —
/// Vorbild `DetailMetadataStore`/`ArtworkLoaderProvider`: ein Besitzer, über `.environment` gereicht,
/// in `AppBootstrapView` neben `DetailMetadataStore` erzeugt.
///
/// **Drei Zusagen, die den drei größten Risiken des Plans begegnen:**
/// 1. **Der Abgleich läuft je (Quelle, Katalogstand, Liste) höchstens einmal.** Das Memo lebt HIER
///    (app-weit), nicht in `HomeContent` — die wird bei jedem Quellenwechsel neu erzeugt
///    (`HomeScreen.swift: .id(HomePreparationID(...))`) und vergäße das Memo bei jedem Wechsel.
///    Seit B-826 überlebt der Abgleich auch den Neustart (`TrendingRailStore+Persistence`).
/// 2. **Der Netzabruf ist ein eigener Task dieses Stores**, kein Kind der aufrufenden `.task`
///    (die stirbt bei jedem Fortschritts-Tick, `rebuildRails` läuft alle zehn Sekunden während der
///    Wiedergabe). Erfolg erhöht `revision`, der nächste `railRebuildTaskID`-Tick sieht die Datei.
/// 3. **Ein Tipp vor Abschluss des Abgleichs wartet auf denselben laufenden Auftrag** statt einen
///    zweiten Scan auszulösen (Single-Flight je Memo-Schlüssel).
///
/// **Einmal pro Woche, im Hintergrund, nie leer überschrieben:** `refreshIfDue` stößt den Abruf an,
/// wenn keine frische Liste (< 7 Tage) vorliegt. Eine abgelaufene, aber noch anzeigbare Liste
/// (< 28 Tage, B-826 E1) bleibt sichtbar, bis ein Abruf gelingt — auch offline. Scheitert der Abruf
/// (Netz, 401, 429), bleibt die Datei auf der Platte unberührt; die einzige Bremse ist der Lader
/// (`TrendingAttemptStamp`: ein Lauf je Kalendertag nach Erfolg, 6 Stunden Pause nach Fehlschlag).
///
/// **Das Lese-Tor sitzt hier, nicht nur im Aufrufer** (B-826): Bei geschlossenem Tor lesen `cachedList`,
/// `refreshIfDue`, `warmResolutions` und `resolution` weder Datei noch Memo noch Katalog. Seit B-902
/// PR 6 ist es im Betrieb offen (TMDB ab Werk an); **eine gespeicherte Liste erscheint auch ohne
/// Zugangsmittel und offline**, ohne Schlüssel unterbleibt nur der Abruf (nichts wird verbucht).
@MainActor
@Observable
final class TrendingRailStore: AppResetQuiesceParticipating {
    let container: ModelContainer
    let fileStore: TrendingListFileStore
    let loader: TMDBTrendingListLoader
    /// Der gespeicherte Abgleich je Quelle (B-826).
    let matchStore: TrendingMatchFileStore

    /// Steigt nach jedem erfolgreichen Netzabruf UND nach jedem neu fertigen Abgleich —
    /// `HomeContent.railRebuildTaskID` beobachtet diesen Wert (`trendingRevision`) und stößt dadurch
    /// den nächsten Rail-Neuaufbau an.
    var revision = 0

    /// Durchgang-1-Cache: die zuletzt gelesene/geschriebene Datei, damit ein zweiter Aufruf
    /// binnen derselben Sitzung nicht erneut von der Platte liest.
    /// Jede Veröffentlichung einer anderen Liste zählt `listGeneration` (B-908 P4e-1), getrennt von `revision`.
    private(set) var cachedSnapshot: TrendingWeekSnapshot? {
        didSet {
            if cachedSnapshot?.fetchedAt != oldValue?.fetchedAt { listGeneration += 1 }
        }
    }
    private(set) var listGeneration = 0
    var refreshTask: Task<Void, Never>?
    /// Identität des Abruf-Platzes (B-827): Nur der eigene Lauf gibt `refreshTask` frei. Die Epoche
    /// taugt dafür nicht — auch `reconcile` zählt sie hoch, ohne den Platz freizugeben.
    var refreshRun = 0

    /// Schlüssel eines Abgleich-Laufs: Quelle, sichtbarer Katalogstand und `fetchedAt` der Liste.
    /// `catalogGeneration` ist `DetailCatalogGeneration.shared.current(for:)` — dieselbe, bereits
    /// vorhandene Zahl, die auch `DetailMetadataStore` zur Invalidierung nutzt; ein Import bumpt sie
    /// einmal je Quelle, das genügt, um einen veralteten Memo-Eintrag zu erkennen.
    struct MemoKey: Hashable {
        let sourceID: UUID
        let catalogGeneration: Int
        let fetchedAt: Date
    }

    /// Die Ergebnisse eines Abgleichs je Art, nach TMDB-Nummer. Titel ohne Treffer fehlen oder
    /// stehen als `.miss` darin — beide Lesarten meinen dasselbe.
    struct Matches: Sendable, Equatable {
        var movies: [Int: TrendingResolution] = [:]
        var series: [Int: TrendingResolution] = [:]
    }

    /// Deckel: die letzten vier Schlüssel bleiben, ältere fallen (Plan, Abschnitt 2 „Merken").
    static let memoCapacity = 4
    // Intern (nicht private): `TrendingRailStore+Persistence` räumt sie bei Reset und Quellenabgleich.
    var memoOrder: [MemoKey] = []
    var memo: [MemoKey: Matches] = [:]
    var warmTask: [MemoKey: Task<Void, Never>] = [:]
    /// Zählt App-Resets und Quellenabgleiche. Ein Abgleich, der vor einer Entwertung begann, merkt
    /// und schreibt nichts mehr.
    var epoch = 0
    var reconcileSequence = 0 // B-985: Zählt begonnene Abgleiche; nur der jüngste räumt nach dem Lesen.
    /// Das Lese-Tor (B-824/B-826): Vorgabe ist die Policy der App (`EnrichmentPolicy.standard`, offen).
    let isReadAllowed: () -> Bool
    /// Die Inhaltssprache, in der die Liste gilt; Vorgabe ist die der App (Tests stellen sie fest).
    let contentLanguage: () -> MetadataContentLanguage
    /// Liest den dauerhaften Katalog-Stand einer Art; Vorgabe ist der Produktionsweg.
    let readDurableState: (ModelContainer, UUID, ChannelKind) async throws -> CatalogDurableState
    /// Liest die gespeicherte Abgleich-Datei; Vorgabe ist der Dateispeicher selbst.
    let readStored: (TrendingMatchFileStore, UUID) async -> TrendingMatchFile?
    /// Der Katalog-Abgleich selbst; Vorgabe ist `TrendingCatalogResolver`. Wirft er, wird nichts
    /// veröffentlicht (E4: ganz oder gar nicht).
    let resolveCatalog: (ModelContainer, TrendingWeekSnapshot, UUID) async throws -> Matches
    /// Die Uhr des Abrufs; Vorgabe ist die Systemuhr (Tests stellen sie, B-828).
    let now: () -> Date

    init(
        container: ModelContainer, fileStore: TrendingListFileStore, loader: TMDBTrendingListLoader,
        matchStore: TrendingMatchFileStore,
        isReadAllowed: @escaping () -> Bool = { EnrichmentPolicy.standard.allowsBasicDetails },
        contentLanguage: @escaping () -> MetadataContentLanguage = { .current },
        readDurableState: @escaping (ModelContainer, UUID, ChannelKind) async throws -> CatalogDurableState = {
            try await CatalogDurableStateReader.read(modelContainer: $0, sourceID: $1, kind: $2)
        },
        readStored: @escaping (TrendingMatchFileStore, UUID) async -> TrendingMatchFile? =
            TrendingRailStore.storedMatchFile,
        resolveCatalog: @escaping (ModelContainer, TrendingWeekSnapshot, UUID) async throws -> Matches =
            TrendingRailStore.scanCatalog,
        now: @escaping () -> Date = { Date() }
    ) {
        self.container = container
        self.fileStore = fileStore
        self.loader = loader
        self.matchStore = matchStore
        self.isReadAllowed = isReadAllowed
        self.contentLanguage = contentLanguage
        self.readDurableState = readDurableState
        self.readStored = readStored
        self.resolveCatalog = resolveCatalog
        self.now = now
    }

    convenience init(container: ModelContainer) {
        let directory = (try? TrendingListFileStore.productionDirectoryURL())
            ?? FileManager.default.temporaryDirectory
                .appending(path: TrendingListFileStore.directoryName, directoryHint: .isDirectory)
        let matchDirectory = (try? TrendingMatchFileStore.productionDirectoryURL())
            ?? FileManager.default.temporaryDirectory
                .appending(path: TrendingMatchFileStore.directoryName, directoryHint: .isDirectory)
        self.init(
            container: container,
            fileStore: TrendingListFileStore(directoryURL: directory),
            loader: TMDBTrendingListLoader(makeAccess: TMDBAccessFactory.makeAccess),
            matchStore: TrendingMatchFileStore(directoryURL: matchDirectory)
        )
    }

    /// Die anzeigbare Liste — aus dem Speicher, sonst aus der Datei; `nil`, wenn es keine (mehr)
    /// gibt. „Anzeigbar" ist weiter als „frisch" (B-826 E1: `isDisplayable`, 28 Tage); ob ein Abruf
    /// fällig ist, beantwortet `refreshIfDue`. Bei geschlossenem Lese-Tor immer `nil`. Die Liste gilt
    /// nur in ihrer Inhaltssprache (lokale Titel): Nach einem Sprachwechsel gibt es keine anzeigbare
    /// Liste, bis der Wiederherstellungslauf des Laders (B-828) die neue geholt hat. Die Dateien der
    /// TMDB-Wochenliste von 1.1 und die frühere TheTVDB-Liste liegen unter anderen Namen und werden nie gelesen.
    func cachedList() async -> TrendingWeekSnapshot? {
        guard isReadAllowed() else { return nil }
        let language = contentLanguage().rawValue
        if let cachedSnapshot, cachedSnapshot.isDisplayable(for: language) {
            return cachedSnapshot
        }
        cachedSnapshot = await fileStore.read(contentLanguage: language)
        return cachedSnapshot
    }

    /// Stößt den Abruf genau dann an, wenn keine anzeigbare Liste vorliegt **oder** die vorliegende
    /// nicht mehr frisch ist (`isValid`, B-826 E1). Keine eigene Drossel: ein fälliger, aber vom
    /// Lader gesperrter Abruf endet dort ohne Netz. Bei geschlossenem Lese-Tor passiert nichts.
    func refreshIfDue() async {
        guard isReadAllowed() else { return }
        if let list = await cachedList(), list.isValid(for: contentLanguage().rawValue) {
            return
        }
        refreshIfNeeded()
    }

    /// Holt die Listen im Hintergrund nach (eigener Task, höchstens einer zugleich). Ohne Token
    /// passiert nichts. Ein Erfolg wird geschrieben und erhöht `revision`; ein Fehlschlag lässt die
    /// vorhandene Datei stehen und ändert nichts.
    ///
    /// **Reset-fest (B-827):** Epoche und Schreib-Ticket werden VOR dem Abruf festgehalten. Nach dem
    /// Abruf und unmittelbar vor Datei und Veröffentlichung gilt dieselbe Kontextprüfung wie beim
    /// Abgleich (`isCurrent`: Epoche, Reset-Sperre, Opt-in); bei Abweichung wird nichts geschrieben
    /// und nichts veröffentlicht. Die Sperre an der Schreibgrenze liegt im Dateispeicher.
    func refreshIfNeeded() {
        guard refreshTask == nil else { return }
        let startEpoch = epoch
        refreshRun &+= 1
        let run = refreshRun
        refreshTask = Task { [weak self] in
            guard let self else { return }
            await runRefresh(startEpoch: startEpoch)
            // Nach einem Reset gehört der Platz schon einem neueren Abruf (oder ist leer).
            if refreshRun == run { refreshTask = nil }
        }
    }

    private func runRefresh(startEpoch: Int) async {
        guard isCurrent(startEpoch) else { return }
        let ticket = await fileStore.currentTicket()
        // B-828: Ohne anzeigbare Liste sperrt „heute erfolgreich" den Lader nicht bis morgen.
        let hasList = await cachedList() != nil
        guard isCurrent(startEpoch) else { return }
        guard let fresh = await loader.fetch(now: now(), hasDisplayableList: hasList),
              isCurrent(startEpoch)
        else { return }
        // Ein Schreibfehler kostet nur den Neustart-Cache: die frische Liste gilt trotzdem.
        try? await fileStore.write(fresh, ticket: ticket)
        guard isCurrent(startEpoch) else { return }
        cachedSnapshot = fresh
        revision += 1
    }

    /// **Abgleich-Anstoß**: liefert das Ergebnis für (Quelle, Katalogstand, Liste) — aus dem Memo,
    /// aus der gespeicherten Datei oder per Katalog-Scan (`resolve`, siehe `+Persistence`). Ein zweiter
    /// Aufruf für denselben Schlüssel wartet auf den ersten (Single-Flight), statt neu zu scannen.
    /// Ein neu fertiger Abgleich erhöht `revision`: erst dann kennen die Reihen ihre Karten.
    func warmResolutions(sourceID: UUID, catalogGeneration: Int) async {
        guard isReadAllowed(), let list = cachedSnapshot else { return }
        let key = MemoKey(sourceID: sourceID, catalogGeneration: catalogGeneration, fetchedAt: list.fetchedAt)
        if memo[key] != nil { return }
        if let existing = warmTask[key] {
            await existing.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await resolve(list: list, key: key)
        }
        warmTask[key] = task
        await task.value
        warmTask[key] = nil
    }

    /// **Tap-Pfad** (Plan „Wo das schiefgehen kann" Nr. 8): liefert das Ergebnis für GENAU einen
    /// Eintrag — sofort, wenn bereits gemerkt, sonst nach Abschluss des (ggf. schon laufenden)
    /// Abgleichs. Nie ein zweiter Scan für denselben Schlüssel.
    func resolution(id: Int, mediaType: TitleMediaType, sourceID: UUID, catalogGeneration: Int) async -> TrendingResolution {
        guard isReadAllowed(), let list = cachedSnapshot else { return .miss }
        let key = MemoKey(sourceID: sourceID, catalogGeneration: catalogGeneration, fetchedAt: list.fetchedAt)
        if memo[key] == nil {
            await warmResolutions(sourceID: sourceID, catalogGeneration: catalogGeneration)
        }
        // Das Opt-in kann während des Wartens ausgeschaltet worden sein.
        guard isReadAllowed(), let entry = memo[key] else { return .miss }
        return (mediaType == .movie ? entry.movies[id] : entry.series[id]) ?? .miss
    }

    /// **Schon aufgelöste Treffer einer Art, in Rangfolge der Liste — ohne zu warten.** `nil` heißt:
    /// Für diesen Stand läuft noch kein fertiger Abgleich (der Aufrufer zeigt dann nichts; sobald er
    /// fertig ist, steigt `revision` und die Reihen werden neu gebaut).
    func memoizedMatches(
        in list: TrendingWeekSnapshot, mediaType: TitleMediaType, sourceID: UUID, catalogGeneration: Int
    ) -> [CatalogHeroTrendMatch]? {
        guard isReadAllowed() else { return nil }
        let key = MemoKey(sourceID: sourceID, catalogGeneration: catalogGeneration, fetchedAt: list.fetchedAt)
        guard let entry = memo[key] else { return nil }
        return Self.matches(of: entry, in: list, mediaType: mediaType)
    }

    /// **Alle aufgelösten Einträge einer Art, in Rangfolge der Liste** (B-782 PR 2) — für den
    /// Katalog-Kopf, der über **denselben** Abgleich und dasselbe Memo geht wie die Reihen.
    /// Fehltreffer fallen hier weg: Der Kopf zeigt ausschließlich Titel, die es in der aktiven
    /// Quelle wirklich gibt.
    ///
    /// **Der Stand wird ÜBERGEBEN, nicht nachgelesen**. Der Aufrufer hat
    /// seinen Memo-Schlüssel aus genau dieser Liste gebaut; läse diese Funktion `cachedSnapshot`
    /// selbst, könnte sie nach einem erfolgreichen Abruf gegen eine ANDERE Liste auflösen — und das
    /// Ergebnis landete beim Aufrufer unter dem alten Schlüssel.
    ///
    /// **`nil` heißt „der Stand hat sich gedreht", `[]` heißt „keine Treffer".** Geprüft wird VOR und
    /// NACH dem Warten — dazwischen liegt der Abgleich, und genau dort ist das Fenster.
    func resolvedEntries(
        matching list: TrendingWeekSnapshot,
        mediaType: TitleMediaType, sourceID: UUID, catalogGeneration: Int
    ) async -> [CatalogHeroTrendMatch]? {
        guard cachedSnapshot == list else { return nil }
        await warmResolutions(sourceID: sourceID, catalogGeneration: catalogGeneration)
        guard cachedSnapshot == list else { return nil }
        return memoizedMatches(
            in: list, mediaType: mediaType, sourceID: sourceID, catalogGeneration: catalogGeneration
        ) ?? []
    }

    private static func matches(
        of entry: Matches, in list: TrendingWeekSnapshot, mediaType: TitleMediaType
    ) -> [CatalogHeroTrendMatch] {
        let entries = mediaType == .movie ? list.movies : list.series
        let resolutions = mediaType == .movie ? entry.movies : entry.series
        return entries.compactMap { listEntry in
            guard let resolution = resolutions[listEntry.id], resolution != .miss else { return nil }
            return CatalogHeroTrendMatch(entry: listEntry, resolution: resolution)
        }
    }

    func store(_ entry: Matches, for key: MemoKey) {
        memo[key] = entry
        memoOrder.removeAll { $0 == key }
        memoOrder.append(key)
        while memoOrder.count > Self.memoCapacity {
            let dropped = memoOrder.removeFirst()
            memo[dropped] = nil
        }
    }
}

// MARK: - Reihenbau + Tor

/// Eine der beiden Reihen: Schalter, Kennung und Art. Die Überschrift steht an einer Stelle
/// (`HomeSectionLabel.title(for:)`) und ist mit dem Blatt „Startseite anpassen" wortgleich.
private struct PopularRailDefinition {
    let section: HomeSection
    let id: String
    let mediaType: TitleMediaType
}

extension HomeContent {
    /// Reihen je Art, höchstens so viele Karten (wie die frühere Wochenliste).
    static let popularRailLimit = 20

    /// **Tor:** TMDB ist ab Werk an (B-902 PR 6); ohne Liste weder Reihen noch ein Fehlerbild.
    /// Entdecken ist keine Vorbedingung: Beide Bereiche haben eigene Schalter (B-797-Gerätebefund).
    /// **Die Reihen lesen mit dem Sperr-Urteil** (B-876): `provenMatches` weist jede gemerkte Fassung
    /// unter dem heutigen Sperrstand neu nach.
    /// **Durchgang 1 wartet nie auf Netz und nie auf den Katalog-Abgleich:** Ist keine frische Liste
    /// da, wird ein Abruf angestoßen (eigener Task im Store, `refreshIfDue`); liegt noch kein fertiger Abgleich vor,
    /// bleiben die Reihen diese Runde leer. In beiden Fällen steigt `trendingRailStore.revision`, sobald
    /// es etwas zu zeigen gibt, und der nächste `railRebuildTaskID`-Tick baut die Reihen.
    func makeTrendingRailsIfGated(sourceID: UUID?, locks: ContentLockSnapshot) async -> [HomeRail] {
        guard let sourceID, EnrichmentPolicy.standard.allowsBasicDetails else { return [] }
        await trendingRailStore.refreshIfDue()
        guard let snapshot = await trendingRailStore.cachedList() else { return [] }
        return makeTrendingRails(from: snapshot, sourceID: sourceID, locks: locks)
    }

    private func makeTrendingRails(
        from snapshot: TrendingWeekSnapshot, sourceID: UUID, locks: ContentLockSnapshot
    ) -> [HomeRail] {
        // B-786 Teil 2: Die beiden Reihen sind einzeln abschaltbar. Der Aufrufer hat den Fall
        // „beide aus" schon vorher abgefangen — hier greift nur noch die einzelne Wahl.
        let versteckt = hiddenSections
        let generation = DetailCatalogGeneration.shared.current(for: sourceID)
        let definitions = [
            PopularRailDefinition(section: .trendingMovies, id: "trending-movies", mediaType: .movie),
            PopularRailDefinition(section: .trendingSeries, id: "trending-series", mediaType: .tv)
        ]
        return definitions.compactMap { definition in
            guard !versteckt.contains(definition.section),
                  let matches = trendingRailStore.memoizedMatches(
                      in: snapshot, mediaType: definition.mediaType, sourceID: sourceID,
                      catalogGeneration: generation
                  )
            else { return nil }
            let cards = trendingCards(
                matches: provenMatches(matches, sourceID: sourceID, locks: locks),
                mediaType: definition.mediaType, sourceID: sourceID
            )
            guard !cards.isEmpty else { return nil }
            // Kein Überschrift-Tap (Negativliste des Plans: keine Übersichtsseite, kein Chevron).
            return HomeRail(id: definition.id, label: HomeSectionLabel.title(for: definition.section), cards: cards, header: nil)
        }
    }

    /// **Nur Titel, die es in der aktiven Quelle gibt** — und zwar in einer Gruppe, die der Nutzer
    /// nicht ausgeblendet hat; sonst führte der Tipp ins Leere. Das Plakat kommt direkt aus der Liste
    /// (kein Nachschlag je Karte), das `CatalogItem` ohne `displayedTitle` (Plan Nr. 12: der
    /// Anbieter-Sanitizer würde einen echten Titel beschneiden können). Keine Rangziffer und keine
    /// Wertung: `score` summiert über die Lebenszeit und ist weder Platz noch Sternwert.
    private func trendingCards(
        matches: [CatalogHeroTrendMatch], mediaType: TitleMediaType, sourceID: UUID
    ) -> [HomeCard] {
        let policy = EnrichmentPolicy.standard
        let kind: CatalogKind = mediaType == .movie ? .film : .series
        let hiddenKeys = hiddenGroupKeys
        let groupKind: ChannelKind = mediaType == .movie ? .vod : .series
        let visible = matches.filter { match in
            TrendingSelectionRouting.hasVisibleVersion(match.resolution) { groupTitle in
                hiddenKeys.contains(HiddenGroupKey(
                    sourceID: sourceID, kind: groupKind, groupTitle: foldedGroupTitle(groupTitle)
                ))
            }
        }
        return visible.prefix(Self.popularRailLimit).map { match in
            HomeCard(
                id: Self.trendingCardID(mediaType: mediaType, entryID: match.entry.id),
                target: .trending(TrendingCardRef(entry: match.entry, mediaType: mediaType, sourceID: sourceID)),
                item: CatalogItemMapping.catalogItem(
                    trendingEntry: match.entry, kind: kind,
                    posterURL: policy.allowsArtwork ? match.entry.posterPath : nil
                ),
                ratingText: nil,
                rank: nil
            )
        }
    }

    /// Abgleich-Anstoß: läuft nebenläufig zur Bilderkette (`rebuildRails`). Erst der fertige Abgleich
    /// bringt die Karten auf den Schirm (`revision` steigt, die Reihen werden neu gebaut); ein Tipp
    /// vor Abschluss wartet auf denselben Auftrag (Single-Flight im Store).
    func warmTrendingResolutions(sourceID: UUID?) async {
        guard let sourceID, HomeSectionVisibility.allowsTrending(),
              EnrichmentPolicy.standard.allowsBasicDetails
        else { return }
        await trendingRailStore.warmResolutions(
            sourceID: sourceID, catalogGeneration: DetailCatalogGeneration.shared.current(for: sourceID)
        )
    }

    // MARK: - Auswahl (Tap-Routing)

    /// **Asynchron, zwei Wartepunkte** (Plan Abschnitt 6/8, B-908 P4e-1 §28.2): wartet ggf. auf den laufenden
    /// Abgleich und, bei mehreren Fassungen, auf den Leser des gruppierten Einstiegs.
    ///
    /// **Die Reservierung gehört dem Auslöser** (`trendingReservation`, nicht mehr einem `Bool`, das ein ersetzter
    /// Auftrag zurücksetzen konnte): Sie wird hier synchron genommen, das Ticket (Auftrag, Karte, Welt, Betriebsart)
    /// gleich mit. Der Auftrag trägt nur Werte und Hände, nie die Ansicht. Nach dem ersten Warten prüft das Ticket
    /// (`GroupedEntryRouting.mayApply`), dann werden Nachweis, Quelle und Ausblendungen **von jetzt** gelesen (K4);
    /// nach dem zweiten Warten prüft es noch einmal, und Ziel oder Blatt entstehen in einem synchronen Zug.
    func selectTrending(_ ref: TrendingCardRef) {
        guard movieTarget == nil, seriesTarget == nil, m3uSeriesTarget == nil, trendingChoice == nil else { return }
        guard sourcesByID[ref.sourceID] != nil else { return }
        let catalogGeneration = DetailCatalogGeneration.shared.current(for: ref.sourceID)
        let store = trendingRailStore
        let box = TrendingResolutionBox()
        // Die Karte wartet zuerst auf den Abgleich (erster Wartepunkt), danach liest der Leser (zweiter).
        GroupedEntryRouting.tap(
            entry: .afterFirstWait, isGrouping: TitleGroupingReadGate.isOpen && TitleGroupingUserSetting.isEnabled(),
            reserve: { trendingReservation.reserve() }, hands: trendingHands(ref: ref),
            flow: .init(
                immediate: {},
                first: {
                    box.value = await store.resolution(
                        id: ref.entry.id, mediaType: ref.mediaType, sourceID: ref.sourceID, catalogGeneration: catalogGeneration
                    )
                },
                base: { trendingBase(ref: ref, resolution: box.value ?? .miss) },
                landing: { trendingOutcome(ref: ref, landing: $0) },
                apply: { applyTrendingOutcome($0) }
            )
        )
    }

    /// Setzt genau eines der drei bestehenden Sprungziele bzw. den Dialog-Zustand — wiederverwendet
    /// für den direkten Treffer UND für die Wahl aus dem Auswahlblatt (`TrendingVersionChoice.outcome`
    /// ist bereits ein Einzelergebnis). `.miss` tut nichts: Die Karte entstand aus einem Treffer, und
    /// er ist erst zwischen Bau und Tipp verschwunden (Import, ausgeblendete Gruppe). Eine Seite
    /// „nicht in deiner Quelle" gibt es nicht — die Reihen zeigen nie Titel ohne Treffer.
    func applyTrendingOutcome(_ outcome: TrendingSelectionOutcome) {
        switch outcome {
        case .movie(let target): movieTarget = target
        case .xtreamSeries(let target): seriesTarget = target
        case .m3uSeries(let target): m3uSeriesTarget = target
        case .chooseVersion(let choices): trendingChoice = TrendingChoiceSheet(choices: choices)
        case .miss: break
        }
    }
}

// MARK: - Dialog-Präsentation (aus `HomeScreen.swift` ausgelagert, SwiftLint `type_body_length`)

extension View {
    /// Mehrfachtreffer-Auswahlblatt (Muster `PlaybackStartConfirmation`) — ein Knopf je Fassung mit
    /// dem rohen Katalognamen, nach Namen sortiert, plus Abbrechen. `onChoose` liefert die gewählte
    /// Fassung an den Aufrufer zurück, der sie über `applyTrendingOutcome` genauso behandelt wie einen
    /// direkten Treffer.
    func trendingSelectionPresentation(
        choice: Binding<TrendingChoiceSheet?>,
        onChoose: @escaping (TrendingVersionChoice) -> Void
    ) -> some View {
        self
            .confirmationDialog(
                "Welche Fassung?",
                isPresented: Binding(
                    get: { choice.wrappedValue != nil },
                    set: { isPresented in if !isPresented { choice.wrappedValue = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let sheet = choice.wrappedValue {
                    ForEach(sheet.choices) { versionChoice in
                        Button(versionChoice.displayName) {
                            onChoose(versionChoice)
                            choice.wrappedValue = nil
                        }
                    }
                }
                Button("Abbrechen", role: .cancel) { choice.wrappedValue = nil }
            }
    }
}

// MARK: - Dialog-Zustand

/// Auswahlblatt bei Mehrfachtreffern (Plan Abschnitt 6, Muster `PlaybackStartConfirmation`).
struct TrendingChoiceSheet: Identifiable {
    let id = UUID()
    let choices: [TrendingVersionChoice]
}

/// Ein Knopf im Auswahlblatt — `displayName` ist der ROHE Katalogname (trägt 4K/SD/Jahr, Plan
/// Abschnitt 6), `outcome` das fertige Einzelergebnis dieser EINEN Fassung.
struct TrendingVersionChoice: Identifiable {
    let id: String
    let displayName: String
    let outcome: TrendingSelectionOutcome
}

/// Die Tap-Ausgänge (Treffer/Mehrfachtreffer; `.miss` nur, wenn der Treffer seit dem Kartenbau
/// verschwunden ist) plus die Unterscheidung Film/Xtream-Serie/M3U-Serie innerhalb des Treffers.
enum TrendingSelectionOutcome {
    case movie(ChannelDetailTarget)
    case xtreamSeries(ChannelDetailTarget)
    case m3uSeries(M3USeriesDetailTarget)
    case chooseVersion([TrendingVersionChoice])
    case miss
}

/// **Reine Entscheidungsfunktion** (B-780 PR 3): `TrendingResolution` → Sprungziel. Kennt weder
/// View noch Store, deshalb ohne UI testbar (`TrendingSelectionRoutingHostedTests`).
///
/// **Ausgeblendete Gruppen zählen als Nicht-Treffer**, nicht als fehlender Treffer im Katalog:
/// `TrendingCatalogMatcher` (IPTVSync) wendet `HiddenGroup` bewusst NICHT selbst an (Plan, PR 1 —
/// ein Ausblenden soll keinen neuen Scan auslösen). Diese Funktion filtert die vom Aufrufer bereits
/// aufgelösten Fassungen deshalb hier, auf dem Weg zur Anzeige.
enum TrendingSelectionRouting {
    /// Ob mindestens eine Fassung in einer sichtbaren Gruppe liegt — die Bedingung, unter der eine
    /// Karte überhaupt gebaut wird. Dieselbe Filterung wie in `decide`, damit Karte und Tipp einig sind.
    static func hasVisibleVersion(
        _ resolution: TrendingResolution, isGroupHidden: (String?) -> Bool
    ) -> Bool {
        switch resolution {
        case .miss: false
        case .movie(let snapshots), .xtreamSeries(let snapshots):
            snapshots.contains { !isGroupHidden($0.groupTitle) }
        case .m3uSeries(let snapshots): snapshots.contains { !isGroupHidden($0.groupTitle) }
        }
    }

    static func decide(
        resolution: TrendingResolution,
        source: SourceSnapshot,
        isGroupHidden: (String?) -> Bool
    ) -> TrendingSelectionOutcome {
        switch resolution {
        case .miss:
            return .miss
        case .movie(let snapshots):
            return outcome(
                visible: snapshots.filter { !isGroupHidden($0.groupTitle) },
                displayName: \.name
            ) { .movie(ChannelDetailTarget(channel: $0, source: source)) }
        case .xtreamSeries(let snapshots):
            return outcome(
                visible: snapshots.filter { !isGroupHidden($0.groupTitle) },
                displayName: \.name
            ) { .xtreamSeries(ChannelDetailTarget(channel: $0, source: source)) }
        case .m3uSeries(let snapshots):
            return outcome(
                visible: snapshots.filter { !isGroupHidden($0.groupTitle) },
                displayName: \.displayTitle
            ) { .m3uSeries(M3USeriesDetailTarget(series: $0, source: source)) }
        }
    }

    private static func outcome<Snapshot>(
        visible: [Snapshot],
        displayName: (Snapshot) -> String,
        single: (Snapshot) -> TrendingSelectionOutcome
    ) -> TrendingSelectionOutcome {
        guard !visible.isEmpty else { return .miss }
        guard visible.count > 1 else { return single(visible[0]) }
        let sorted = visible.sorted { displayName($0) < displayName($1) }
        let choices = sorted.enumerated().map { index, snapshot in
            TrendingVersionChoice(
                id: "\(index)-\(displayName(snapshot))", displayName: displayName(snapshot),
                outcome: single(snapshot)
            )
        }
        return .chooseVersion(choices)
    }
}
