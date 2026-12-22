#if DEBUG
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData
import SwiftUI

/// Prüfstand der Apple-TV-Serien-Detailseite (B-898 R6b, nur DEBUG, nur UI-Tests und Sichtprüfung), Gegenstück zu
/// `TVDetailFixture` (Film).
///
/// Startargument `-UITestTVSeries <Fall>`: Die App zeigt statt ihrer Shell nur die **echte** `TVSeriesDetailLayout`
/// samt Lade- und Fehlerzustand und Info-Blatt, mit erfundenen lokalen Werten — ohne Quelle, ohne Netz, ohne
/// Schlüssel. Bilder entstehen im Speicher (`TVDetailFixture.image`). Der Aufbau (Szenenbild oder Plakat) folgt wie
/// in der App der Darstellungswahl (`-artworkPresentationDetailStyle poster`), die Darstellung kann
/// `-UITestTVDetailStyle light|dark` erzwingen. Kein Produktionsschalter; gelesen nur aus den Startargumenten.
enum TVSeriesDetailFixture {
    enum Case: String {
        /// Reiche Serie: 3 Staffeln, Besetzung, Regie, Wertung, Folgen mit Fortschritt und „Gesehen“.
        case rich
        /// Eine Staffel mit 120 Folgen (Fokusfahrt); die letzte Folge hat eine sehr lange Beschreibung.
        case many
        /// Weiterschauen auf Staffel 2, Folge 3 (richtige Staffel gewählt, Fokus auf der Folge).
        case resumeSeason2
        /// Weiterschauen tief in der Staffel: Folge 60 von 120.
        case resumeDeep
        /// Serie ohne Folgen: Startziel „Details“.
        case noEpisodes
        /// M3U ohne Quelle: kein Favorit.
        case noSource
        /// Mehrere Staffeln, die gewählte ist leer: „Erste Staffel zeigen“.
        case emptySeason
        /// Ladezustand (6 s), dann die reiche Seite. Die Seite ist gepusht: „Menü“ führt zurück.
        case loadingSlow
        /// Fehlerzustand; „Erneut versuchen“ lädt (2 s) und zeigt dann die reiche Seite. Gepusht.
        case failed
        /// Offline: gespeicherte Folgenliste mit Hinweis „Keine Verbindung — Folgenliste vom …“.
        case offline
        /// M3U-Lauf ohne Angaben: ein abgebrochener und ein ersetzter Versuch; nach dem Ende entfallen die
        /// reservierten Zeilen einmalig, die Reservierung bleibt nicht stehen.
        case sparse
        /// Eine Staffel mit Folgen, deren Beschreibung eine bekannte Zeilenzahl hat (Höhentest der Folgenzeile, B-957).
        case zeilen
        /// Die **echte** `M3USeriesDetailScreen` mit lokalen Folgen und ohne TMDB-Zugang (`TVM3USeriesHarness`): Der
        /// produktive Ladepfad beendet die Reservierung selbst.
        case m3uOhneAngaben
        /// Fremdwertungen (B-909 PR 5): IMDb, Rotten Tomatoes und Metacritic aus dem echten Zusammensetzer; die
        /// TMDB-Kapsel entfällt, Serien tragen keine Letterboxd-Wertung.
        case ratings
        /// Platzmangel mit echten Logos: Zeile auf 320 pt verengt (`TVDetailRatingRow.debugMaxWidth`), Umbruch auf
        /// zwei Zeilen (Nutzerentscheid F5). Seit B-958 (IMDb ohne Stimmen) sind die drei Kapseln zusammen rund
        /// 400 pt breit, zwei rund 275 pt — 480 pt reichten nicht mehr für einen Umbruch.
        case ratingsWrap
        /// Rückfall „Logo fehlt“: Stern, Wert und Name des Dienstes.
        case ratingsFallback
        /// Wie `rich`; das Info-Blatt zeigt den langen Text (`TVDetailFixture.infoLongPlot`) mit allen Besetzten (R6c).
        case infoLong
        /// Wie `rich`; das Info-Blatt hat weder Beschreibung noch Besetzung noch Regie (R6c).
        case infoEmpty
        /// Wie `infoEmpty`, aber mit Regie und Drehbuch: einziges Fokusziel ist „Regie · Drehbuch“.
        case infoCrewOnly
    }

    static let argument = "-UITestTVSeries"

    static func requestedCase(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Case? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return Case(rawValue: arguments[index + 1])
    }

    static let title = "Die Chroniken von Sankt Ödenwald"

