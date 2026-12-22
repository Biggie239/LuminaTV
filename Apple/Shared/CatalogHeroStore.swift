import Foundation
import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-782 PR 2 — Der Datenweg des Plakat-Kopfes über den Kategorienlisten.
//
// **Diese Datei baut den Kopf, sie zeigt ihn nicht.** Die Oberfläche kommt mit PR 3; bis dahin ist
// hier nichts sichtbar. Der Zuschnitt folgt Abschnitt 9 des Plans: die reine Auswahlregel und der
// Katalog-Scan liegen im Paket (`CatalogHeroSelection`, `RecentAdditionsScanner`), hier liegen
// Memo, Single-Flight, Tor, Plakat-Auflösung und die Anreicherung mit Anzeigetexten.

/// **App-weiter Sitzungsspeicher des Katalog-Kopfes** (B-782 PR 2) — Muster `TrendingRailStore`:
/// ein Besitzer, in `AppBootstrapView` erzeugt und über `.environment` gereicht.
///
/// **Warum app-weit und nicht am Bildschirm.** `CatalogGroupContent` wird bei jedem Quellenwechsel
/// über `.id(…)` neu erzeugt und vergäße ein dort liegendes Memo jedes Mal. Der Kopf soll aber
/// genau dann NICHT neu rechnen, wenn sich inhaltlich nichts geändert hat.
///
/// **Der Kopf ist bewusst nicht Teil der Quellenwechsel-Stufen** (Plan Abschnitt 5): Er würde dem
/// Vollbild sonst eine TMDB-Abhängigkeit hinzufügen. Die Kategorienliste ist sofort da; der Kopf
/// kommt nach.
@MainActor
protocol CatalogHeroTrendSource: AnyObject {
    func cachedList() async -> TrendingWeekSnapshot?
    /// **Auflösung GEGEN einen bestimmten Stand**. `nil` heißt „der Stand hat
    /// sich gedreht" — nicht „keine Treffer". Der Aufrufer darf sein Ergebnis dann nicht unter dem
    /// alten Schlüssel merken.
    func resolvedEntries(
        matching list: TrendingWeekSnapshot,
        mediaType: TitleMediaType,
        sourceID: UUID,
        catalogGeneration: Int
    ) async -> [CatalogHeroTrendMatch]?
}

extension TrendingRailStore: CatalogHeroTrendSource {}

@MainActor
@Observable
final class CatalogHeroStore: AppResetQuiesceParticipating {
    let container: ModelContainer
    let artwork: RailArtworkStore
    let trending: any CatalogHeroTrendSource
    let policy: () -> EnrichmentPolicy
    /// **Liegt ein TMDB-Schlüssel vor?** (B-902 PR 4b.) Der Kopf holt Plakate, Texte und Wertung bei TMDB;
    /// trifft der Schlüssel nach dem Start ein, wechselt dieser Wert, der Schlüssel des Kopfes ändert sich
    /// und er wird neu gebaut. Der Wert gehört nur in den Schlüssel — die Trend-Töpfe brauchen keinen:
    /// Sie lesen die gespeicherte Liste (auch offline).
    let hasTMDBKey: () -> Bool
    /// Der fertige Kopf als Datei — nach einem Neustart sofort da.
    let fileStore: CatalogHeroFileStore

    /// **Der Memo-Schlüssel — jede Zutat steht hier, weil sie das Ergebnis ändern kann.**
    ///
    /// Fehlte eine, zeigte der Kopf nach der betreffenden Änderung weiter den alten Stand:
    /// - `catalogGeneration` — ein Import hat den Katalog ersetzt (dauerhaft als UUID der aktiven
    ///   Generation, dazu der Sitzungszähler).
    /// - `trendFetchedAt` und `contentLanguage` — eine neue Trendliste oder ein Sprachwechsel
    ///   ändern Reihenfolge UND die Sprache der Beschreibungen.
    /// - `hiddenGroups` — der Nutzer hat eine Kategorie aus- oder wieder eingeblendet. Der
    ///   Katalog-Scan kennt die Ausblendung ausdrücklich nicht (siehe `RecentAdditionsScanner`);
    ///   ihre Wirkung entsteht erst beim Bauen, also gehört sie in DIESEN Schlüssel und darf
    ///   keinen neuen Scan auslösen.
    /// - Die TMDB-Policy — sie ist in der App seit B-796 fest aktiv; Tests können sie über die
    ///   Injektion trotzdem gezielt auf eingeschränkte Daten reduzieren.
    /// - `trendFetchedAt` — zugleich, ob ein Kopf Trend-Töpfe hat: Ohne anzeigbare Liste (`nil`) baut er
    ///   nur aus dem Katalog, mit Liste kommen die Töpfe dazu — zwei Köpfe, zwei Schlüssel.
    ///   Das Schlüsselfeld `hasAPIKey` des v5-Dateivertrags wird nicht mehr belegt (immer `false`, siehe `makeInput`).
    /// - `lockFingerprint` (B-876 PR 7a) — der Abdruck des Sperrstands. Unter greifender Sperre ist
    ///   der Kopf ein anderer als der offene; die Kategorien-Namen selbst stehen nirgends im Schlüssel.
    ///
    /// **Zweigeteilt:** `persistent` führt auch die Datei (`CatalogHeroCacheKey`); der
    /// Sitzungszähler `catalogGeneration` bleibt zusätzlich, `TrendingRailStore` löst gegen ihn auf.
    struct MemoKey: Hashable {
        let persistent: CatalogHeroCacheKey
        let catalogGeneration: Int
        /// B-908 P6-5-1: Tor-Generation, nur in Betriebsart (`nil` = heutiger Weg); ein Sitzungszähler, deshalb nicht in der Datei.
        let titleGate: Int?

