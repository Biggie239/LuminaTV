import SwiftUI

#if !os(tvOS)
/// Startseiten-Bühne auf iPhone und iPad (B-898 R3, B-974). Nur iOS/iPadOS — das Apple TV hat mit
/// `TVHomeHeroStage` eine eigene Bühne.
///
/// Drei Aufbauten (`HomeStageMetrics.Arrangement`): **Szenenbild** (Infoblock im Auslauf), **Plakat**
/// (unbeschnitten, Infoblock darunter) und **zweigeteilt** (Infoblock links, Plakat rechts, unten bündig).
/// Der **Infoblock** ist überall derselbe und trägt die Elemente des Detailkopfs (B-974, Nutzerentscheid
/// 2026-12-17): Überzeile, Titel, Angaben, Wertungen und „Abspielen“ — ohne Beschreibung.
///
/// Die Höhe hängt nur an Fenster und Schriftgröße (B-427), nie am gezeigten Titel: Angaben und Wertungen
/// halten ihren Platz auch leer, weil die Bühne die Folie wechselt.
///
/// **Tippziele:** der Knopf (`actions`) und die ganze übrige Bühne, die die Details öffnet (B-499).
public struct HeroBannerView<Actions: View>: View {
    public let item: CatalogItem
    /// Maße der Bühne aus Fensterbreite, sichtbarer Höhe und Schriftgröße.
    public let metrics: HomeStageMetrics
    /// B-462: „NEU"-Marke neben der Überzeile — nur bei ehrlichem Provider-Datum.
    public var showsNewBadge: Bool
    /// Jahr, Laufzeit, Altersfreigabe, Genre — dieselbe Zeile wie im Detailkopf.
    public var meta: DetailMetaRow.Content
    /// Die Wertungskapseln in der Reihenfolge des Detailkopfs.
    public var ratings: [DetailRating]
    /// B-889-Rückfall: Gilt die Adresse als endgültig unerreichbar, fällt die Bühne auf das nächste
    /// Bild der Kette zurück. Default: nichts ist tot.
    public var isImageUnavailable: (String) -> Bool
    /// Meldet einen endgültigen Ladefehler des Bühnenbildes (Adresse, Art) an den Aufrufer.
    public var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    /// B-499: Bild und Text sind **ein** Tipp-Ziel — Tipp öffnet die Details der gezeigten Folie.
    public let onTap: () -> Void
    /// Der Knopf der Bühne; er bekommt genau die reservierte Fläche der Knopfreihe.
    @ViewBuilder public let actions: () -> Actions

    /// Modus der Seite. Die Bühne selbst zeichnet in `stageScheme` (Kinobühne); nur ihr Fuß läuft in den Seitenboden.
    @Environment(\.colorScheme) private var pageScheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// Das Szenenbild, das gerade wirklich zu sehen ist (B-998).
    @State private var shownScene: ShownScene?

    public init(
        item: CatalogItem,
        metrics: HomeStageMetrics,
        showsNewBadge: Bool = false,
        meta: DetailMetaRow.Content = DetailMetaRow.Content(),
        ratings: [DetailRating] = [],
        isImageUnavailable: @escaping (String) -> Bool = { _ in false },
        onImageUnavailable: ((String, PosterFailureKind) -> Void)? = nil,
        onTap: @escaping () -> Void,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.item = item
        self.metrics = metrics
        self.showsNewBadge = showsNewBadge
        self.meta = meta
        self.ratings = ratings
        self.isImageUnavailable = isImageUnavailable
        self.onImageUnavailable = onImageUnavailable
        self.onTap = onTap
        self.actions = actions
    }

    public var body: some View {
        stageSurface
            .overlay { pageFootLayer }
            .overlay(alignment: .bottomLeading) { infoBlock.environment(\.colorScheme, colorScheme) }
            .frame(height: metrics.stageHeight, alignment: .top)
            .clipped()
            .overlay(alignment: .bottom) { transitionBelowStage }
    }

    /// Boden, in den der Fuß der Bühne läuft: die Seite, bildschirmfüllend der eigene dunkle Boden.
    private var footColor: Color { DesignTokens.background(for: metrics.fillsWindow ? colorScheme : pageScheme) }

    /// Bildschirmfüllend liegt der Übergang in die Seite unter der Bühne, im Abstand zur ersten Reihe (wie Apple TV).
    @ViewBuilder
    private var transitionBelowStage: some View {
        if metrics.fillsWindow {
            StagePageTransition(height: metrics.grid.stageToFirstSection, stage: colorScheme, page: pageScheme)
        }
    }