    /// Die Wertungskapseln: eine Kapsel wie bisher, mit Fremdwertungen aus dem echten Zusammensetzer.
    static func ratings(for fixture: Case) -> [DetailRating] {
        switch fixture {
        case .ratings: TVDetailFixture.ratings(for: .ratings, series: true)
        case .ratingsWrap: TVDetailFixture.ratings(for: .ratingsWrap, series: true)
        case .ratingsFallback: TVDetailFixture.ratings(for: .ratingsFallback, series: true)
        default: [DetailRating(id: "rating", value: "7.9")]
        }
    }

    /// Rund drei Zeilen in der Beschreibungsspalte: Die Zeile zeigt davon fest zwei, mit und ohne Fokus (B-957).
    static let plotMiddle = "Ein Fund am Strand ändert alles. Die Ermittler folgen der Spur durch den Nebel, vorbei an der "
        + "alten Mole, und finden im Funkraum einen Brief, der seit dreißig Jahren niemandem mehr gehört. Wer ihn geschrieben "
        + "hat, bleibt offen, und im Hafen beginnt man zu schweigen."

    static let plotLong = (1...14).map { "Satz \($0) dieser langen Beschreibung erzählt vom Turm, vom Licht und von der Frage nach der Heimat." }
        .joined(separator: " ")

    /// Die Folgen des Falls (Staffel 1 und folgende).
    @MainActor
    static func episodes(for fixture: Case) -> [SeriesEpisodePresentation] {
        switch fixture {
        case .noEpisodes: []
        case .many, .resumeDeep: season(1, count: 120, longLast: true) + season(2, count: 6)
        case .emptySeason: season(1, count: 6)
        case .zeilen: season(1, count: 8, plots: Self.zeilenPlots)
        default: season(1, count: 8) + season(2, count: 8) + season(3, count: 6)
        }
    }

    /// Staffeln der Chip-Reihe; bei `emptySeason` steht Staffel 2 ohne Folgen daneben.
    static func seasonLabels(for fixture: Case) -> [String] {
        switch fixture {
        case .noEpisodes: []
        case .many: ["Staffel 1"]
        case .resumeDeep: ["Staffel 1", "Staffel 2"]
        case .emptySeason: ["Staffel 1", "Staffel 2"]
        case .zeilen: ["Staffel 1"]
        default: ["Staffel 1", "Staffel 2", "Staffel 3"]
        }
    }

    /// Beschreibungen mit **harten Zeilenumbrüchen**: Die Zeilenzahl steht fest (kein Umbruch durch Breite oder Schrift),
    /// damit der Test zeigt, dass jede Zeile unabhängig von Textlänge und Fokus dieselbe Höhe hat (B-957). Folge 3: drei
    /// Zeilen; Folge 4: zwölf; Folge 5: acht; Folge 6: eine Zeile (reserviert die zweite).
    static let zeilenPlots: [Int: String] = [
        3: lines(3), 4: lines(12), 5: lines(8), 6: lines(1)
    ]

    private static func lines(_ count: Int) -> String {
        (1...count).map { "Zeile \($0)" }.joined(separator: "\n")
    }

    /// Die bevorzugte Folge des Weiterschauen-Einstiegs.
    static func preferredEpisodeID(for fixture: Case) -> String? {
        switch fixture {
        case .resumeSeason2: "s2e3"
        case .resumeDeep: "s1e60"
        default: nil
        }
    }

    @MainActor
    private static func season(
        _ number: Int, count: Int, longLast: Bool = false, plots: [Int: String] = [:]
    ) -> [SeriesEpisodePresentation] {
        let thumb = TVDetailFixture.image(named: "episode", size: CGSize(width: 520, height: 293))
        return (1...count).map { index in
            let isLast = longLast && number == 1 && index == count
            let id = "s\(number)e\(index)"
            let finished = number == 1 && index <= 2
            return SeriesEpisodePresentation(
                episode: SeriesEpisodeProgressResolver.Episode(
                    id: id, streamID: "uitest-\(id)", seasonLabel: "Staffel \(number)", seasonNumber: number,
                    episodeLabel: "Folge \(index)", episodeNumber: index
                ),
                title: index % 5 == 0 ? "Folge \(index)" : "Der Schlüssel im Nebel, Teil \(index)",
                imageURL: index % 7 == 3 ? nil : thumb,
                durationText: "\(40 + index % 7) Min",
                plot: plots[index] ?? (isLast ? plotLong : (index % 4 == 0 ? nil : "Beschreibung der Folge \(index): \(plotMiddle)")),
                isFinished: finished,
                progressFraction: number == 1 && index == 3 ? 0.4 : (number == 2 && index == 3 ? 0.55 : nil),
                remainingText: number == 1 && index == 3 ? "noch 24 Min" : nil,
                isLatest: number == 1 && index == 3
            )
        }
    }
}