        var sourceID: UUID { persistent.sourceID }
        var kind: ChannelKind { persistent.kind }
        var allowsArtwork: Bool { persistent.allowsArtwork }
        var allowsInformation: Bool { persistent.allowsInformation }
    }

    /// **Alles, wogegen ein Aufbau läuft — als EIN unveränderlicher Wert**.
    ///
    /// Vorher las der Aufbau Trendliste und Policy ein zweites Mal aus veränderlichem Zustand nach,
    /// während der Schlüssel den ERSTEN Wert festhielt. Dreht sich etwas während eines `await`,
    /// passen Ergebnis und Schlüssel nicht mehr zusammen — und genau das behauptete der Kommentar am
    /// Schlüssel als ausgeschlossen. Wer hier eine Zutat ergänzt, legt sie in diesen Wert und liest
    /// sie nicht unterwegs erneut.
    ///
    /// **Vollständig heißt hier: Konfiguration.** Eingefroren sind Trend-Stand, Policy und das
    /// Schlüssel-Tor — alles, was der Nutzer oder ein Hintergrundabruf umlegen kann und was das
    /// Ergebnis verändert. Die EINE bewusst weiterhin lebende Lesung ist der Artwork-Speicher: Ob
    /// ein Plakat schon vorliegt, ändert sich fortlaufend und beim Nachladen jedes Bildes. Wäre er
    /// Teil des Schlüssels, träfe das Memo nie — er gehört deshalb ausdrücklich nicht hinein, und
    /// der Preis ist bekannt: Ein Kopf, der ohne Plakat gebaut wurde, bekommt es erst beim nächsten
    /// echten Schlüsselwechsel.
    struct BuildInput {
        let key: MemoKey
        /// Gibt es die `Source`-Zeile? Für eine tote Quelle gibt es weder Aufbau noch Memo noch Datei.
        let sourceExists: Bool
        /// Beim Start des Aufbaus geholt (`CatalogHeroFileStore.currentTicket`).
        let ticket: CatalogHeroWriteTicket
        /// Der Trend-Stand, gegen den gebaut wird. `nil` = keine gültige Liste (kein Schlüssel,
        /// abgelaufen oder fremde Sprache).
        let list: TrendingWeekSnapshot?
        let policy: EnrichmentPolicy
        let hiddenGroupKeys: Set<HiddenGroupKey>
        /// `false`, wenn die Katalog-Generation nicht lesbar war: keine Datei lesen oder schreiben.
        let canPersist: Bool
        /// `nil` = der ganze Katalog darf den Neuzugangs-Zufluss füllen.
        let startGroupTitles: [String?]?
        /// B-876: der Sperrstand, gegen den gebaut wird. Das Urteil fällt im Scan selbst, in dessen
        /// Konsistenz-Klammer (`RecentAdditionsScanner.recentAdditionsRead`) — der Speicher hält und
        /// liest keine Ausschlussmenge.
        let locks: ContentLockSnapshot
        let titleMode: TitleListMode?

        /// Hat der Nutzer diese Kategorie ausgeblendet? (Neubau und Prüfung gespeicherter Plätze.)
        func isGroupHidden(_ groupTitle: String?) -> Bool {
            hiddenGroupKeys.contains(HiddenGroupKey(
                sourceID: key.sourceID, kind: key.kind, groupTitle: groupTitle.flatMap { $0.isEmpty ? nil : $0 }
            ))
        }
    }

