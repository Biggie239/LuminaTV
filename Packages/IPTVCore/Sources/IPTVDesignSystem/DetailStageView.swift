import SwiftUI

#if !os(tvOS)
/// **Detailkopf auf iPhone und iPad** (Kinobühne, Nutzerentscheide 2026-12-22): dieselbe Bühne wie auf der Startseite
/// (`HeroBannerView`), in Hell und Dunkel immer dunkel mit heller Schrift. Nur iOS/iPadOS — das Apple TV hat mit
/// `TVDetailStageView` eine eigene.
///
/// Drei Aufbauten (`DetailStageMetrics.Arrangement`): **Szenenbild** füllt den Kopf, **gestapeltes Plakat** steht
/// unbeschnitten oben, sonst steht das **Plakat rechts**. Der Infoblock (Überzeile, Titel, Angaben, Wertungen, Knopfreihe)
/// liegt immer an derselben Stelle, unten bündig. Fehlt das Szenenbild, steht das Plakat an seinem Platz im
/// Plakat-Aufbau. Alle Maße kommen aus `metrics` und hängen nie am Inhalt (B-427).
///
/// Inhalte kommen als Werte und Closures; die Knopfreihe (Abspielen mit Startwahl, Fortschritt) bleibt Sache des Screens
/// (`actions`) und bekommt genau die reservierte Höhe und Breite.
///
/// **VoiceOver:** Bild, Schatten und Grund sind stumm. Der Titel ist eine Überschrift; Meta-Zeile und jede Wertung sind je
/// ein Element. Der Titelblock ist hier — anders als auf der Start-Bühne — **nicht** versteckt.
public struct DetailStageView<Actions: View>: View {
    /// Art des Titels für die Überzeile.
    public enum Kind: Sendable {
        case film
        case series
    }

    public let metrics: DetailStageMetrics
    public let kind: Kind
    public let title: String
    /// Solange `true`, steht der Titelblock unsichtbar an seinem Platz (B-972): Er erscheint mit allen Angaben zusammen.
    public let isTitleHeld: Bool
    public let meta: DetailMetaRow.Content
    public let ratings: [DetailRating]
    /// Szenenbild- und Plakat-Adresse nach Güte (ohne endgültig tote Adressen).
    public let sceneURL: String?
    public let posterURL: String?
    /// Meldet einen endgültigen Ladefehler (Adresse der Bildkette, Art) an den Aufrufer
    /// (`markPosterUnavailable`).
    public var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    /// Unter „Automatisch“: das Gegenbild (die andere Darstellung desselben Titels) auf die Platte holen,
    /// damit das Drehen ohne Netz auskommt (B-898 R3b). Sonst `false`.
    public let warmsCounterpart: Bool
    @ViewBuilder public let actions: () -> Actions

    /// Modus der Seite; der Kopf selbst zeichnet in `colorScheme`, nur sein Fuß läuft in den Seitenboden.
    @Environment(\.colorScheme) private var pageScheme
    @Environment(\.colorSchemeContrast) private var contrast
    /// Adressen der Bildkette, deren große Variante (`w780`) gescheitert ist: Der Kopf lädt dann das Original.
    @State private var enlargedFailed: Set<String> = []
    /// Das Szenenbild, das gerade wirklich zu sehen ist (B-998).
    @State private var shownScene: ShownScene?

    public init(
        metrics: DetailStageMetrics,
        kind: Kind,
        title: String,
        isTitleHeld: Bool = false,
        meta: DetailMetaRow.Content,
        ratings: [DetailRating],
        sceneURL: String?,
        posterURL: String?,
        onImageUnavailable: ((String, PosterFailureKind) -> Void)? = nil,
        warmsCounterpart: Bool = false,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.metrics = metrics
        self.kind = kind
        self.title = title
        self.isTitleHeld = isTitleHeld
        self.meta = meta
        self.ratings = ratings
        self.sceneURL = sceneURL
        self.posterURL = posterURL
        self.onImageUnavailable = onImageUnavailable
        self.warmsCounterpart = warmsCounterpart
        self.actions = actions
    }