/// Prüfstand der **echten** M3U-Serienseite (B-898 R6b): Quelle und Folgen liegen lokal in einem
/// Speicher-Container, TMDB hat keinen Zugang (`makeTMDBAccess` liefert `nil`) — es kommen also keine Angaben nach. Die
/// Seite durchläuft ihren eigenen Ladepfad (`.task` → `begin`, `load`, `settleHeadReservation`); der Test prüft, dass die
/// Bühne danach keine Zeile mehr reserviert.
struct TVM3USeriesHarness: View {
    static let title = "Die Welle von Kaltenbach"

    @State private var container: ModelContainer?
    @State private var tab = 1
    @State private var parental = ParentalControlModel(
        store: KeychainParentalControlStore(), authenticator: TVDeviceOwnerAuthenticator(), isOffered: false
    )
    // @State: SwiftUI legt den Prüfstand mehrfach an; Quelle und Serie gehören zum **einen** Container.
    @State private var source: SourceSnapshot
    @State private var series: CachedSeriesSnapshot

    init() {
        let made = try? ModelContainerFactory.makeInMemoryContainer()
        let row = Source(kind: .m3uURL, displayName: "Prüfstand M3U")
        let group = "Serien"
        let key = "kaltenbach"
        if let made {
            made.mainContext.insert(row)
            made.mainContext.insert(CachedChannelGroup(
                sourceID: row.id, kind: .series, groupTitle: group, channelCount: 6, adultChannelCount: 0
            ))
            // Wie nach einem Import: Die Serien-Generation ist gesetzt, die Folgen tragen sie (die Lesung filtert darauf).
            let generation = UUID()
            let meta = CachedSourceMeta(sourceID: row.id, lastRefreshedAt: Date())
            meta.setActiveChannelGeneration(generation, for: .series)
            made.mainContext.insert(meta)
            for number in 1...6 {
                made.mainContext.insert(CachedChannel(
                    streamID: "m3u-e\(number)", name: "Folge \(number)", groupTitle: group,
                    streamURL: "http://127.0.0.1:9/e\(number).mp4", kind: .series, sourceID: row.id,
                    seriesKey: key, seasonNumber: 1, episodeNumber: number, generation: generation
                ))
            }
            do { try made.mainContext.save() } catch { fatalError("Prüfstand: Speichern scheiterte: \(error)") }
        }
        _container = State(initialValue: made)
        _source = State(initialValue: SourceSnapshot(
            id: row.id, kind: .m3uURL, displayName: row.displayName, credentialRef: nil, createdAt: Date()
        ))
        _series = State(initialValue: CachedSeriesSnapshot(
            sourceID: row.id, groupTitle: group, seriesKey: key, displayTitle: Self.title, logoURL: nil, episodeCount: 6
        ))
    }

    var body: some View {
        if let container {
            TabView(selection: $tab) {
                Tab("Start", systemImage: "house.fill", value: 0) { Color.clear }
                Tab("Serie", systemImage: "tv", value: 1) {
                    NavigationStack {
                        M3USeriesDetailScreen(series: series, source: source, makeTMDBAccess: { nil })
                    }
                }
            }
            .environment(parental)
            .environment(ArtworkLoaderProvider(container: container))
            .environment(DetailMetadataStore())
            .modelContainer(container)
        }
    }
}

/// Der Prüfstand: eine Tab-Leiste mit zwei Reitern (damit „Runter aus der Tab-Leiste“ prüfbar ist); im zweiten Reiter
/// die Serienseite — bei Lade- und Fehlerfall **gepusht** aus einer Liste (damit „Menü“ zurückführt), sonst als Wurzel.
struct TVSeriesDetailHarness: View {
    enum Phase { case loading, loaded, failed }

    let fixture: TVSeriesDetailFixture.Case
    @AppStorage(ArtworkPresentation.detailKey) private var presentationRaw = ""
    @State private var container: ModelContainer?
    @State private var sourceID = UUID()
    @State private var reservation = DetailHeadReservation()
    @State private var phase: Phase
    @State private var selectedSeason: String?
    @State private var loadAttempt = 0
    @State private var isShowingInfo = false
    @State private var isPushed = false
    @State private var isPrepared = false
    @State private var lastPlay = "keiner"
    @State private var tab = 1