    /// Ergebnis eines Aufbaus samt der Frage, ob er noch zum Schlüssel passt.
    struct BuildResult {
        let slides: [CatalogHeroSlideModel]
        /// `true`, wenn sich unterwegs etwas gedreht hat. Dann wird NICHT gemerkt — der nächste
        /// Aufruf baut gegen den dann aktuellen Stand.
        let isStale: Bool
        /// `true`, wenn die Plätze aus der Datei kamen und nicht frisch gebaut wurden.
        var restored = false
        /// B-876 PR 7a: Die Generation des Scans weicht von der des Schlüssels ab (ein Import hat
        /// zwischen Schlüssel und Scan umgeschwenkt): Das Ergebnis gehört nicht zu diesem Schlüssel
        /// und geht an **niemanden** — weder an den Besitzer noch an Mitwartende — und wird nicht
        /// gemerkt.
        var isInvalidForKey = false

        /// Was ein Aufrufer bekommen darf. Der **einzige** Weg, auf dem Plätze den Speicher verlassen:
        /// Besitzer (`settle`) und Mitwartende (`existingAnswer`) lesen dasselbe, geprüfte Ergebnis.
        var deliverable: [CatalogHeroSlideModel] { isInvalidForKey ? [] : slides }
    }

    /// Deckel wie beim Trend-Speicher: die letzten vier Schlüssel bleiben. Vier deckt „Filme und
    /// Serien der aktiven Quelle" plus einen Wechsel ab.
    static let memoCapacity = 4
    // Intern (nicht private): `CatalogHeroStore+Persistence` räumt sie bei einem App-Reset.
    var memo: [MemoKey: [CatalogHeroSlideModel]] = [:]
    var memoOrder: [MemoKey] = []
    var buildTask: [MemoKey: Task<BuildResult, Never>] = [:]
    /// Zählt App-Resets. Ein Aufbau, der vor einem Reset begann, merkt und schreibt nichts mehr.
    var epoch = 0
    /// Zählt begonnene Abgleiche (`reconcile`); nur der jüngste darf nach dem Lesen räumen (B-985).
    var reconcileSequence = 0
    /// Laufende `slides`-Aufrufe je Quelle (Zähler), vom Beginn bis nach dem Schreiben; der Abgleich
    /// nimmt sie als Kandidaten (`beginWork`/`endWork`).
    var activeWork: [UUID: Int] = [:]
    /// Wie oft sich ein Aufrufer einem laufenden Aufbau angeschlossen hat (`existingAnswer`). Nur gezählt: Ein Test
    /// erkennt daran, dass ein Mitwartender wirklich auf den Aufbau wartet, nicht bloß `slides` betreten hat (B-986).
    /// Keine Ansicht liest ihn, deshalb außerhalb der Beobachtung.
    @ObservationIgnored var buildJoins = 0
    /// Gespeicherte Plätze, die für einen Schlüssel ausgeliehen sind, solange dessen Erneuerung im
    /// Hintergrund läuft (`renewInBackground`). Nie ein Memo-Eintrag.
    var lent: [MemoKey: LentSlides] = [:]
    /// Liest den dauerhaften Katalog-Stand; Vorgabe ist der Produktionsweg, ersetzbar wie die
    /// übrigen Quellen des Schlüssels (`policy`, `hasTMDBKey`).
    let readDurableState: (ModelContainer, UUID, ChannelKind) async throws -> CatalogDurableState
    /// Liest die gespeicherte Kopf-Datei; Vorgabe ist der Dateispeicher selbst.
    let readStored: (CatalogHeroFileStore, UUID, ChannelKind) async -> CatalogHeroCacheFile?
    /// Schlägt gespeicherte Zeilen im aktuellen Katalog nach (B-980); Vorgabe ist der Produktionsweg.
    let readStoredRows: StoredRowsReading
    /// Der Neuzugangs-Scan samt Sperr-Urteil; Vorgabe ist der Produktionsweg (abgekoppelte Task).
    /// Ersetzbar, damit ein Test zwei Aufrufer vor dem Scan parken und den Marker drehen kann.
    let readRecentAdditions: (ModelContainer, HeroRecentScan) async throws -> RecentAdditionsRead

