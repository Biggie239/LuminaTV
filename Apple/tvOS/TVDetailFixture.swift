#if DEBUG
import CoreGraphics
import ImageIO
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Prüfstand der Apple-TV-Detailbühne (B-898 R6a, nur DEBUG, nur UI-Tests und Sichtprüfung).
///
/// Startargument `-UITestTVDetail <Fall>`: Die App zeigt statt ihrer Shell nur die **echte**
/// `TVMovieDetailLayout` samt Info-Blatt, mit erfundenen lokalen Werten — ohne Quelle, ohne Netz, ohne
/// Schlüssel für Anreicherung. Die Bilder entstehen im Speicher (Core Graphics) und liegen als
/// `file://`-Dateien im temporären Ordner. Der Fortschritt kommt aus einem echten
/// `WatchProgressRepository` über einem In-Memory-Container. Der Aufbau (Szenenbild oder Plakat) folgt wie
/// in der App der Darstellungswahl: `-artworkPresentationDetailStyle poster`.
///
/// Kein Produktionsschalter: Im Release-Build gibt es weder Argument noch Code. Gelesen nur aus den
/// Startargumenten, nie aus `UserDefaults` (Muster `TVArchivePlayerFixture`).
enum TVDetailFixture {
    enum Case: String {
        /// Reicher Film: Szenenbild, Plakat, Meta, Wertung, Beschreibung, Besetzung, Regie.
        case rich
        /// Rein weißes Szenenbild und Plakat (ungünstigster Fall für die Leseregel im Dunkeln).
        case white
        /// Kleines Anbieterplakat (300 × 450 px), kein Szenenbild.
        case smallPoster
        /// Weder Szenenbild noch Plakat.
        case noImage
        /// Film mit Fortsetzungspunkt: vier Knöpfe, Fortschrittsbalken, „Fortsetzen · n Min übrig“.
        case resume
        /// Wie `resume`, aber der Fortschritt ist beim Öffnen noch nicht aufgelöst (3 s).
        case resumeSlow
        /// Ladeversuch läuft: Zeilen reserviert, Ladeanzeige an der Stelle der Beschreibung.
        case loading
        /// Ladeversuch endete mit Fehler: Meldung statt Beschreibung, Abspielen bleibt aktiv.
        case failed
        /// Fremdwertungen (B-909 PR 5): IMDb, Rotten Tomatoes (rote Tomate), Metacritic und Letterboxd; die
        /// TMDB-Kapsel entfällt. Die Kapseln kommen aus dem **echten** `DetailRatingComposer`.
        case ratings
        /// Fremdwertungen ohne IMDb: TMDB-Kapsel mit Logo vorn, Rotten Tomatoes unter 60 % (grüner Klecks),
        /// Metacritic.
        case ratingsNoIMDb
        /// Platzmangel mit **echten Logos**: dieselben Kapseln wie `ratings`, die Zeile ist auf 480 pt verengt
        /// (`TVDetailRatingRow.debugMaxWidth`) — auf dem Apple TV passt die Reihe sonst immer in eine Zeile.
        case ratingsWrap
        /// Rückfall „Logo fehlt“: Das Asset fehlt im Bundle, die Kapsel zeigt Stern, Wert und Namen des Dienstes
        /// (wie auf iPhone und iPad; `RatingCapsule`).
        case ratingsFallback
        /// Die Wertungen treffen nach 5 s ein (vorher reservierte, leere Zeile): vier Fremdwertungen. Messfall für
        /// „kein Sprung von Titel und Knopfreihe“ (Verbindung vorhanden).
        case ratingsArrive
        /// Wie `ratingsArrive`, aber es kommt nur die eine Kapsel von heute (ohne Verbindung).
        case ratingsArriveLone
        /// Info-Blatt mit langem Text (mehrere Leseblöcke, der letzte mit „Schlusssatz“) und vielen Besetzten (B-898 R6c).
        case infoLong
        /// Info-Blatt ohne Beschreibung, ohne Besetzung, ohne Regie: Es bleibt nur das unsichtbare Fokusziel (R6c).
        case infoEmpty
    }