    /// Zeilenbreite im Fall `ratingsWrap` (siehe dort).
    // raster-ausnahme: verengte Zeilenbreite des DEBUG-Prüfstands für den Umbruchtest, kein Layoutmaß
    static let ratingsWrapWidth: CGFloat = 320

    init(fixture: TVSeriesDetailFixture.Case) {
        self.fixture = fixture
        if fixture == .ratingsWrap { TVDetailRatingRow.debugMaxWidth = Self.ratingsWrapWidth }
        _container = State(initialValue: try? ModelContainerFactory.makeInMemoryContainer())
        _phase = State(initialValue: fixture == .loadingSlow ? .loading : (fixture == .failed ? .failed : .loaded))
        let preferred = TVSeriesDetailFixture.preferredEpisodeID(for: fixture)
        // Wie `applyPreferredEpisodeFocus`: Beim Weiterschauen ist die Staffel der Folge schon gewählt.
        _selectedSeason = State(initialValue: preferred.flatMap { id in
            TVSeriesDetailFixture.episodes(for: fixture).first { $0.id == id }?.episode.seasonLabel
        } ?? (fixture == .emptySeason ? "Staffel 2" : TVSeriesDetailFixture.seasonLabels(for: fixture).first))
        _isPushed = State(initialValue: false)
    }