    init(
        container: ModelContainer,
        artwork: RailArtworkStore,
        trending: any CatalogHeroTrendSource,
        fileStore: CatalogHeroFileStore,
        readDurableState: @escaping (ModelContainer, UUID, ChannelKind) async throws -> CatalogDurableState = {
            try await CatalogDurableStateReader.read(modelContainer: $0, sourceID: $1, kind: $2)
        },
        readStored: @escaping (CatalogHeroFileStore, UUID, ChannelKind) async -> CatalogHeroCacheFile? =
            CatalogHeroStore.storedFile,
        readStoredRows: @escaping StoredRowsReading = CatalogHeroStore.currentRows,
        readRecentAdditions: @escaping (ModelContainer, HeroRecentScan) async throws -> RecentAdditionsRead =
            CatalogHeroStore.scanRecentAdditions,
        policy: @escaping () -> EnrichmentPolicy = { EnrichmentPolicy.standard },
        hasTMDBKey: @escaping () -> Bool = { TMDBKeyConfiguration.resolvedKey() != nil },
        prefetchPoster: @escaping (URL, CGSize, CGFloat) async -> Void = { url, size, scale in
            _ = await PosterImagePreheater.shared.prefetch(
                url: url, targetSize: size, displayScale: scale
            )
        }
    ) {
        self.container = container
        self.artwork = artwork
        self.trending = trending
        self.policy = policy
        self.hasTMDBKey = hasTMDBKey
        self.fileStore = fileStore
        self.readDurableState = readDurableState
        self.readStored = readStored
        self.readStoredRows = readStoredRows
        self.readRecentAdditions = readRecentAdditions
        self.prefetchPoster = prefetchPoster
    }

    /// **Wie ein Plakat vorgewärmt wird.** Voreingestellt der echte Bildspeicher; im Test steht hier
    /// ein Mitschnitt, der genau die ankommenden Aufrufe sichtbar macht. Nach demselben Muster wie
    /// `policy` und `hasTMDBKey` eingehängt — welche Plakate vorgewärmt werden, ist eine Zusage
    /// dieses Typs und soll ohne Netz und ohne Bildspeicher prüfbar sein.
    private let prefetchPoster: (URL, CGSize, CGFloat) async -> Void

    // MARK: - Öffentlicher Einstieg

    /// Die Kopfplätze für eine (Quelle, Art). Ein zweiter Aufruf mit demselben Stand rechnet nicht
    /// erneut; ein gleichzeitiger zweiter Aufruf wartet auf den ersten, statt einen zweiten Scan
    /// über einen sechsstelligen Katalog auszulösen.
    ///
    /// - Parameter kind: `.vod` oder `.series`. Alles andere ergibt einen leeren Kopf — den gibt es
    ///   nur über den Filme- und den Serien-Tab.
    /// - Parameter locks: der Sperrstand (B-876, Schicht B). „Alles gesperrt" liefert ohne Lesung
    ///   nichts; sonst fällt das Urteil im Scan (`.off`/`.unlocked`: keine zusätzliche Abfrage).
    func slides(
        sourceID: UUID,
        kind: ChannelKind,
        hiddenGroupKeys: Set<HiddenGroupKey>,
        startGroupTitles: [String?]? = nil,
        locks: ContentLockSnapshot = .off, titleMode: TitleListMode? = nil
    ) async -> [CatalogHeroSlideModel] {
        guard kind == .vod || kind == .series else { return [] }
        // Ausgeschaltet ist gleich „nicht übergeben“ (Schlüssel, Scan und Rangfolge wie heute).
        let titleMode = titleMode.flatMap { $0.isGrouping ? $0 : nil }
        if case .lockEverything = locks { return [] }
        // Sichtbar für den Abgleich auf jedem Rückgabeweg bis nach dem Schreiben (`beginWork`) —
        // über beide Versuche hinweg.
        beginWork(sourceID)
        defer { endWork(sourceID) }
        // Ein entwerteter Versuch (Reset, Abgleich) setzt EINMAL mit frischem Startkontext neu an;
        // der zweite entscheidet endgültig. Ohne Wiederholung bliebe der Kopf einer lebenden Quelle
        // leer, wenn die Löschung einer anderen die Epoche gedreht hat.
        for _ in 0..<2 {
            if let slides = await attemptSlides(
                sourceID: sourceID, kind: kind, hiddenGroupKeys: hiddenGroupKeys,
                startGroupTitles: startGroupTitles, locks: locks, titleMode: titleMode
            ) { return slides }
        }
        return []
    }

    // MARK: - Aufbau