    /// **Modus der Bühne** (Kinobühne, Nutzerentscheid 2026-12-21): Jeder Aufbau zeichnet in beiden Modi dunkel mit heller
    /// Schrift, damit alle vier Fälle gleich aussehen.
    private var colorScheme: ColorScheme { HomeStageMetrics.stageScheme }

    /// Fuß der Bühne in den Boden der Seite; im hellen Modus der Übergang der dunklen Bühne ins Helle.
    @ViewBuilder
    private var pageFootLayer: some View {
        // Zweigeteilt liegt der Fuß unter dem scharfen Plakat (`splitCover`).
        if metrics.arrangement != .split {
            Rectangle()
                .fill(metrics.pageFoot().gradient(color: footColor))
                .allowsHitTesting(false)
        }
    }

    // MARK: - Tippziel

    /// Bild und Grund als **ein** Tippziel und **ein** VoiceOver-Element über die ganze Bühne. Der sichtbare Text
    /// liegt bewusst NICHT darin, sondern als versteckte Überlagerung außen (`infoBlock`): Innerhalb blieben
    /// „FILM" und Titel trotz `.ignore` als Kindknoten stehen (am Gerät per Bedienungshilfen-Baum belegt).
    private var stageSurface: some View {
        stageFloor
            .frame(maxWidth: .infinity)
            .frame(height: metrics.stageHeight)
            .overlay(alignment: .topLeading) {
                switch metrics.arrangement {
                case .scene, .poster: imageArea
                case .split: splitPosterArea
                }
            }
            .clipped()
            .contentShape(Rectangle())
            // Ein iOS-Button feuert nach einem gleichzeitigen Drag weiterhin seine Aktion (B-499).
            // TapGesture scheitert bei deutlicher Fingerbewegung von selbst; der äußere Hero-Drag
            // kann dadurch die Folie wechseln, ohne anschließend die Detailseite zu öffnen.
            .environment(\.colorScheme, colorScheme)
            .onTapGesture(perform: onTap)
            .accessibilityElement(children: .ignore)
            // Die Bühne vor ihrem Knopf ansagen.
            .accessibilitySortPriority(1)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(Text("Details anzeigen", bundle: .main))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onTap() }
    }

    /// Dunkler Boden der Bühne, sichtbar unter einem Plakat, das kürzer als die Bühne ist.
    private var stageFloor: Color { DesignTokens.background(for: colorScheme) }

    /// EIN Label statt vieler Fragmente: Titel, Angaben und alle Wertungen, auch die, für die sichtbar kein
    /// Platz ist. Ohne Angaben und Wertungen steht das Genre der Karte.
    private var accessibilityLabel: Text {
        let parts = DetailMetaRow.segments(for: meta).map(\.accessibility) + ratings.map(\.announcement)
        let detail = parts.isEmpty ? String(item.genre) : parts.joined(separator: ", ")
        return showsNewBadge
            ? Text("\(String(item.title)), \(String(detail)), Neu", bundle: .main)
            : Text("\(String(item.title)), \(String(detail))", bundle: .main)
    }

    // MARK: - Szenenbild und Plakat

    /// Bild und Auslauf. Die Höhe kommt aus `metrics` und nie aus dem Inhalt.
    private var imageArea: some View {
        Color.clear
            .frame(height: metrics.imageHeight)
            .overlay { imageLayer }
            .overlay { fadeLayer }
            .overlay(alignment: .top) { topScrim }
            .clipped()
            .designMeasured("stage.image")
    }

    private var request: HomeStageMetrics.ImageRequest? {
        metrics.imageRequest(for: item, isUnavailable: isImageUnavailable)
    }

    /// Das Bild der Folie innerhalb der festen Bühnenhöhe. Ohne passendes Bild der Rückfall: Plakat
    /// scharf und eingepasst auf seiner weichen Fassung, ohne Plakat eine flache Fläche (Plan 4.7).
    @ViewBuilder
    private var imageLayer: some View {
        if let request, let url = URL(string: request.urlString) {
            CachedPosterImage(
                url: url,
                targetSize: request.size,
                onUnavailable: onImageUnavailable.map { report in { report(request.urlString, $0) } },
                fillsTarget: request.fillsTarget,
                contentWithBitmap: { image, bitmap in
                    if request.fillsTarget {
                        // `Color.clear` gibt die Größe vor: Der Überstand des Füllens verschöbe sonst den Schatten.
                        Color.clear
                            .overlay { image.resizable().scaledToFill() }
                            .clipped()
                            .overlay { sceneScrim(bitmap: bitmap) }
                            .reportsShownScene(url, in: $shownScene)
                    } else {
                        fittedPoster(image, bitmap: bitmap)
                            .overlay { if metrics.overlaysPoster { sceneScrim(bitmap: bitmap) } }
                    }
                },
                placeholder: { emptySurface.overlay { if metrics.overlaysPoster { floorFade } } }
            )
            .id(url)
        } else {
            emptySurface
        }
    }

    /// Schatten hinter dem Infoblock, gemessen an diesem Bild; Teil des Bildinhalts, damit er mit ihm kommt und geht.
    @ViewBuilder
    private func sceneScrim(bitmap: CGImage) -> some View {
        if let scrim = metrics.sceneScrim { StageSceneScrimLayer(scrim: scrim, bitmap: bitmap) }
    }

    /// Plakat scharf, bei leicht abweichendem Format randlos (`PosterFit`), sonst eingepasst und dahinter **dieselbe Bitmap** als winzige, hochskalierte Fassung
    /// (`SoftPosterBackdrop`) mit Abdunklung — keine Live-Unschärfe im Scroll-Inhalt (Plan 9),
    /// ein Bildauftrag, kein zweiter Abruf.
    ///
    /// **Der Grund ist `background`, nicht Geschwister im `ZStack`:** Ein Geschwister mit
    /// `scaledToFill` meldet seine überstehende Größe (466 × 699 statt 466 × 572), der `ZStack` wuchs
    /// darauf, und das Plakat wurde mit dieser Größe eingepasst — es füllte die Breite und wurde
    /// beschnitten (Duo, Messtest `aHeightLimitedPosterIsFittedInTheMiddleNotFilled`). Ein
    /// `background` verändert die Größe des Plakats nicht.
    private func fittedPoster(_ image: Image, bitmap: CGImage) -> some View {
        let fills = PosterFit.fills(
            imageSize: CGSize(width: bitmap.width, height: bitmap.height),
            area: CGSize(width: metrics.drawnWidth, height: metrics.imageHeight)
        )
        return PosterInArea(image: image, fills: fills)
            .designMeasured("stage.fitted")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if !fills {
                    SoftPosterBackdrop(bitmap: bitmap)
                        .designMeasured("stage.backdrop")
                }
            }
    }

    /// Fläche 2 ohne Bild; außerhalb des Szenenbilds mit der Initiale des Titels, wie im Detailkopf. Der Titel selbst
    /// steht im Infoblock.
    private var emptySurface: some View {
        ZStack {
            DesignTokens.surface2(for: colorScheme)
            if metrics.arrangement != .scene {
                Text(verbatim: TVProgrammheftLayout.initial(of: item.title))
                    .font(TextRole.display.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .designMeasured("stage.initial")
            }
        }
    }

    /// Weicher Auslauf in den Boden der Bühne (Plan 5.2, E5 (a)); ein Bild der Kinobühne bringt seinen Schatten selbst mit.
    @ViewBuilder
    private var fadeLayer: some View {
        if !drawsSceneImage, !(metrics.overlaysPoster && request != nil) { floorFade }
    }

    @ViewBuilder
    private var floorFade: some View {
        if let fade = metrics.fade(scheme: colorScheme, increasedContrast: contrast == .increased) {
            Rectangle()
                .fill(fade.gradient(color: DesignTokens.background(for: colorScheme)))
        }
    }

    /// Füllt ein Szenenbild die Bühne? Dann steht der Infoblock mit Lichthof auf dem dunklen Grund im Bild (Kinobühne,
    /// vorher B-998 nur Lichthof); Plakat-Rückfall und „ohne Bild“ behalten den Auslauf.
    var drawsSceneImage: Bool {
        guard metrics.arrangement == .scene, let request, request.fillsTarget else { return false }
        return ShownScene.isShowing(shownScene, requested: request.urlString)
    }

    /// Steht der Infoblock auf einem Bild? Szenenbild (gezeichnet) oder Plakat der Kinobühne im schmalen Fenster.
    var textOnImage: Bool { drawsSceneImage || (metrics.overlaysPoster && request != nil) }

    /// Leichter Kopfschatten für Wortmarke und Statusleiste (B-427) über beliebig hellem Bild.
    private var topScrim: some View {
        LinearGradient(
            colors: [Color.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom
        )
        .frame(height: Spacing.s96 + Spacing.s24)
        .allowsHitTesting(false)
    }
}

// MARK: - Zweigeteilt (A15)

extension HeroBannerView {
    /// Plakat rechts an der Randlinie; dahinter über die ganze Bühne seine weiche Fassung mit der Bodenfarbe
    /// darüber — derselbe Grund wie im zweigeteilten Detailkopf (`SplitStageCover`).
    private var splitPosterArea: some View {
        ZStack(alignment: .topLeading) {
            splitCover(bitmap: nil, identity: nil)
            splitPoster
                .padding(.leading, metrics.splitPosterLeading)
                .padding(.top, metrics.splitTopClearance)
        }
    }

    private func splitCover(bitmap: CGImage?, identity: URL?) -> some View {
        SplitStageCover(
            bitmap: bitmap, identity: identity,
            cover: metrics.splitCover(scheme: colorScheme, increasedContrast: contrast == .increased),
            solidStart: metrics.splitSolidStart,
            size: CGSize(width: metrics.drawnWidth, height: metrics.stageHeight)
        )
        // Der Fuß liegt unter dem scharfen Plakat, sonst bleichte er dessen Unterkante aus.
        .overlay {
            Rectangle().fill(metrics.pageFoot().gradient(color: footColor))
        }
    }

    @ViewBuilder
    private var splitPoster: some View {
        let size = metrics.splitPosterSize
        let corner = RoundedRectangle(cornerRadius: Radius.current.card, style: .continuous)
        Group {
            if let request, let url = URL(string: request.urlString) {
                CachedPosterImage(
                    url: url,
                    targetSize: request.size,
                    onUnavailable: onImageUnavailable.map { report in { report(request.urlString, $0) } },
                    contentWithBitmap: { image, bitmap in
                        let source = CGSize(width: bitmap.width, height: bitmap.height)
                        PosterInArea(image: image, fills: PosterFit.fills(imageSize: source, area: size))
                            .frame(width: size.width, height: size.height)
                            .background(DesignTokens.surface2(for: colorScheme))
                            .clipShape(corner)
                            // Nach dem Beschnitt, damit der Grund nicht auf das Plakat begrenzt wird.
                            .background(alignment: .topLeading) {
                                splitCover(bitmap: bitmap, identity: url)
                                    .offset(x: -metrics.splitPosterLeading, y: -metrics.splitTopClearance)
                                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                            }
                    },
                    placeholder: { emptySurface.frame(width: size.width, height: size.height).clipShape(corner) }
                )
                .id(url)
            } else {
                emptySurface.frame(width: size.width, height: size.height).clipShape(corner)
            }
        }
        .frame(width: size.width, height: size.height)
        .designMeasured("stage.poster")
    }
}

// MARK: - Infoblock

extension HeroBannerView {
    /// Titelblock, Wertungen und Knopf, unten bündig über dem Punkteband. Die **Fläche** ist fest (`infoBlockHeight`)
    /// und der Knopf steht immer an derselben Stelle; fehlen einer Folie Angaben oder Wertungen, entfällt nur deren
    /// Zeile, und der Titel rückt nach unten — keine leere Lücke zwischen Titel und Knopf. Der Text ist stumm und lässt
    /// Tipps zur Bühne durch; nur der Knopf ist ein eigenes Ziel.
    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: metrics.headerBlocks) {
            Spacer(minLength: 0)
            titleBlock
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if !ratings.isEmpty {
                StageRatingRow(ratings: ratings, rowHeight: metrics.ratingRowHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            actions()
                .frame(width: metrics.actionRowWidth, height: metrics.actionRowHeight)
                .designMeasured("stage.actions")
        }
        .frame(width: metrics.textBlockWidth, height: metrics.infoBlockHeight, alignment: .topLeading)
        .environment(\.textOnImage, textOnImage)
        .designMeasured("stage.info")
        .padding(.leading, metrics.contentLeading)
        .padding(.bottom, metrics.footInset)
    }

    /// Überzeile, Titel und Angaben in natürlicher Höhe, höchstens der des Detailkopfs (zweizeiliger Titel).
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            overlineRow
            Text(item.title)
                .font(TextRole.display.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(TextRole.displayLineLimit)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                .stageHalo()
            if meta.hasAny {
                DetailMetaRow(
                    content: meta, dropsGenre: metrics.dropsGenre,
                    lineHeight: StageTextMetrics.metaLineHeight(metrics.dynamicTypeSize)
                )
            }
        }
        .frame(width: metrics.textBlockWidth, alignment: .bottomLeading)
        .frame(maxHeight: metrics.titleBlockHeight, alignment: .bottomLeading)
        .designMeasured("stage.text")
    }

    /// Überzeile „FILM"/„SERIE", daneben „NEU" bei echter Datengrundlage.
    private var overlineRow: some View {
        HStack(spacing: Spacing.s8) {
            Text(item.kind == .series ? "Serie" : "Film", bundle: .main)
                .font(TextRole.small.font)
                .textCase(.uppercase)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: textOnImage))
                .stageHalo()
            if showsNewBadge { PosterBadge(.new).fixedSize() }
        }
    }
}