    public var body: some View {
        artwork
            .accessibilityHidden(true)
            .frame(height: metrics.headHeight)
            .clipped()
            .designMeasured("detail.stage")
            .overlay(alignment: .bottomLeading) { infoBlock }
            .environment(\.colorScheme, colorScheme)
            .overlay(alignment: .bottom) { transitionBelowStage }
            .task(id: counterpartURL) {
                // Nur auf die Platte, nie in den Arbeitsspeicher; ein Fehlschlag ist folgenlos (das Drehen lädt dann einmal nach).
                guard let counterpartURL else { return }
                _ = await PosterImagePreheater.shared.warmDisk(url: counterpartURL)
            }
    }

    /// Modus der Bühne: immer dunkel, wie auf der Startseite.
    private var colorScheme: ColorScheme { HomeStageMetrics.stageScheme }
    private var floor: Color { DesignTokens.background(for: colorScheme) }

    // MARK: - Bild und Grund

    private var request: DetailStageMetrics.ImageRequest? {
        metrics.imageRequest(scene: sceneURL, poster: posterURL, enlargedFailed: enlargedFailed)
    }

    /// Steht ein Plakat (oder sein leerer Platz) neben dem Infoblock?
    private var showsSidePoster: Bool {
        !metrics.isStacked && (metrics.arrangement == .split || request?.isPoster == true)
    }

    /// Liegt hinter dem Infoblock gerade ein Bild? Dann trägt er den Lichthof, zusätzlich zum Schatten.
    private var textOnImage: Bool {
        guard let request, !showsSidePoster else { return false }
        return request.isPoster || ShownScene.isShowing(shownScene, requested: request.urlString)
    }

    @ViewBuilder
    private var artwork: some View {
        if showsSidePoster {
            sidePosterArea
        } else {
            floor
                .overlay(alignment: .top) { imageLayer }
                .overlay { pageFoot }
                .overlay(alignment: .top) { topScrim }
        }
    }

    /// Szenenbild füllend oder Plakat gestapelt, jeweils mit seinem eigenen Schatten; ohne Bild die leere Fläche.
    @ViewBuilder
    private var imageLayer: some View {
        if let request, let url = URL(string: request.urlString) {
            CachedPosterImage(
                url: url,
                targetSize: request.size,
                onUnavailable: { handleFailure(of: request, kind: $0) },
                fillsTarget: request.fillsTarget,
                contentWithBitmap: { image, bitmap in
                    if request.isPoster {
                        FittedDetailPoster(
                            image: image, bitmap: bitmap, url: url, fitted: request.size,
                            area: CGSize(width: metrics.drawnWidth, height: request.size.height),
                            scrim: metrics.sceneScrim(onPoster: true)
                        )
                        .frame(height: request.size.height)
                        .frame(maxHeight: .infinity, alignment: .top)
                    } else {
                        // `Color.clear` gibt die Größe vor: Der Überstand des Füllens verschöbe sonst den Schatten.
                        Color.clear
                            .overlay { image.resizable().scaledToFill() }
                            .clipped()
                            .overlay { StageSceneScrimLayer(scrim: metrics.sceneScrim(onPoster: false), bitmap: bitmap) }
                            .reportsShownScene(url, in: $shownScene)
                    }
                },
                placeholder: { emptyStage }
            )
            .id(url)
        } else {
            emptyStage
        }
    }

    private var emptyStage: some View {
        emptySurface.overlay {
            Rectangle().fill(metrics.emptyFade(increasedContrast: contrast == .increased).gradient(color: floor))
        }
    }