    func build(_ input: BuildInput) async -> BuildResult {
        let clock = ContinuousClock()
        let began = clock.now
        let key = input.key

        let (matches, trendIsStale) = await trendMatches(input)
        let (read, scanFailed) = await recentAdditions(
            key: key, startGroupTitles: input.startGroupTitles, locks: input.locks, titleMode: input.titleMode
        )
        if Self.scanBelongsToAnotherGeneration(read, input) {
            return BuildResult(slides: [], isStale: trendIsStale, isInvalidForKey: true)
        }
        let recent = read.additions
        let unbundled = trendIsStale || read.titleKeysUnavailable || scanFailed // anzeigen ja, merken nein (B-980)
        guard !matches.isEmpty || !recent.isEmpty else { return BuildResult(slides: [], isStale: unbundled) }

        let candidates = CatalogHeroSelection.rank(
            trending: matches,
            recent: recent,
            isGroupHidden: { input.isGroupHidden($0) },
            preferredGroupTitles: input.startGroupTitles ?? [], bundleKeys: read.bundleKeys
        )
        guard !candidates.isEmpty else {
            return BuildResult(slides: [], isStale: unbundled)
        }

        let posters = await resolvedPosterURLs(for: candidates, key: key)
        let slides = CatalogHeroSelection.slides(
            from: candidates, limit: candidates.count
        ) { posters[$0.id] }
        let models = await models(for: slides, key: key)
        // Vorwärmen gilt den ersten zehn Plätzen. Die Sprachreserve liegt dahinter.
        await prewarmVisiblePosters(Array(models.prefix(CatalogHeroSelection.slideLimit)))

        let dauer = began.duration(to: clock.now)
        Log.catalogHero.info(
            """
            catalog-hero-built kind=\(key.kind.rawValue, privacy: .public) \
            slides=\(models.count, privacy: .public) \
            candidates=\(candidates.count, privacy: .public) \
            pots=\(Self.potHistogram(models), privacy: .public) \
            ms=\(dauer.components.seconds * 1_000 + dauer.components.attoseconds / 1_000_000_000_000_000, privacy: .public)
            """
        )
        return BuildResult(slides: models, isStale: unbundled)
    }

    /// B-876 PR 7a: Hat ein Import zwischen Schlüssel und Scan umgeschwenkt, gehört das Ergebnis nicht
    /// zu diesem Schlüssel. Es geht an niemanden (`deliverable`) und wird nicht gemerkt. Ohne greifende
    /// Sperre wird nicht geprüft — alles bleibt beim Alten.
    private static func scanBelongsToAnotherGeneration(_ read: RecentAdditionsRead, _ input: BuildInput) -> Bool {
        input.locks.isEnforcing && read.generation != input.key.persistent.catalogGeneration
    }

    private func models(for slides: [CatalogHeroSlide], key: MemoKey) async -> [CatalogHeroSlideModel] {
        var models: [CatalogHeroSlideModel] = []
        models.reserveCapacity(slides.count)
        for slide in slides {
            models.append(await model(for: slide, key: key))
        }
        return models
    }

    /// Plakate der Reihe nach. Die ersten zehn füllen die Bühne; je Sprache bleibt dahinter
    /// eine Reserve, die die Bühne nicht anzeigt. Eine volle Spitze fällt aus dem Versuch.
    private func resolvedPosterURLs(
        for candidates: [CatalogHeroCandidate], key: MemoKey
    ) async -> [String: String] {
        var posters: [String: String] = [:]
        var primaryFilled = 0
        var languageFilled: [String: Int] = [:]
        var attempts = 0
        let attemptCap = CatalogHeroSelection.candidateLimit * 2
        // B-902 PR 4b (Plan 10.3: Katalog-Kopf 0–5): Netz-Nachschläge des ganzen Aufbaus gedeckelt,
        // die Sprachreserve eingeschlossen. Darüber hinaus nur Bestand und Anbieterbild.
        let budget = HeroLookupBudget()
        for candidate in candidates {
            if attempts == attemptCap { break }
            let code = CatalogHeroSelection.languageCode(forGroupTitle: candidate.groupTitle)
            let fillsPrimary = primaryFilled < CatalogHeroSelection.slideLimit
            let fillsLanguage = code.map {
                (languageFilled[$0] ?? 0) < CatalogHeroSelection.perLanguageCandidateLimit
            } ?? false
            guard fillsPrimary || fillsLanguage else { continue }
            attempts += 1
            if let url = await resolvePosterURL(for: candidate, key: key, budget: budget) {
                posters[candidate.id] = url
                if fillsPrimary { primaryFilled += 1 }
                if let code { languageFilled[code, default: 0] += 1 }
            }
        }
        return posters
    }

    /// Die Topfverteilung als kompakte Zeichenkette („1:2,2:3,4:1") — genau die Zahl, die die
    /// Geräteabnahme braucht, um über die größere TMDB-Beliebtheitsliste zu entscheiden (Plan 10.3).
    private static func potHistogram(_ models: [CatalogHeroSlideModel]) -> String {
        var counts: [Int: Int] = [:]
        for model in models { counts[model.pot.rawValue, default: 0] += 1 }
        return counts.keys.sorted().map { "\($0):\(counts[$0] ?? 0)" }.joined(separator: ",")
    }

    // MARK: - Die zwei Zuflüsse