extension HeroBannerView where Actions == EmptyView {
    /// Ohne Knopf; die Fläche der Knopfreihe bleibt reserviert.
    public init(
        item: CatalogItem,
        metrics: HomeStageMetrics,
        showsNewBadge: Bool = false,
        meta: DetailMetaRow.Content = DetailMetaRow.Content(),
        ratings: [DetailRating] = [],
        onTap: @escaping () -> Void
    ) {
        self.init(
            item: item, metrics: metrics, showsNewBadge: showsNewBadge, meta: meta, ratings: ratings,
            onTap: onTap, actions: { EmptyView() }
        )
    }
}

/// **Wertungsreihe der Bühne:** dieselben Kapseln wie im Detailkopf, aber ohne Scrollen — eine scrollende Reihe
/// schluckte den waagerechten Folienwisch. Gezeigt werden so viele ganze Kapseln, wie in die Breite passen, in der
/// Reihenfolge des Detailkopfs; die Ansage der Bühne nennt alle. Die Höhe steht auch ohne Wertung.
struct StageRatingRow: View {
    let ratings: [DetailRating]
    let rowHeight: CGFloat

    var body: some View {
        Group {
            if ratings.isEmpty {
                Color.clear
            } else {
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(stride(from: ratings.count, through: 1, by: -1)), id: \.self) { count in
                        row(Array(ratings.prefix(count)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
        .designMeasured("stage.ratings")
    }

    private func row(_ shown: [DetailRating]) -> some View {
        HStack(spacing: GridMetrics(windowWidth: 0).chip.gap) {
            ForEach(shown) { rating in
                RatingCapsule(value: rating.value, source: rating.source, logo: rating.logo)
                    .designMeasured("stage.rating.\(rating.id)")
            }
        }
        .fixedSize()
    }
}

#endif

/// Übergang der dunklen, bildschirmfüllenden Bühne in den Boden der Seite: hängt unter der Bühne und verschiebt nichts.
public struct StagePageTransition: View {
    let height: CGFloat
    let stage: ColorScheme
    let page: ColorScheme

    public init(height: CGFloat, stage: ColorScheme, page: ColorScheme) {
        self.height = height
        self.stage = stage
        self.page = page
    }

    public var body: some View {
        LinearGradient(
            colors: [DesignTokens.background(for: stage), DesignTokens.background(for: page)],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: height)
        .offset(y: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

#if !os(tvOS)
/// **Grund der zweigeteilten Köpfe** (Detailseite und Start-Bühne): die weiche Fassung des Plakats, darüber die
/// Bodenfarbe mit `cover`, ab `solidStart` bis zum Fuß auf volle Deckung auslaufend. Ohne Plakat Fläche 2.
struct SplitStageCover: View {
    let bitmap: CGImage?
    let identity: URL?
    let cover: Double
    let solidStart: CGFloat
    let size: CGSize

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let floor = DesignTokens.background(for: colorScheme)
        ZStack {
            if let bitmap {
                SoftPosterBackdrop(bitmap: bitmap, identity: identity)
            } else {
                DesignTokens.surface2(for: colorScheme)
            }
            Rectangle().fill(LinearGradient(
                stops: [
                    Gradient.Stop(color: floor.opacity(cover), location: 0),
                    Gradient.Stop(color: floor.opacity(cover), location: solidStart),
                    Gradient.Stop(color: floor.opacity(1), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            ))
        }
        .frame(width: size.width, height: size.height)
    }
}

#endif