    /// Fläche 2; im Plakat-Aufbau mit der Initiale, sobald der Titel steht.
    private var emptySurface: some View {
        ZStack {
            DesignTokens.surface2(for: colorScheme)
            if metrics.arrangement != .scene, !isTitleHeld {
                Text(verbatim: TVProgrammheftLayout.initial(of: title))
                    .font(TextRole.display.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .designMeasured("detail.initial")
            }
        }
    }

    /// Fuß des Kopfes: läuft in den Boden der Seite, bildschirmfüllend in den eigenen dunklen Boden.
    private var pageFoot: some View {
        let color = DesignTokens.background(for: metrics.stage.fillsWindow ? colorScheme : pageScheme)
        return Rectangle().fill(metrics.stage.pageFoot().gradient(color: color))
    }

    /// Bildschirmfüllend liegt der Übergang in die Seite unter dem Kopf, im Abstand zum ersten Abschnitt.
    @ViewBuilder
    private var transitionBelowStage: some View {
        if metrics.stage.fillsWindow {
            StagePageTransition(height: metrics.grid.stageToFirstSection, stage: colorScheme, page: pageScheme)
        }
    }

    /// Leichter Kopfschatten für Uhr und Glasknöpfe über beliebig hellem Bild (B-427).
    private var topScrim: some View {
        LinearGradient(colors: [Color.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
            .frame(height: Spacing.s96 + Spacing.s24)
    }
}

// MARK: - Plakat neben dem Infoblock

extension DetailStageView {
    /// Plakat rechts an der Randlinie; dahinter über den ganzen Kopf seine weiche Fassung mit der Bodenfarbe darüber.
    private var sidePosterArea: some View {
        floor
            .overlay(alignment: .topLeading) { sideCover(bitmap: nil, identity: nil) }
            .overlay(alignment: .topLeading) {
                sidePoster
                    .padding(.leading, metrics.sidePosterLeading)
                    .padding(.top, metrics.sidePosterTop)
            }
    }

    /// Der Fuß liegt unter dem scharfen Plakat, sonst bleichte er dessen Unterkante aus.
    private func sideCover(bitmap: CGImage?, identity: URL?) -> some View {
        SplitStageCover(
            bitmap: bitmap, identity: identity,
            cover: metrics.sideCover(increasedContrast: contrast == .increased),
            solidStart: metrics.sideSolidStart,
            size: CGSize(width: metrics.drawnWidth, height: metrics.headHeight)
        )
        .overlay { pageFoot }
    }

    private var sidePoster: some View {
        let size = metrics.sidePosterSize
        let corner = RoundedRectangle(cornerRadius: Radius.current.card, style: .continuous)
        return Group {
            if let request, let url = URL(string: request.urlString) {
                CachedPosterImage(
                    url: url,
                    targetSize: request.size,
                    onUnavailable: { handleFailure(of: request, kind: $0) },
                    contentWithBitmap: { image, bitmap in
                        FittedDetailPoster(
                            image: image, bitmap: bitmap, url: url, fitted: size, area: size
                        )
                        .frame(width: size.width, height: size.height)
                        .clipShape(corner)
                        // Nach dem Beschnitt, damit der weiche Grund nicht auf das Plakat begrenzt wird.
                        .background(alignment: .topLeading) {
                            sideCover(bitmap: bitmap, identity: url)
                                .offset(x: -metrics.sidePosterLeading, y: -metrics.sidePosterTop)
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
        .designMeasured("detail.poster")
    }
}

// MARK: - Infoblock und Bildkette

extension DetailStageView {
    /// Titelblock, Wertungen und Knopfreihe, unten bündig: Die Knopfreihe steht immer an derselben Stelle, entfällt eine
    /// Zeile, rückt der Text darüber nach unten.
    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: metrics.headerBlocks) {
            titleBlock.padding(.leading, metrics.contentLeading)
            if metrics.reservesRatingRow { ratingRow }
            actionRow.padding(.leading, metrics.contentLeading)
        }
        .environment(\.textOnImage, textOnImage)
        .padding(.bottom, metrics.stage.footInset)
    }

    /// Überzeile, Titel (Display, schrumpft bis 80 %) und Meta-Zeile in natürlicher Höhe, höchstens `titleBlockHeight`.
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: metrics.grid.textLines) {
            Text(kind == .series ? "Serie" : "Film", bundle: .main)
                .font(TextRole.small.font)
                .textCase(.uppercase)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: textOnImage))
                .stageHalo()
                .accessibilityHidden(true)
                .designMeasured("detail.overline")
            Text(verbatim: title)
                .font(TextRole.display.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(metrics.titleLineLimit)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                .stageHalo()
                .accessibilityAddTraits(.isHeader)
            if metrics.reservesMetaRow {
                DetailMetaRow(
                    content: meta, dropsGenre: metrics.dropsGenre,
                    lineHeight: StageTextMetrics.metaLineHeight(metrics.dynamicTypeSize)
                )
            }
        }
        .frame(width: metrics.textBlockWidth, alignment: .bottomLeading)
        .frame(maxHeight: metrics.titleBlockHeight, alignment: .bottomLeading)
        .fixedSize(horizontal: false, vertical: true)
        .designMeasured("detail.text")
        .opacity(isTitleHeld ? 0 : 1)
    }

    /// Gestapelt scrollt die Reihe über die volle Fensterbreite, neben dem Plakat in der Textspalte.
    private var ratingRow: some View {
        DetailRatingRow(
            ratings: ratings, rowHeight: metrics.ratingRowHeight,
            leading: metrics.isStacked ? metrics.contentLeading : 0, trailing: metrics.isStacked ? metrics.contentTrailing : 0
        )
        .frame(width: metrics.isStacked ? metrics.drawnWidth : metrics.textBlockWidth)
        .padding(.leading, metrics.isStacked ? 0 : metrics.contentLeading)
    }

    /// Die Knopfreihe des Screens in der reservierten Höhe und Breite. Die Fläche steht **auch ohne Knopf**
    /// (Ladezustand, Serie ohne Folge), sonst spränge der Text darüber beim Eintreffen des Knopfes (B-898 R5b).
    private var actionRow: some View {
        Color.clear
            .frame(width: metrics.actionRowWidth, height: metrics.actionRowHeight)
            .overlay(alignment: .leading) { actions() }
            .designMeasured("detail.actions")
    }

    /// Fehler eines Bildauftrags: Die große Variante fällt auf das Original zurück, alles andere geht an die Bildkette.
    private func handleFailure(of request: DetailStageMetrics.ImageRequest, kind: PosterFailureKind) {
        switch request.failureAction {
        // Auch nach einem vorübergehenden Fehler sofort das Original zeigen (statt der Fläche); die große
        // Variante wird erst beim nächsten Besuch wieder versucht (bewusst, PR #755).
        case .retryWithOriginal(let original): enlargedFailed.insert(original)
        case .report(let address): onImageUnavailable?(address, kind)
        }
    }

    /// Die Gegenadresse, solange „Automatisch“ gilt (`DetailStageMetrics.counterpartImageURLString`).
    private var counterpartURL: URL? {
        guard warmsCounterpart,
              let string = metrics.counterpartImageURLString(
                  scene: sceneURL, poster: posterURL, enlargedFailed: enlargedFailed
              ) else { return nil }
        return URL(string: string)
    }
}

// MARK: - Eingepasstes Plakat

/// Plakat scharf: bei leicht abweichendem Format randlos (`PosterFit`), sonst eingepasst auf **derselben Bitmap** als weicher Fassung
/// (`SoftPosterBackdrop`, keine Live-Unschärfe, kein zweiter Abruf). Ein kleines Anbieterplakat (Quellbreite
/// unter 400 px, `DetailStageMetrics.isSmallPoster`) wird höchstens 2-fach vergrößert und steht mittig
/// auf der weichen Fassung; die Fläche behält ihre Größe (der Kopf springt nicht).
///
/// **Der Grund ist `background`, nicht Geschwister im `ZStack`:** Ein Geschwister mit `scaledToFill`
/// meldete seine überstehende Größe, und das Plakat wurde mit ihr eingepasst — es füllte die Breite und wurde
/// beschnitten. Ein `background` verändert die Größe des Plakats nicht (siehe `HeroBannerView`).
private struct FittedDetailPoster: View {
    let image: Image
    let bitmap: CGImage
    let url: URL
    /// Größe eines eingepassten 2:3-Plakats.
    let fitted: CGSize
    /// Die ganze Fläche, die das Plakat bei passendem Format randlos füllt (`PosterFit`).
    let area: CGSize
    /// Schatten hinter dem Infoblock, wenn er auf dem Plakat liegt.
    var scrim: StageSceneScrim?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var sourceSize: CGSize?

    private struct SourceKey: Hashable {
        let url: URL
        let bitmapWidth: Int
    }

    private var isSmall: Bool {
        DetailStageMetrics.isSmallPoster(sourcePixelWidth: sourceSize.map { Int($0.width) })
    }

    var body: some View {
        let small = isSmall
        let size = small
            ? DetailStageMetrics.smallPosterSize(
                fitted: fitted, sourcePixelSize: sourceSize ?? .zero, displayScale: displayScale
            )
            : nil
        let fills = !small && PosterFit.fills(imageSize: CGSize(width: bitmap.width, height: bitmap.height), area: area)
        PosterInArea(image: image, fills: fills)
            .frame(width: size?.width, height: size?.height)
            .designMeasured("detail.fitted")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // Randlos füllend wäre der weiche Grund verdeckt und nur Kosten.
                if !fills {
                    SoftPosterBackdrop(bitmap: bitmap, identity: url)
                        .designMeasured("detail.backdrop")
                }
            }
            .overlay { shadow(isMeasurable: sourceSize != nil && fills) }
            // Die Quellbreite kommt aus den Kopfdaten der Platte (kein Netz): Sie ist da, sobald das
            // Bild geladen ist. Unbekannt zählt als groß.
            .task(id: SourceKey(url: url, bitmapWidth: bitmap.width)) {
                let size = await PosterImagePreheater.shared.sourcePixelSize(for: url, allowNetwork: false)
                // Eine abgelöste Abfrage kehrt mit `nil` zurück und darf die bekannte Größe nicht löschen.
                guard !Task.isCancelled else { return }
                sourceSize = size
            }
    }

    /// **Gemessen wird nur, was auch so gezeichnet ist:** ein Plakat, das seine Fläche füllt. Steht hinter ihm die weiche Fassung
    /// (kleines oder eingepasstes Plakat) oder ist die Quellgröße noch offen, liegt unter dem Text etwas anderes als der gemessene
    /// Ausschnitt — dann gilt die volle Deckung.
    @ViewBuilder
    private func shadow(isMeasurable: Bool) -> some View {
        if let scrim {
            if isMeasurable {
                StageSceneScrimLayer(scrim: scrim, bitmap: bitmap)
            } else {
                Rectangle().fill(
                    scrim.fade(coverage: ImageFade.stageScrimCoverage(increasedContrast: contrast == .increased))
                        .gradient(color: DesignTokens.background(for: HomeStageMetrics.stageScheme))
                )
            }
        }
    }
}

// MARK: - Erster Abschnitt unter dem Kopf

extension View {
    /// Der erste Abschnitt unter dem Kopf: Abstand aus `DetailStageMetrics.firstSectionTopSpacing`
    /// (zwischen Knopfreihe und Abschnitt immer `GridMetrics.stageToFirstSection`) und die Messmarke
    /// `detail.firstSection` für die Messtests.
    public func detailFirstSection(_ metrics: DetailStageMetrics) -> some View {
        designMeasured("detail.firstSection")
            .padding(.top, metrics.firstSectionTopSpacing)
    }
}

#endif