    /// **Das Tor der Trend-Töpfe** (Plan 4.3, dritter Leerfall): ohne anzeigbare TMDB-Trendliste oder
    /// ohne erlaubte Basis-Details gibt es keine Töpfe — und **keinen Netzabruf** (`cachedList` ist
    /// reiner Cache-Weg). Der Kopf steht dann trotzdem, aus dem Katalog allein.
    private func trendMatches(
        _ input: BuildInput
    ) async -> (matches: [CatalogHeroTrendMatch], isStale: Bool) {
        // B-876 PR 7a: Unter greifender Sperre (`enforced`, `lockEverything`) fließen keine Trend-Töpfe
        // ein — ihre Treffer kämen aus dem Trend-Speicher, am Sperr-Urteil vorbei. **Unter Sperre zeigt
        // der Kopf nie einen Trend-Titel** (B-902 PR 6, R10): ein Verzicht, kein Leck.
        guard !input.locks.isEnforcing else { return ([], false) }
        guard let list = input.list, input.policy.allowsBasicDetails else {
            return ([], false)
        }
        let mediaType: TitleMediaType = input.key.kind == .vod ? .movie : .tv
        let resolved = await trending.resolvedEntries(
            matching: list,
            mediaType: mediaType,
            sourceID: input.key.sourceID,
            catalogGeneration: input.key.catalogGeneration
        )
        // `nil` heißt: Der Trend-Stand hat sich während der Auflösung gedreht. Das Ergebnis darf
        // dann nicht unter diesem Schlüssel landen.
        guard let resolved else { return ([], true) }
        return (resolved, false)
    }

    private func recentAdditions(
        key: MemoKey, startGroupTitles: [String?]?, locks: ContentLockSnapshot, titleMode: TitleListMode?
    ) async -> (read: RecentAdditionsRead, failed: Bool) {
        let allowed = startGroupTitles.map { titles in
            Set(titles.map { Self.foldedGroupTitle($0) })
        }
        let scan = HeroRecentScan(
            kind: key.kind, sourceID: key.sourceID, locks: locks, titleMode: titleMode,
            includeGroup: { groupTitle in
                guard let allowed else { return true }
                return allowed.contains(Self.foldedGroupTitle(groupTitle))
            }
        )
        do {
            return (try await readRecentAdditions(container, scan), false)
        } catch {
            // Ein fehlgeschlagener Scan lässt den Kopf leer — er ist Schaufenster, kein Kernpfad,
            // und die Kategorienliste darunter steht davon unberührt. Die Generation des Schlüssels
            // wird übernommen: Ein Lesefehler ist kein Umschwenken. `failed` hält ihn aus Memo und Datei:
            // „Nicht lesbar“ heißt nie „leer“ (B-980).
            return (RecentAdditionsRead(additions: .movies([]), generation: key.persistent.catalogGeneration), true)
        }
    }
}

/// Was ein Neuzugangs-Scan des Kopfes braucht — als ein Wert, damit der ersetzbare Scan
/// (`CatalogHeroStore.readRecentAdditions`) eine kurze Signatur hat.
struct HeroRecentScan: Sendable {
    let kind: ChannelKind
    let sourceID: UUID
    let locks: ContentLockSnapshot
    let titleMode: TitleListMode?
    let includeGroup: @Sendable (String?) -> Bool
}

/// **Bildquellen und Anzeigetexte** — als Erweiterung abgetrennt, weil der Speicher oben eine
/// andere Frage beantwortet als diese beiden Abschnitte: dort geht es darum, WANN gebaut wird,
/// hier darum, WOMIT. Die Trennung folgt der Naht, nicht nur der Zeilenzahl.
extension CatalogHeroStore {
    // MARK: - Plakate (Plan 4.4)

    /// Die Rangfolge der Bildquellen. Ein Trend-Treffer nimmt das Trend-Plakat (nur unter der
    /// Trend-Quelle, seit B-902 PR 6 die TMDB-Wochenliste), damit iPhone und iPad dasselbe Bild zeigen. Danach gilt seit
    /// B-902 PR 4b die Regel der Karten: das TMDB-Plakat vor dem Anbieter-Cover, aber nur bei
    /// vertrauenswürdiger Zuordnung (`RailArtworkStore.posterURL(for:)`); bei schwacher füllt TMDB nur
    /// eine Lücke. Ohne TMDB-Schlüssel bleibt der Anbieter — der Kopf steht deshalb auch ohne Schlüssel.
    ///
    /// **Das Plakat steht vor der Platzvergabe fest** (B-972): Entsteht der Platz aus einer gespeicherten Zeile, zählt schon
    /// hier ihr Bild. Sonst belegte ein Titel mit einem Plakat, das er nicht zeigt, den Platz eines bebilderten.
    private func resolvePosterURL(
        for candidate: CatalogHeroCandidate, key: MemoKey, budget: HeroLookupBudget
    ) async -> String? {
        let card = await cardPosterURL(for: candidate, key: key, budget: budget)
        guard let match = await cachedMatch(for: candidate.target),
              belongsToOtherWork(match, than: candidate.trendEntry) else { return card }
        return posterURL(of: candidate.target, showing: match)
    }

