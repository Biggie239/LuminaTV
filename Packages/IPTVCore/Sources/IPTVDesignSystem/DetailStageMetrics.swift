import CoreGraphics
import SwiftUI

/// **Maße des Detailkopfs auf iPhone und iPad** (Kinobühne, Nutzerentscheide 2026-12-22) — eine reine Rechnung ohne
/// Rendering: Fenster und Schriftgröße hinein, Höhen und Spalten heraus.
///
/// **Der Kopf ist die Start-Bühne:** Höhe, Fußabstand und „bildschirmfüllend“ kommen aus `HomeStageMetrics` (`stage`), immer
/// aus deren Szenenbild-Aufbau. Szenenbild und Plakat sind damit in jedem Fenster gleich hoch, und Infoblock und
/// „Abspielen“ stehen an derselben Stelle; die Darstellung entscheidet nur, welches Bild wo liegt.
///
/// **Die Höhe hängt nie am Inhalt** (B-427): weder am Titel noch an Angaben, Wertungen oder nachgeladenen Daten. Der
/// Infoblock steht unten bündig; entfällt eine Zeile, rückt nur der Text darüber nach unten.
///
/// Apple TV rechnet mit `TVDetailStageMetrics`.
public struct DetailStageMetrics: Equatable, Sendable {
    /// Aufbau des Kopfes.
    public enum Arrangement: Equatable, Sendable {
        /// Szenenbild füllt den Kopf.
        case scene
        /// Gestapelt: das Plakat steht unbeschnitten oben, der Infoblock liegt auf seinem Fuß (schmales Fenster und
        /// Bedienungshilfe-Schrift, solange der Kopf das Fenster nicht füllt).
        case poster
        /// Plakat rechts an der Randlinie, links der Infoblock an derselben Stelle wie im Szenenbild.
        case split
    }

    // MARK: - Konstanten

    /// Eingepasstes Plakat der Start-Bühne im breiten Fenster: Breite × 0,42, höchstens 62 % der sichtbaren Höhe.
    public static let wideSceneAspect: CGFloat = 0.42
    public static let wideSceneMaxHeightShare: CGFloat = 0.62
    /// Plakat: Breite × 1,5 (2:3).
    public static let posterAspect: CGFloat = HomeStageMetrics.posterAspect
    /// Band unter dem oberen Sicherheitsrand über dem Plakat (auf der Startseite steht dort die Wortmarke).
    public static let topBand: CGFloat = HomeStageMetrics.wordmarkBand
    /// Spalten der Knopfreihe ab Klasse M (von 12).
    public static let actionColumns = 4
    /// Titelzeilen bei Bedienungshilfe-Schrift, wenn der Kopf den Platz hat (Nutzerentscheid 2026-12-22).
    public static let accessibilityTitleLines = 3
    /// Wertungsreihe: Inhaltshöhe und Trefferfläche für Bedienungshilfen (Fassung 2, Punkt 13).
    public static let ratingRowContentHeight: CGFloat = Spacing.s32
    public static let ratingRowHitHeight: CGFloat = Spacing.s48 - Spacing.s4
    /// Plakate unter dieser Quellbreite (Pixel) zählen als „klein" (`PosterStageDecision`).
    public static let smallPosterPixelWidth = PosterStageDecision.minimumStagePosterPixelWidth
    /// Ein kleines Plakat wird höchstens so oft vergrößert (in Displaypixeln gerechnet).
    public static let smallPosterMaxZoom: CGFloat = 2
    /// Spalten des Folien-Standbilds: 2 von 6 (Klasse S) beziehungsweise 3 von 12.
    public static let episodeArtworkColumnsCompact = 2
    public static let episodeArtworkColumnsRegular = 3
    /// Abstand der Mitte der Systemleiste von ihrer Unterkante (Knöpfe 44 hoch plus Luft).
    static let toolbarHalfHeight: CGFloat = Spacing.s24 + Spacing.s4

    // MARK: - Eingabe und Ergebnis

    /// Die Start-Bühne desselben Fensters (Szenenbild-Aufbau): Höhe, Ränder, Fuß und Übergang in die Seite.
    public let stage: HomeStageMetrics
    public let arrangement: Arrangement
    /// Zeilen des Titels: zwei, bei Bedienungshilfe-Schrift drei, wenn sie in den Kopf passen.
    public let titleLineLimit: Int
    /// Stehen Meta-Zeile und Wertungsreihe? Ja mit Angaben und solange welche kommen können (`DetailHeadReservation`).
    public let reservesMetaRow: Bool
    public let reservesRatingRow: Bool