    private static var forcedScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "UITestTVDetailStyle") {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    /// Lade-, Fehler- und Weiterschauen-Fälle sind gepusht wie in der App (dort beginnt der Fokus im Inhalt, nicht in der Tab-Leiste).
    private var pushesPage: Bool { [.loadingSlow, .failed, .resumeSeason2, .resumeDeep].contains(fixture) }

    var body: some View {
        if let container {
            tabs
                .preferredColorScheme(Self.forcedScheme)
                .modelContainer(container)
                .task { await prepare(container) }
                // Gepushte Seiten laden ab dem Push (nicht ab dem App-Start).
                .task(id: "\(loadAttempt)-\(isPushed)") { await load() }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Start", systemImage: "house.fill", value: 0) { Color.clear }
            Tab("Serie", systemImage: "tv", value: 1) {
                NavigationStack {
                    root
                        .navigationDestination(isPresented: $isShowingInfo) { TVSeriesInfoScreen(model: infoModel) }
                }
            }
        }
    }

    @ViewBuilder
    private var root: some View {
        if pushesPage {
            VStack {
                Button { isPushed = true } label: { Text(verbatim: "Serie öffnen") }
            }
            .navigationDestination(isPresented: $isPushed) { page }
        } else {
            page
        }
    }

    private var page: some View {
        content
            // Letzte Wiedergabe als stilles Element: Der Test liest sie aus der Zugänglichkeit.
            .overlay(alignment: .topLeading) {
                // raster-ausnahme: unsichtbares Prüfelement des DEBUG-Prüfstands, kein Layoutmaß
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement().accessibilityLabel(Text(verbatim: "Wiedergabe: \(lastPlay)"))
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            TVSeriesLoadingView(
                title: TVSeriesDetailFixture.title, arrangement: TVDetailStageMetrics.arrangement(presentationRaw: presentationRaw)
            )
        case .failed:
            TVSeriesErrorView(message: "Die Serie konnte nicht geladen werden.") {
                phase = .loading
                loadAttempt += 1
            }
        case .loaded:
            layout
        }
    }

    // MARK: - Seite

    private var presentations: [SeriesEpisodePresentation] { TVSeriesDetailFixture.episodes(for: fixture) }
    private var labels: [String] { TVSeriesDetailFixture.seasonLabels(for: fixture) }
    private var hasData: Bool { fixture != .sparse }

    private var layout: some View {
        let preferred = TVSeriesDetailFixture.preferredEpisodeID(for: fixture)
        let episodes = presentations
        let cta: String? = episodes.isEmpty ? nil : (preferred == nil ? "Weiter: S01 E03" : "Weiter: \(episodeCode(preferred))")
        return TVSeriesDetailLayout(
            title: TVSeriesDetailFixture.title,
            contextTitle: fixture == .offline ? "Keine Verbindung — Folgenliste vom 12. November 2026" : nil,
            sceneURL: hasData ? TVDetailFixture.image(named: "scene", size: CGSize(width: 1_920, height: 1_080)) : nil,
            posterURL: hasData ? TVDetailFixture.image(named: "poster", size: CGSize(width: 900, height: 1_350)) : nil,
            meta: hasData
                ? DetailMetaRow.Content(year: 2024, runtimeMinutes: 45, ageRating: "12", genre: "Drama", seasonsText: CountedText.seasons(max(labels.count, 1)))
                : DetailMetaRow.Content(),
            ratings: hasData ? TVSeriesDetailFixture.ratings(for: fixture) : [],
            description: hasData ? "Nach dreißig Jahren kehrt eine Frau auf ihren Turm zurück und findet das Licht noch brennen." : nil,
            cast: hasData ? cast : [],
            director: hasData ? "Sanne Trollmer" : nil,
            writers: hasData ? ["Jonas Wiesch"] : [],
            callToActionLabel: cta,
            onPlayCallToAction: { lastPlay = "Hauptknopf automatisch" },
            favoriteIdentity: fixture == .noSource ? nil : .channel(streamID: "uitest-serie", sourceID: sourceID, kind: .series),
            onDetails: { isShowingInfo = true },
            seasonLabels: labels,
            selectedSeasonLabel: $selectedSeason,
            presentations: episodes,
            entry: TVSeriesDetailLayout.entry(
                preferredEpisodeID: preferred, presentations: episodes, seasonLabels: labels, selectedSeasonLabel: selectedSeason
            ),
            onPlayEpisode: { id, policy in lastPlay = "\(id) \(policy == .fromStart ? "von vorn" : "automatisch")" },
            arrangement: TVDetailStageMetrics.arrangement(presentationRaw: presentationRaw),
            reservation: reservation,
            requiresStartChoice: { $0 == "uitest-s1e3" || $0 == "uitest-s2e3" }
        )
    }

    private func episodeCode(_ id: String?) -> String {
        guard let id, let episode = presentations.first(where: { $0.id == id })?.episode,
              let season = episode.seasonNumber, let number = episode.episodeNumber else { return "S01 E01" }
        return String(format: "S%02d E%02d", season, number)
    }

    private var cast: [CastMember] {
        ["Fenna Ostwald", "Hanna Olvering", "Piet Kastner", "Mara Lindqvist", "Jorin Falk", "Tilda Brandt"]
            .map { CastMember(name: $0, character: "Rolle", profileURL: nil) }
    }

    private var infoModel: TVSeriesInfoModel {
        let isEmpty = fixture == .infoEmpty || fixture == .infoCrewOnly
        let hasCrew = fixture != .infoEmpty
        return TVSeriesInfoModel(
            title: TVSeriesDetailFixture.title,
            description: isEmpty ? nil : (fixture == .infoLong
                ? TVDetailFixture.infoLongPlot
                : "Nach dreißig Jahren kehrt eine Frau auf ihren Turm zurück und findet das Licht noch brennen."),
            rating: "7.9", startYear: 2024, seasonCount: labels.count, episodeCount: presentations.count,
            ageRating: "12", genre: "Drama",
            cast: isEmpty ? [] : cast.map { TVSeriesInfoModel.CastEntry(name: $0.name, role: $0.character, imageURL: nil) },
            director: hasCrew ? "Sanne Trollmer" : nil, writers: hasCrew ? ["Jonas Wiesch"] : []
        )
    }

    // MARK: - Zustand

    /// Legt eine Quelle an (der Favorit braucht eine, die Anlage ist stumm).
    private func prepare(_ made: ModelContainer) async {
        guard !isPrepared else { return }
        isPrepared = true
        let source = Source(kind: .xtream, displayName: "Prüfstand")
        made.mainContext.insert(source)
        try? made.mainContext.save()
        sourceID = source.id
    }

    /// Der Ladeablauf des Screens: `begin`, warten, `settle`. `sparse` spielt zusätzlich einen abgebrochenen und einen
    /// ersetzten Versuch (M3U ohne Angaben): Reserviert bleibt nur, solange ein Versuch läuft.
    private func load() async {
        guard !pushesPage || isPushed else { return }
        let attempt = reservation.begin(owner: "uitest-serie")
        defer { reservation.settle(attempt) }
        switch fixture {
        case .loadingSlow where loadAttempt == 0:
            phase = .loading
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            phase = .loaded
        case .failed where loadAttempt > 0:
            try? await Task.sleep(for: .seconds(2))
            phase = .loaded
        case .sparse:
            let replaced = reservation.begin(owner: "uitest-serie")
            defer { reservation.settle(replaced) }
            try? await Task.sleep(for: .milliseconds(600))
            reservation.settle(attempt)
            try? await Task.sleep(for: .seconds(10))
        default:
            break
        }
    }
}
#endif