    private func cardPosterURL(
        for candidate: CatalogHeroCandidate, key: MemoKey, budget: HeroLookupBudget
    ) async -> String? {
        switch candidate.target {
        case let .movie(versions), let .xtreamSeries(versions):
            let channel = versions.first
            // Trend-Plakat zuerst: dieselbe Grafik auf jedem Gerät. Die Anbieterfassung hängt
            // daran, welche Katalogzeile die Datenbank zuerst liefert, und die springt.
            if key.allowsArtwork, let path = candidate.trendEntry?.posterPath, !path.isEmpty {
                return path
            }
            // Bestand zuerst, ein Nachschlag nur aus dem Vorrat (Cache, Memo, Drossel wie bei den Karten), dann
            // die Güteregel.
            await artwork.loadCardValue(artwork.posterIdentity(for: channel), within: budget)
            return artwork.posterURL(for: channel) ?? artwork.effectiveProviderPosterURL(for: channel)
        case let .m3uSeries(versions):
            let series = versions.first
            // B-809: TMDB-Seriencover zuerst; fehlt es, darf das Anbieter-/Episodenbild dienen.
            if key.allowsArtwork, let path = candidate.trendEntry?.posterPath, !path.isEmpty {
                return path
            }
            if let cached = artwork.posterURL(seriesTitle: series.displayTitle) { return cached }
            await artwork.loadCardValue(artwork.posterIdentity(seriesTitle: series.displayTitle), within: budget)
            if let tmdb = artwork.posterURL(seriesTitle: series.displayTitle) { return tmdb }
            let provider = DisplayArtworkPriority.usable(series.logoURL)
            if let provider, artwork.isPosterUnavailable(provider) { return nil }
            return provider
        }
    }

    /// **Die sichtbaren Plakate werden vorgewärmt** (B-800). Der Vorgänger-Kopf zeigte genau ein
    /// Plakat, deshalb reichte dort das erste; die Coverflow-Bühne zeigt fünf Karten gleichzeitig,
    /// und vier davon blieben beim Kaltstart leer. Was darüber hinausgeht — bei sechs Plätzen also
    /// der eine geparkte — dekodiert beim ersten Weiterschalten und ist normal verdrängbar,
    /// deshalb bleibt `stageReserveBytes` unangetastet.
    ///
    /// Vorgewärmt wird in der GRÖSSTEN Fassung, die diese Plattform zeigen kann (B-673, B-815):
    /// mobil `CoverflowStageMetrics.mobilePrewarm` (pad-Karte) bei 3× — größer als phone@3× und
    /// damit treffsicher nach compact→regular (Duo aufklappen). Der Bildspeicher behält je Adresse
    /// die beste Fassung; zu groß bedient die kleinere Darstellung mit, zu klein erzwingt
    /// einen zweiten Abruf.
    ///
    /// **Die Zielgröße ist die Kartengröße der Bühne, nicht die des alten Kopfes.** Bliebe sie beim
    /// alten Plakatmaß, wäre jeder Vorwärm-Treffer zu klein und dieselbe Falle stünde offen.
    ///
    /// **Welche fünf sichtbar sind, sagt die Geometrie — nicht die Reihenfolge der Liste.** Bei
    /// sechs Plätzen stehen zu Beginn die Indizes 0, 1, 2, 4 und 5 auf der Bühne; Index 3 ist der
    /// unsichtbar geparkte. Die ersten fünf zu nehmen wärmte genau den geparkten vor und ließe die
    /// sichtbare Karte am linken Rand leer — der Kaltstart-Leerstand, den dieses Vorwärmen
    /// verhindern soll. Über `slots` bleibt es auch dann richtig, wenn
    /// Sichtradius oder Parkregel sich später ändern.
    private func prewarmVisiblePosters(_ models: [CatalogHeroSlideModel]) async {
        #if os(tvOS)
        let metrics = CoverflowStageMetrics.tv
        let scale: CGFloat = 1 // raster-ausnahme: Apple-TV-Bildschirmskala 1× für Bildvorwärmen
        #else
        let metrics = CoverflowStageMetrics.mobilePrewarm
        let scale = CoverflowStageMetrics.mobilePrewarmDisplayScale
        #endif
        // Welche Plätze sichtbar sind, sagt die Geometrie — sie ist die eine Wahrheit dafür und
        // bleibt richtig, wenn Sichtradius oder Parkregel sich später ändern.
        for index in CoverflowStageGeometry.visibleSlideIndices(slideCount: models.count) {
            guard let urlString = models[index].posterURL, let url = URL(string: urlString)
            else { continue }
            await prefetchPoster(url, metrics.cardSize, scale)
        }
    }