    public var grid: GridMetrics { stage.grid }
    public var dynamicTypeSize: DynamicTypeSize { stage.dynamicTypeSize }
    /// Gezeichnete Breite: sicherer Bereich plus beide seitlichen Ränder. Bild und Bildauftrag rechnen mit ihr.
    public var drawnWidth: CGFloat { stage.drawnWidth }
    /// Linke Randlinie von Infoblock und Seiteninhalt.
    public var contentLeading: CGFloat { stage.contentLeading }
    /// Rechte Randlinie ab der rechten Kante der gezeichneten Fläche.
    public var contentTrailing: CGFloat { stage.trailingInset + grid.margin }
    /// Abstand zwischen den Blöcken im Kopf (Titelblock, Wertungen, Knöpfe).
    public var headerBlocks: CGFloat { stage.headerBlocks }
    /// Höhe des ganzen Kopfes ab Oberkante des Bildschirms.
    public var headHeight: CGFloat { stage.stageHeight }

    /// Rechnet die Maße. `windowWidth` ist die **sichere** Breite, `leadingInset`/`trailingInset` die seitlichen
    /// Sicherheitsränder daneben. `visibleHeight` reicht von der Oberkante des Bildschirms bis zum unteren Sicherheitsrand
    /// (0 = noch nicht gemessen), `bottomInset` ist dieser Rand.
    public init(
        arrangement requested: Arrangement,
        windowWidth: CGFloat,
        visibleHeight: CGFloat = 0,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0,
        leadingInset: CGFloat = 0,
        trailingInset: CGFloat = 0,
        dynamicTypeSize: DynamicTypeSize = .large,
        reservesMetaRow: Bool = true,
        reservesRatingRow: Bool = true
    ) {
        let stage = HomeStageMetrics(
            arrangement: .scene, windowWidth: windowWidth, visibleHeight: visibleHeight, topInset: topInset,
            bottomInset: bottomInset, leadingInset: leadingInset, trailingInset: trailingInset, dynamicTypeSize: dynamicTypeSize
        )
        self.stage = stage
        self.arrangement = requested == .scene ? .scene : (Self.isStacked(stage) ? .poster : .split)
        self.reservesMetaRow = reservesMetaRow
        self.reservesRatingRow = reservesRatingRow
        let extraLine = StageTextMetrics.titleLineHeight(dynamicTypeSize)
        let hasRoom = stage.topInset + Self.topBand + stage.infoBlockHeight + extraLine + stage.footInset <= stage.stageHeight
        self.titleLineLimit = dynamicTypeSize.isAccessibilitySize && hasRoom
            ? Self.accessibilityTitleLines : TextRole.displayLineLimit
    }