    /// Die Wertungskapseln eines Falls — **aus dem echten Zusammensetzer**, mit erfundenen Werten (kein Netz, kein
    /// Speicher). `series`: Serien tragen bei MDBList keine Letterboxd-Wertung.
    static func ratings(for fixture: Case, series: Bool = false) -> [DetailRating] {
        let tmdb = DetailRatingComposer.Base(value: "7.4", origin: .tmdb)
        let all = ExternalRatings(
            imdb: .init(value: 7.8, votes: 1_200_000), rottenTomatoes: 93, metacritic: 74, letterboxd: series ? nil : 3.8
        )
        let chips: [RatingChip]
        switch fixture {
        case .ratings, .ratingsWrap:
            chips = DetailRatingComposer.chips(base: tmdb, external: all)
        case .ratingsNoIMDb:
            chips = DetailRatingComposer.chips(base: tmdb, external: ExternalRatings(rottenTomatoes: 41, metacritic: 74))
        case .ratingsFallback:
            // Fehlende Logo-Assets: Stern, Wert und Quellenwort.
            chips = DetailRatingComposer.chips(base: tmdb, external: all).map {
                RatingChip(id: $0.id, value: $0.value, source: $0.source, logo: "RatingLogoFehlt", spoken: $0.spoken)
            }
        case .loading, .failed:
            chips = []
        default:
            chips = DetailRatingComposer.chips(base: tmdb, external: nil)
        }
        return chips.map(DetailRating.init)
    }

    /// Langer Text für das Info-Blatt: zehn Absätze mit je rund 330 Zeichen (ein Leseblock je Absatz, jeder höher als
    /// 200 pt), der letzte endet mit „Schlusssatz“. Zusammen höher als der Bildschirm — ohne Leseblöcke wäre das Ende
    /// auf dem Apple TV unerreichbar (B-789).
    static let infoLongPlot: String = (1...10).map { number in
        "Absatz \(number): Nach dreißig Jahren kehrt eine Frau auf ihren Turm zurück und findet das Licht noch brennen. "
            + "Der Hafen hat sich verändert, die alten Gesichter sind fort, und nur der Wind erzählt noch von der Zeit davor. "
            + "Sie steigt die Stufen hinauf, Schritt für Schritt, und fragt sich, wer das Feuer so lange gehütet hat."
            + (number == 10 ? " Schlusssatz." : "")
    }.joined(separator: "\n\n")

    static let argument = "-UITestTVDetail"

    static func requestedCase(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Case? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return Case(rawValue: arguments[index + 1])
    }

    /// Bereits geschriebene Bilder je Name, Größe und Farbe: Die Ansicht wertet `layout` bei jedem Zustandswechsel neu
    /// aus; die Datei wird trotzdem nur einmal je Prüffall geschrieben (PR #759).
    @MainActor private static var writtenImages: [String: String] = [:]

    /// Schreibt ein einfarbiges oder verlaufendes Bild als PNG (einmal je Fall) und liefert seine `file://`-Adresse.
    @MainActor
    static func image(named name: String, size: CGSize, white: Bool = false) -> String? {
        let key = "\(name)-\(Int(size.width))x\(Int(size.height))-\(white)"
        if let written = writtenImages[key] { return written }
        let url = writeImage(named: name, size: size, white: white)
        writtenImages[key] = url
        return url
    }

    private static func writeImage(named name: String, size: CGSize, white: Bool) -> String? {
        guard let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let rect = CGRect(origin: .zero, size: size)
        if white {
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(rect)
        } else {
            let colors = [
                CGColor(red: 0.16, green: 0.30, blue: 0.52, alpha: 1), CGColor(red: 0.85, green: 0.55, blue: 0.25, alpha: 1)
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.35))
            context.fillEllipse(in: CGRect(x: size.width * 0.55, y: size.height * 0.4, width: size.height * 0.5, height: size.height * 0.5))
        }
        guard let cgImage = context.makeImage() else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tvdetail-\(name).png")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination) ? url.absoluteString : nil
    }
}

/// Der Prüfstand selbst: eine Tab-Leiste mit zwei Reitern (damit „Runter aus der Tab-Leiste“ prüfbar ist) und
/// im zweiten Reiter die Detailseite in einem `NavigationStack`, „Details“ pusht das Info-Blatt.
struct TVDetailHarness: View {
    private static let streamID = "uitest-film"
    private static let plot = """
        Nach dreißig Jahren kehrt eine Frau auf ihren Turm zurück und findet das Licht noch brennen. \
        Ein stilles Drama über Heimat, Pflicht und die Frage, wer das Feuer so lange gehütet hat.
        """