    // MARK: - Anzeigetexte

    /// Beschreibung, Wertung, Jahr und Genre — **cache-only**. Ein Trend-Eintrag trägt sie schon
    /// bei sich (nur unter der Trend-Quelle, seit B-902 PR 6 die TMDB-Wochenliste); sonst wird der TMDB-Cache gefragt,
    /// aber nie das Netz. Der Kopf ist kein Grund für eine zweite Anfrage über einen Katalog dieser
    /// Größe.
    ///
    /// **Seit B-902 PR 4b kommt die TMDB-Zeile ohne Schalter** und die Wertung eines Katalogtitels
    /// aus derselben Regel wie die Karten (`RailArtworkStore.ratingText`: vertrauenswürdige TMDB-
    /// Wertung ab Mindeststimmen vor dem Anbieter, sonst der Anbieter). Der Kopf zeigt keinen
    /// Anbietertext und kein Anbieterjahr — eine schwache Zuordnung füllt hier deshalb nur Lücken.
    /// M3U-Serien tragen keine Wertung.
    private func model(for slide: CatalogHeroSlide, key: MemoKey) async -> CatalogHeroSlideModel {
        let candidate = slide.candidate
        let cached = await cachedMatch(for: candidate.target)
        // **Ein Platz, ein Werk** (B-972): Ein Katalogplatz mit gespeicherter Zeile entsteht ganz aus ihr — nicht aus dem
        // gemerkten Plakat und der gemerkten Wertung der Karte, die älter sein können. Ein Trend-Platz folgt ihr nur, wenn
        // die Detailseite vertrauenswürdig ein anderes Werk auflöst als die Trendliste.
        if let cached, belongsToOtherWork(cached, than: candidate.trendEntry) { return model(for: slide, showing: cached) }
        var overview: String?
        var ratingText: String?
        var yearText: String?
        var genreText: String?

        // Trend-Felder: die Angaben des Wochenlisten-Eintrags (B-902 PR 6; Wertung ab Mindeststimmen).
        if key.allowsInformation, let entry = candidate.trendEntry {
            overview = entry.plot?.nilIfEmpty
            ratingText = entry.rating?.nilIfEmpty
            yearText = entry.year.map(String.init)
        }
        // **Ein Trend-Titel mischt nie zwei Werke:** Lücken (Genre, Text, Jahr, Wertung) füllt nur eine Zeile
        // mit derselben TMDB-Nummer; die Kartenwertung (Titel-Memo, Anbieter) gilt nur für Katalogkandidaten.
        let needsTrendRating = candidate.trendEntry != nil && ratingText == nil
        if overview == nil || yearText == nil || genreText == nil || needsTrendRating,
           let match = cached, candidate.trendEntry?.id == match.details.tmdbID {
            overview = overview ?? match.details.plot(contentLanguage: .current)?.nilIfEmpty
            genreText = genreText ?? match.details.genre?.nilIfEmpty
            if yearText == nil, let year = TMDBCardRules.year(match: match, providerYear: nil) {
                yearText = String(year)
            }
            if needsTrendRating { ratingText = TMDBCardRules.rating(match: match, providerRating: nil) }
        }
        if ratingText == nil, candidate.trendEntry == nil {
            switch candidate.target {
            case let .movie(versions), let .xtreamSeries(versions):
                ratingText = artwork.ratingText(for: versions.first)
            case let .m3uSeries(versions):
                // Dieselbe Serienwertung wie die Karte (TMDB als Lückenfüller, Plan 5.3).
                ratingText = artwork.ratingText(seriesTitle: versions.first.displayTitle)
            }
        }

        return CatalogHeroSlideModel(
            id: slide.id,
            target: candidate.target,
            posterURL: slide.posterURL,
            title: candidate.stageTitle(match: cached, detailCanResolve: key.persistent.hasTMDBKey),
            categoryTitle: candidate.groupTitle.map(TitleSanitizer.displayTitle),
            overview: overview,
            ratingText: ratingText,
            yearText: yearText,
            genreText: genreText,
            pot: candidate.pot,
            workID: candidate.trendEntry?.id
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