    /// `viewport` ist die gemessene Größe des Fensterinhalts ohne Sicherheitsränder; ohne Messung (Höhe 0) entfällt die
    /// Höhenbegrenzung.
    public init(
        arrangement: Arrangement,
        viewport: CGSize,
        topInset: CGFloat,
        bottomInset: CGFloat = 0,
        horizontalInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0),
        dynamicTypeSize: DynamicTypeSize,
        reservesMetaRow: Bool = true,
        reservesRatingRow: Bool = true
    ) {
        self.init(
            arrangement: arrangement,
            windowWidth: viewport.width,
            visibleHeight: viewport.height > 0 ? viewport.height + max(topInset, 0) : 0,
            topInset: topInset,
            bottomInset: bottomInset,
            leadingInset: horizontalInsets.leading,
            trailingInset: horizontalInsets.trailing,
            dynamicTypeSize: dynamicTypeSize,
            reservesMetaRow: reservesMetaRow,
            reservesRatingRow: reservesRatingRow
        )
    }

    /// Der gewünschte Aufbau zur aufgelösten Darstellung. Ob das Plakat neben dem Text Platz hat, entscheidet das Fenster.
    public static func arrangement(for style: ArtworkPresentationStyle) -> Arrangement { style == .poster ? .split : .scene }

    /// **Gestapelt oder nebeneinander?** Im schmalen Fenster und bei Bedienungshilfe-Schrift braucht der Text die volle
    /// Breite; bildschirmfüllend (iPad quer) reicht die halbe auch dann.
    private static func isStacked(_ stage: HomeStageMetrics) -> Bool {
        stage.grid.widthClass == .s || (stage.dynamicTypeSize.isAccessibilitySize && !stage.fillsWindow)
    }

    var isStacked: Bool { Self.isStacked(stage) }

    // MARK: - Infoblock

    /// Höhe des Titelblocks (Überzeile, Titel mit `titleLineLimit` Zeilen, Meta) — die Obergrenze; gezeichnet wird er in
    /// natürlicher Höhe, unten bündig.
    public var titleBlockHeight: CGFloat {
        stage.titleBlockHeight
            + CGFloat(titleLineLimit - TextRole.displayLineLimit) * StageTextMetrics.titleLineHeight(dynamicTypeSize)
    }

    public var ratingRowHeight: CGFloat { stage.ratingRowHeight }
    public var actionRowHeight: CGFloat { stage.actionRowHeight }
    /// Maße des Knopfes: `leinwandPrimary(controls:)` erhält damit genau die reservierte Höhe.
    public var controls: ControlMetrics { stage.controls }

    /// Höhe des vollen Infoblocks: Titelblock, Wertungsreihe und Knopfreihe samt Abständen.
    public var infoBlockHeight: CGFloat {
        titleBlockHeight + headerBlocks + ratingRowHeight + headerBlocks + actionRowHeight
    }

    /// Unterkante der Knopfreihe ab Oberkante des Kopfes — in beiden Darstellungen dieselbe.
    public var actionRowBottom: CGFloat { headHeight - stage.footInset }

    /// Oberkante des vollen Infoblocks.
    public var infoTop: CGFloat { max(actionRowBottom - infoBlockHeight, 0) }

    /// Breite des Infoblocks: gestapelt die volle Inhaltsbreite, sonst sechs von zwölf Spalten.
    public var textBlockWidth: CGFloat {
        isStacked ? grid.contentWidth : grid.columnSpanWidth(HomeStageMetrics.wideTextColumns)
    }

    /// Breite der Knopfreihe: gestapelt und bei Bedienungshilfe-Schrift so breit wie der Infoblock, sonst vier Spalten.
    public var actionRowWidth: CGFloat {
        guard !isStacked, !dynamicTypeSize.isAccessibilitySize else { return textBlockWidth }
        return min(grid.columnSpanWidth(Self.actionColumns), textBlockWidth)
    }

    /// Ob die Meta-Zeile ihr Genre fallen lässt (ab den Bedienungshilfe-Größen).
    public var dropsGenre: Bool { dynamicTypeSize.isAccessibilitySize }

    /// Abstand zwischen Kopf und erstem Abschnitt.
    public var firstSectionTopSpacing: CGFloat { grid.stageToFirstSection }

    // MARK: - Plakat

    /// Höhe des gestapelten Plakats: 2:3 über die volle Breite, höchstens so hoch wie der Kopf. Ob das Plakat die Fläche
    /// füllt oder eingepasst steht, entscheidet `PosterFit`.
    var stackedPosterHeight: CGFloat { min(drawnWidth * Self.posterAspect, headHeight) }

    /// Plakat neben dem Infoblock: unten bündig mit der Knopfreihe, so hoch wie der Platz darüber, höchstens fünf von
    /// zwölf Spalten breit.
    public var sidePosterSize: CGSize {
        let room = max(actionRowBottom - stage.topInset - Self.topBand, 0)
        let width = min(grid.columnSpanWidth(HomeStageMetrics.splitPreferredPosterColumns), room / Self.posterAspect)
        return CGSize(width: width, height: width * Self.posterAspect)
    }

    public var sidePosterTop: CGFloat { actionRowBottom - sidePosterSize.height }

    /// Linke Kante des Plakats: rechts bündig mit der Randlinie, wie auf der Start-Bühne und dem Apple TV.
    public var sidePosterLeading: CGFloat { contentLeading + grid.contentWidth - sidePosterSize.width }

    // MARK: - Schatten, Auslauf und Grund (immer im Modus der Bühne)

    /// Schatten hinter dem Infoblock auf einem Bild, so stark wie das Bild es verlangt. Gerechnet mit dem vollen Block:
    /// Entfällt eine Zeile, wird nicht neu gemessen.
    public func sceneScrim(onPoster: Bool) -> StageSceneScrim {
        StageSceneScrim(
            area: CGSize(width: drawnWidth, height: onPoster ? stackedPosterHeight : headHeight),
            textFrame: CGRect(x: contentLeading, y: infoTop, width: textBlockWidth, height: infoBlockHeight),
            fillsArea: !onPoster
        )
    }

    /// Auslauf, solange kein Bild hinter dem Infoblock liegt (Platzhalter, „ohne Bild“).
    public func emptyFade(increasedContrast: Bool) -> ImageFade {
        ImageFade(
            imageHeight: headHeight, textBlockHeight: infoBlockHeight + stage.footInset,
            scheme: HomeStageMetrics.stageScheme, increasedContrast: increasedContrast
        )
    }

    /// Mindestdeckung über dem weichen Grund neben dem Plakat (Leseregel).
    public func sideCover(increasedContrast: Bool) -> Double {
        ImageFade.coverageAtTextTop(scheme: HomeStageMetrics.stageScheme, increasedContrast: increasedContrast)
    }

    /// Ort (0 oben, 1 unten), ab dem der weiche Grund auf volle Deckung ausläuft: der Fuß des Plakats.
    public var sideSolidStart: CGFloat { headHeight > 0 ? actionRowBottom / headHeight : 1 }

    // MARK: - Leisten beim Scrollen

    /// Scroll-Versatz, ab dem die Systemleiste nicht mehr auf der dunklen Bühne liegt. Es zählt die Mitte des Übergangs
    /// in die Seite: sonst im Fußband des Kopfes, bildschirmfüllend darunter.
    public var navigationBarSwitchOffset: CGFloat {
        let transition = stage.fillsWindow
            ? headHeight + grid.stageToFirstSection / 2 : headHeight - HomeStageMetrics.pageFootBand / 2
        return max(transition - max(stage.topInset - Self.toolbarHalfHeight, 0), 0)
    }

    /// Liegt die Statusleiste bei diesem Scroll-Versatz noch auf der dunklen Bühne?
    public func isUnderStatusBar(scrollOffset: CGFloat) -> Bool {
        stage.isUnderStatusBar(stageBottom: headHeight - scrollOffset)
    }
}