    let fixture: TVDetailFixture.Case
    @AppStorage(ArtworkPresentation.detailKey) private var presentationRaw = ""
    @State private var container: ModelContainer?
    @State private var sourceID = UUID()
    @State private var resumeSnapshot: WatchProgressSnapshot?
    @State private var hasResolvedProgress = false
    @State private var reservation = DetailHeadReservation()
    @State private var isShowingInfo = false
    @State private var lastPlay = "keiner"
    @State private var tab = 1
    @State private var isResolvingTap = false
    @State private var ratingsArrived = false
    /// Die Detailseite liest den Jugendschutz aus der Umgebung; ohne ihn stürzte der Prüfstand beim Start ab (B-998).
    @State private var parental = ParentalControlModel(
        store: KeychainParentalControlStore(), authenticator: TVDeviceOwnerAuthenticator(), isOffered: false
    )

    init(fixture: TVDetailFixture.Case) {
        self.fixture = fixture
        if fixture == .ratingsWrap { TVDetailRatingRow.debugMaxWidth = 480 }
        _container = State(initialValue: try? ModelContainerFactory.makeInMemoryContainer())
    }

    private static var forcedScheme: ColorScheme? {
        switch UserDefaults.standard.string(forKey: "UITestTVDetailStyle") {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some View {
        if let container {
            tabs
                // `-UITestTVDetailStyle light|dark` erzwingt die Darstellung (Sichtprüfung; die Apple-TV-Simulatoren
                // nehmen `-AppleInterfaceStyle` nicht an).
                .preferredColorScheme(Self.forcedScheme)
                .environment(parental)
                .modelContainer(container)
                .task { await prepare(container) }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Start", systemImage: "house.fill", value: 0) { Color.clear }
            Tab("Film", systemImage: "film", value: 1) {
                NavigationStack {
                    layout
                        .navigationDestination(isPresented: $isShowingInfo) { TVSeriesInfoScreen(model: infoModel) }
                        // Letzte Wiedergabe als stilles Element: Der Test liest sie aus der Zugänglichkeit.
                        .overlay(alignment: .topLeading) {
                            // raster-ausnahme: unsichtbares Prüfelement des DEBUG-Prüfstands, kein Layoutmaß
                            Color.clear.frame(width: 1, height: 1)
                                .accessibilityElement().accessibilityLabel(Text(verbatim: "Wiedergabe: \(lastPlay)"))
                        }
                }
            }
        }
    }

    /// Die Kapseln des Falls; bei den Eintreffen-Fällen erst nach 5 s (vorher leer, die Zeile ist reserviert).
    private var arrivedRatings: [DetailRating] {
        switch fixture {
        case .ratingsArrive: ratingsArrived ? TVDetailFixture.ratings(for: .ratings) : []
        case .ratingsArriveLone: ratingsArrived ? TVDetailFixture.ratings(for: .rich) : []
        default: TVDetailFixture.ratings(for: fixture)
        }
    }

    private var layout: some View {
        let isRich = fixture != .noImage
        return TVMovieDetailLayout(
            title: "Die außergewöhnliche Rückkehr der Leuchtturmwärterin von Sankt Ödenwald",
            sceneURL: fixture == .smallPoster || !isRich ? nil : TVDetailFixture.image(
                named: "scene", size: CGSize(width: 1_920, height: 1_080), white: fixture == .white
            ),
            posterURL: fixture == .smallPoster ? TVDetailFixture.image(named: "small", size: CGSize(width: 300, height: 450))
                : (isRich ? TVDetailFixture.image(named: "poster", size: CGSize(width: 900, height: 1_350), white: fixture == .white) : nil),
            meta: fixture == .loading || fixture == .failed ? DetailMetaRow.Content()
                : DetailMetaRow.Content(year: 2024, runtimeMinutes: 118, ageRating: "12", genre: "Drama"),
            ratings: arrivedRatings,
            // Fehler mit gespeicherter Beschreibung (PR #759): Die Meldung muss trotzdem sichtbar sein.
            plot: fixture == .loading ? nil : Self.plot,
            cast: fixture == .loading || fixture == .failed ? [] : cast,
            director: fixture == .loading || fixture == .failed ? nil : "Sanne Trollmer",
            writers: fixture == .loading || fixture == .failed ? [] : ["Jonas Wiesch"],
            resumeSnapshot: resumeSnapshot,
            requiresStartChoice: PlaybackStartDecision.requiresChoice(for: resumeSnapshot),
            isStartReady: hasResolvedProgress,
            favoriteStreamID: Self.streamID, favoriteSourceID: sourceID, favoriteKind: .vod,
            arrangement: TVDetailStageMetrics.arrangement(presentationRaw: presentationRaw),
            reservation: reservation,
            showsNotice: fixture == .failed,
            onRestart: { lastPlay = "von vorn" },
            onPrimaryTap: primaryTapped,
            onDetails: { isShowingInfo = true },
            stateNotice: { notice }
        )
    }

    @ViewBuilder
    private var notice: some View {
        if fixture == .failed {
            Text("Die Filminformationen konnten nicht geladen werden.")
                .font(TextRole.description.font)
        } else {
            ProgressView().accessibilityLabel(Text("Wird geladen…"))
        }
    }

    private var cast: [CastMember] {
        ["Fenna Ostwald", "Hanna Olvering", "Piet Kastner", "Mara Lindqvist", "Jorin Falk", "Tilda Brandt", "Anselm Roth", "Ilka Vogt"]
            .map { CastMember(name: $0, character: "Rolle", profileURL: nil) }
    }

    private var infoModel: TVSeriesInfoModel {
        let isEmpty = fixture == .infoEmpty
        return TVSeriesInfoModel(
            title: "Die außergewöhnliche Rückkehr der Leuchtturmwärterin von Sankt Ödenwald",
            description: isEmpty ? nil : (fixture == .infoLong ? TVDetailFixture.infoLongPlot : Self.plot),
            rating: "7.4", startYear: 2024, seasonCount: nil, episodeCount: nil,
            ageRating: "12", genre: "Drama",
            cast: isEmpty ? [] : cast.map { TVSeriesInfoModel.CastEntry(name: $0.name, role: $0.character, imageURL: nil) },
            director: isEmpty ? nil : "Sanne Trollmer", writers: isEmpty ? [] : ["Jonas Wiesch"],
            kind: .film, runtimeMinutes: 118
        )
    }

    // MARK: - Zustand

    /// Legt Quelle und (je nach Fall) einen Fortsetzungspunkt in einem In-Memory-Container an und lässt den
    /// Ladeversuch laufen oder enden, wie es der Screen tut (`headReservation.begin`/`settle`).
    private func prepare(_ made: ModelContainer) async {
        guard !hasResolvedProgress else { return }
        let source = Source(kind: .xtream, displayName: "Prüfstand")
        made.mainContext.insert(source)
        try? made.mainContext.save()
        sourceID = source.id
        let attempt = reservation.begin(owner: Self.streamID)
        if fixture == .resume || fixture == .resumeSlow {
            try? await WatchProgressRepository.make(modelContainer: made).record(
                streamID: Self.streamID, sourceID: source.id, kind: .vod, position: 2_400, duration: 7_080
            )
        }
        if fixture == .resumeSlow { try? await Task.sleep(for: .seconds(3)) }
        if fixture == .loading { return }
        if fixture == .ratingsArrive || fixture == .ratingsArriveLone {
            _ = await loadProgress()
            try? await Task.sleep(for: .seconds(5))
            ratingsArrived = true
            reservation.settle(attempt)
            return
        }
        _ = await loadProgress()
        reservation.settle(attempt)
    }

    /// Der Tipp auf den Hauptknopf wie in der Seite (`MovieDetailScreen.primaryTapped`), ohne Fassungswahl: bereit →
    /// Start; sonst Fortschritt nachholen und nur ohne Startwahl starten (Fortsetzpunkt: kein Start, die Wahl erscheint).
    private func primaryTapped() {
        guard !isResolvingTap else { return }
        guard hasResolvedProgress else {
            isResolvingTap = true
            Task {
                defer { isResolvingTap = false }
                guard !PlaybackStartDecision.requiresChoice(for: await loadProgress()) else { return }
                lastPlay = "automatisch"
            }
            return
        }
        lastPlay = "automatisch"
    }

    @discardableResult
    private func loadProgress() async -> WatchProgressSnapshot? {
        guard let container else { return nil }
        let snapshot = try? await WatchProgressRepository.make(modelContainer: container).progress(
            streamID: Self.streamID, sourceID: sourceID, kind: .vod
        )
        resumeSnapshot = snapshot
        hasResolvedProgress = true
        return snapshot
    }
}
#endif