// MARK: - Mit der Start-Bühne geteilte Höhen, Standbilder

extension DetailStageMetrics {
    /// Zeilen der Knopfbeschriftung, für die die Knopfreihe Platz hat (bei Bedienungshilfe-Schrift zwei).
    public static func actionLineCount(_ dynamicTypeSize: DynamicTypeSize) -> Int {
        StageTextMetrics.actionLineCount(dynamicTypeSize)
    }

    /// Höhe der Knopfreihe: Zeile der Knopfschrift plus Innenabstand, mindestens die Knopfhöhe der Breitenklasse.
    static func actionRowHeight(grid: GridMetrics, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let minimum = (grid.widthClass == .s ? ControlMetrics.phone : ControlMetrics.pad).buttonHeight
        return StageTextMetrics.actionRowHeight(dynamicTypeSize, minimum: minimum)
    }

    /// Höhe, die der volle Infoblock neben dem Plakat der Start-Bühne braucht.
    static func splitColumnNeed(grid: GridMetrics, dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        let ratingRow = StageTextMetrics.ratingRowHeight(dynamicTypeSize)
        let action = actionRowHeight(grid: grid, dynamicTypeSize: dynamicTypeSize)
        return StageTextMetrics.textContentHeight(dynamicTypeSize) + ratingRow + grid.headerBlocks * 2 + action
    }

    /// Standbild einer Folgenzeile (16:9): 2 von 6 Spalten in Klasse S (393: rund 110 × 62),
    /// 3 von 12 ab Klasse M (820: rund 177 × 100). Einmal je Fensterbreite gerechnet.
    public var episodeArtworkSize: CGSize {
        let columns = grid.widthClass == .s ? Self.episodeArtworkColumnsCompact : Self.episodeArtworkColumnsRegular
        let width = grid.columnSpanWidth(columns)
        return CGSize(width: width, height: width / GridMetrics.CardKind.landscape.aspectRatio)
    }
}
