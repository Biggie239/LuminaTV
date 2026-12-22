import CoreGraphics
import SwiftUI

/// **Maße der Start-Bühne auf iPhone und iPad** (B-898 R3, Plan 4.7 und 6.1) — eine reine Rechnung
/// ohne Rendering. Fensterbreite, sichtbare Höhe und Schriftgröße hinein, Höhen und Spalten heraus.
///
/// **Die Höhe hängt nie am Inhalt** (Plan 3, Punkt 7; B-427): weder am Titel noch an der Folie noch
/// an nachgeladenen Daten. Sie steht **einmal je Darstellungsmodus** fest und bleibt über alle Folien
/// gleich. Folien ohne passendes Bild zeigen ihren Rückfall *innerhalb* dieser Höhe; die Knopfreihe
/// darunter springt dadurch nie.
///
/// **Breitenklassen statt Geräteabfrage:** Breiten und Ränder kommen aus `GridMetrics`. Welche
/// Darstellung gilt, entscheidet weiter die Einstellung Plakat/Szenenbild (`PosterStageDecision`);
/// diese Rechnung bekommt nur das Ergebnis (`Arrangement`).
public struct HomeStageMetrics: Equatable, Sendable {
    /// Aufbau der Bühne.
    public enum Arrangement: Equatable, Sendable {
        /// Szenenbild randlos, der Infoblock (Titel, Angaben, Wertungen, Knopf) steht im Auslauf. Im breiten
        /// Fenster so hoch wie die zweigeteilte Bühne, auf dem iPhone bis kurz vor die erste Reihe.
        case scene
        /// Plakat unbeschnitten. Schmales Fenster (Kinobühne): so hoch wie die Szenenbild-Bühne, der Infoblock liegt auf
        /// dem dunklen Grund über dem Plakatfuß. Breites Fenster: der Infoblock beginnt im auslaufenden Fuß
        /// (`titleOverlap`) und steht darunter.
        case poster
        /// Plakat rechts an der Randlinie, links der Infoblock an derselben Stelle wie im Szenenbild, unten bündig mit dem
        /// Plakat — dieselbe Anordnung wie auf dem Apple TV.
        case split
    }

    // MARK: - Konstanten (alle auf der Skala, Vielfache von 4)

    /// Szenenbild im schmalen Fenster: höchstens Breite × 1,9, damit ein schmales iPad-Fenster keine
    /// überlange Bühne bekommt. Auf dem iPhone begrenzt die sichtbare Höhe früher.
    public static let sceneMaxAspect: CGFloat = 1.9
    /// Höhe, die unter dem Szenenbild des schmalen Fensters für den Titel der ersten Reihe bleibt.
    public static let firstRowTitleLine: CGFloat = Spacing.s24
    /// Eingepasstes Plakat im breiten Fenster (Bedienungshilfe-Schrift): wie der Detailkopf.
    public static let widePosterAspect = DetailStageMetrics.wideSceneAspect
    public static let widePosterMaxHeightShare = DetailStageMetrics.wideSceneMaxHeightShare
    /// Plakat: Breite × 1,5 (2:3).
    public static let posterAspect: CGFloat = 1.5
    /// Platz für die Seitenpunkte am Fuß der Bühne.
    public static let dotsBand: CGFloat = Spacing.s32
    /// Band für die Wortmarke unter dem oberen Sicherheitsrand (iPad zweigeteilt): 12 pt Abstand
    /// plus rund 44 pt Wortmarke.
    public static let wordmarkBand: CGFloat = Spacing.s48 + Spacing.s8
    /// Radius des Weichzeichners hinter einem eingepassten Plakat (einmal je Bühne, Plan 9).
    public static let fallbackBlurRadius: CGFloat = Spacing.s40
    /// Spalten des Plakats im zweigeteilten Kopf (von 12) und des Textblocks.
    /// Bevorzugt: Plakat 5 von 12 Spalten, Text 7 (Nutzerentscheid 2026-11-21: Plakat breiter, keine
    /// Balken). Passt die Bühne samt Titel der ersten Reihe nicht ins Fenster, gelten 4 und 8.
    public static let splitPreferredPosterColumns = 5
    public static let splitFallbackPosterColumns = 4
    /// Spalten des Textblocks im breiten Szenenbild (von 12).
    public static let wideTextColumns = 6

    // MARK: - Ergebnis

    public let arrangement: Arrangement
    public let grid: GridMetrics
    /// Sichtbare Höhe des Fensters (ohne Tab-Leiste); 0 = noch nicht gemessen.
    public let visibleHeight: CGFloat
    /// Oberer Sicherheitsrand, über den die Bühne hinausläuft.
    public let topInset: CGFloat
    /// Seitlicher Sicherheitsrand (iPhone quer: Notch; iPhone Duo: Tab-Leiste rechts). Die Bühne
    /// zeichnet über die **volle** Breite (`drawnWidth`); Raster, Text und Knöpfe stehen im sicheren
    /// Bereich dazwischen.
    public let leadingInset: CGFloat
    public let trailingInset: CGFloat
    public let dynamicTypeSize: DynamicTypeSize
    /// Spalten des Plakats im zweigeteilten Aufbau (5, im Ausnahmefall 4); der Text bekommt den Rest von 12.
    public let splitPosterColumns: Int
    /// Höhe der Plakat-Bühne im schmalen Fenster (Kinobühne): dieselbe wie die der Szenenbild-Bühne. 0 sonst.
    let narrowPosterStageHeight: CGFloat
    /// Unterer Sicherheitsrand; nur die bildschirmfüllende Bühne läuft über ihn hinaus.
    public let bottomInset: CGFloat
    /// Höhe der bildschirmfüllenden Bühne im breiten Querfenster (`fillsWindow`). 0 sonst.
    let filledHeight: CGFloat

    /// Tatsächlich gezeichnete Breite der Bühne: sicherer Bereich plus beide seitlichen Ränder. Bild,
    /// Plakathöhe (Breite × 1,5) und Bildauftrag rechnen mit ihr, nie mit der sicheren Breite.
    public var drawnWidth: CGFloat { grid.windowWidth + leadingInset + trailingInset }

    /// Linke Randlinie von Titelblock, Knopfreihe und Plakat: seitlicher Sicherheitsrand plus Rasterrand.
    /// Die rechte Randlinie ist symmetrisch zum sicheren Bereich (die Spalten füllen ihn genau).
    public var contentLeading: CGFloat { leadingInset + grid.margin }

    /// Höhe des Bildbereichs (Szenenbild oder Plakat) ab Oberkante der Bühne. Im zweigeteilten
    /// Aufbau 0 — dort gilt `splitContentHeight`.
    public let imageHeight: CGFloat
    /// Höhe des Titelblocks (Überzeile, zweizeiliger Titel, Angaben) — dieselbe wie im Detailkopf.
    public let titleBlockHeight: CGFloat
    /// Höhe der Wertungsreihe, immer reserviert: Die Bühne wechselt die Folie, nichts darf springen.
    public let ratingRowHeight: CGFloat
    /// Höhe der Knopfreihe — dieselbe wie im Detailkopf.
    public let actionRowHeight: CGFloat

    /// Abstand zwischen den Teilen des Infoblocks (Titelblock, Wertungen, Knopf).
    public var headerBlocks: CGFloat { grid.headerBlocks }

    /// Höhe des Infoblocks: Titelblock, Wertungsreihe und Knopfreihe samt Abständen. Er steht in jedem Aufbau
    /// unten bündig, `dotsBand` über dem Bühnenfuß.
    public var infoBlockHeight: CGFloat {
        titleBlockHeight + headerBlocks + ratingRowHeight + headerBlocks + actionRowHeight
    }

    /// Maße des Knopfes: nach Breitenklasse, in genau der reservierten Höhe.
    public var controls: ControlMetrics {
        (grid.widthClass == .s ? ControlMetrics.phone : .pad).withButtonHeight(actionRowHeight)
    }

    // MARK: - Aufbau

    /// Rechnet die Maße. `windowWidth` ist die **sichere** Breite (Grundlage des Rasters),
    /// `leadingInset`/`trailingInset` die seitlichen Sicherheitsränder daneben. `visibleHeight` ist die
    /// Höhe von der Oberkante des Bildschirms bis zur Tab-Leiste (die Bühne läuft unter die Statusleiste).
    public init(
        arrangement requested: Arrangement,
        windowWidth: CGFloat,
        visibleHeight: CGFloat = 0,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0,
        leadingInset: CGFloat = 0,
        trailingInset: CGFloat = 0,
        dynamicTypeSize: DynamicTypeSize = .large
    ) {
        let grid = GridMetrics(windowWidth: windowWidth)
        self.grid = grid
        self.visibleHeight = max(visibleHeight, 0)
        self.topInset = max(topInset, 0)
        self.bottomInset = max(bottomInset, 0)
        self.leadingInset = max(leadingInset, 0)
        self.trailingInset = max(trailingInset, 0)
        self.dynamicTypeSize = dynamicTypeSize
        let drawnWidth = grid.windowWidth + self.leadingInset + self.trailingInset

        let title = StageTextMetrics.textContentHeight(dynamicTypeSize)
        let rating = StageTextMetrics.ratingRowHeight(dynamicTypeSize)
        let action = DetailStageMetrics.actionRowHeight(grid: grid, dynamicTypeSize: dynamicTypeSize)
        self.titleBlockHeight = title
        self.ratingRowHeight = rating
        self.actionRowHeight = action
        let foot = title + rating + action + 2 * grid.headerBlocks + Self.dotsBand
        // Beide Darstellungen füllen das Fenster nach derselben Platzrechnung, auch bei Bedienungshilfe-Schrift.
        let filledHeight = requested == .poster || grid.widthClass == .s ? 0 : Self.filledHeight(
            window: CGSize(width: drawnWidth, height: self.visibleHeight > 0 ? self.visibleHeight + self.bottomInset : 0),
            need: self.topInset + Self.wordmarkBand + foot + Self.arrowBand + self.bottomInset
        )
        self.filledHeight = filledHeight
        // Zweigeteilt braucht Platz für den Infoblock neben dem Plakat. Bildschirmfüllend ist er geprüft; sonst steht er
        // im schmalen Fenster (Klasse S), bei Bedienungshilfe-Schrift und in einer zu niedrigen Spalte unter dem Plakat.
        let columns = Self.posterColumns(grid: grid, topInset: self.topInset, visibleHeight: self.visibleHeight)
        self.splitPosterColumns = columns
        let columnFits = grid.widthClass != .s && !dynamicTypeSize.isAccessibilitySize
            && DetailStageMetrics.splitColumnNeed(grid: grid, dynamicTypeSize: dynamicTypeSize)
                <= grid.columnSpanWidth(columns) * Self.posterAspect
        let arrangement: Arrangement = requested == .split && filledHeight == 0 && !columnFits ? .poster : requested
        self.arrangement = arrangement
        // Höhe der Szenenbild-Bühne; Mindesthöhe: oberer Rand (Wortmarkenband), Infoblock und Punkteband. Sie überstimmt
        // die sichtbare Höhe — bei großer Schrift hat die Lesbarkeit Vorrang (Plan 8).
        let sceneStage = max(Self.sceneImageHeight(
            grid: grid, drawnWidth: drawnWidth, topInset: self.topInset, visibleHeight: self.visibleHeight, columns: columns
        ), self.topInset + Self.wordmarkBand + foot)
        switch arrangement {
        case .scene:
            self.imageHeight = filledHeight > 0 ? filledHeight : sceneStage
            self.narrowPosterStageHeight = 0
        case .poster where grid.widthClass == .s:
            // Kinobühne (Nutzerentscheid 2026-12-21): Die Plakat-Bühne ist so hoch wie die Szenenbild-Bühne, damit
            // „Abspielen“ in beiden Darstellungen an derselben Stelle steht. Das Plakat steht unbeschnitten oben; ist
            // es höher als die Bühne, wird es eingepasst (`isImageLimited`).
            self.imageHeight = min(drawnWidth * Self.posterAspect, sceneStage)
            self.narrowPosterStageHeight = sceneStage
        case .poster:
            self.imageHeight = Self.widePosterImageHeight(
                drawnWidth: drawnWidth, topInset: self.topInset, visibleHeight: self.visibleHeight
            )
            self.narrowPosterStageHeight = 0
        case .split:
            self.imageHeight = 0
            self.narrowPosterStageHeight = 0
        }

    }

    /// **Eine Konstruktion für Rendern und Vorwärmen**: `viewport` ist die gemessene
    /// Größe des Fensterinhalts ohne Sicherheitsränder, `topInset` der obere Sicherheitsrand, den die
    /// Bühne überzeichnet, `horizontalInsets` die seitlichen Ränder (R3: Notch, Duo-Tab-Leiste), die
    /// sie ebenfalls überzeichnet. Die sichtbare Höhe ist ihre Summe; ohne Messung (Höhe 0) entfällt die
    /// Höhenbegrenzung. Wer ein Bild bestellt, baut die Maße über diesen Init — nie mit anderen
    /// Eingaben als der Renderer.
    public init(
        arrangement: Arrangement,
        viewport: CGSize,
        topInset: CGFloat,
        bottomInset: CGFloat = 0,
        horizontalInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0),
        dynamicTypeSize: DynamicTypeSize
    ) {
        self.init(
            arrangement: arrangement,
            windowWidth: viewport.width,
            visibleHeight: viewport.height > 0 ? viewport.height + max(topInset, 0) : 0,
            topInset: topInset,
            bottomInset: bottomInset,
            leadingInset: horizontalInsets.leading,
            trailingInset: horizontalInsets.trailing,
            dynamicTypeSize: dynamicTypeSize
        )
    }

    // MARK: - Bildhöhen

    /// **Szenenbild.** Breites Fenster: so hoch wie die zweigeteilte Bühne derselben Maße (B-974: beide
    /// Darstellungen nehmen gleich viel Platz ein), höchstens die sichtbare Höhe. Schmales Fenster: bis kurz vor die
    /// erste Reihe, deren Titel noch zu sehen ist.
    private static func sceneImageHeight(
        grid: GridMetrics, drawnWidth: CGFloat, topInset: CGFloat, visibleHeight: CGFloat, columns: Int
    ) -> CGFloat {
        if grid.widthClass == .s {
            let natural = drawnWidth * sceneMaxAspect
            guard visibleHeight > 0 else { return natural }
            return max(min(natural, visibleHeight - grid.stageToFirstSection - firstRowTitleLine), 0)
        }
        let natural = splitStageHeight(grid: grid, topInset: topInset, columns: columns)
        return visibleHeight > 0 ? min(natural, visibleHeight) : natural
    }

    /// **Plakat im breiten Fenster** (Bedienungshilfe-Schrift), nie beschnitten: eingepasst wie im Detailkopf. Das
    /// schmale Fenster ist Kinobühne (Höhe der Szenenbild-Bühne, im Initialisierer).
    private static func widePosterImageHeight(drawnWidth: CGFloat, topInset: CGFloat, visibleHeight: CGFloat) -> CGFloat {
        let wide = drawnWidth * widePosterAspect
        let limited = visibleHeight > 0 ? min(wide, visibleHeight * widePosterMaxHeightShare) : wide
        return max(limited, topInset + wordmarkBand)
    }

    /// `true`, wenn die sichtbare Höhe das Plakat begrenzt: Es steht dann eingepasst auf seiner
    /// unscharfen Fassung statt randlos über die ganze Breite.
    public var isImageLimited: Bool {
        arrangement == .poster && imageHeight < drawnWidth * Self.posterAspect - 0.5
    }

    // MARK: - Textblock

    /// Breite des Infoblocks: iPhone die volle Inhaltsbreite, im breiten Szenenbild sechs Spalten (Plan 4.7),
    /// zweigeteilt die rechte Spalte.
    public var textBlockWidth: CGFloat {
        switch arrangement {
        case .scene where grid.widthClass != .s: grid.columnSpanWidth(Self.wideTextColumns)
        case .split: grid.columnSpanWidth(Self.wideTextColumns)
        default: grid.contentWidth
        }
    }

    /// Ob das Genre in der Meta-Zeile entfällt (ab den Bedienungshilfe-Größen, wie heute).
    public var dropsGenre: Bool { dynamicTypeSize.isAccessibilitySize }

    /// Breite der Knopfreihe: Klasse S und Bedienungshilfe-Schrift die volle Breite des Infoblocks, sonst vier von zwölf
    /// Spalten. Nie breiter als der Infoblock.
    public var actionRowWidth: CGFloat {
        guard grid.widthClass != .s, !dynamicTypeSize.isAccessibilitySize else { return textBlockWidth }
        return min(grid.columnSpanWidth(DetailStageMetrics.actionColumns), textBlockWidth)
    }

    /// Linke Kante des Plakats im zweigeteilten Aufbau: rechts bündig mit der Randlinie, wie auf dem Apple TV.
    public var splitPosterLeading: CGFloat { contentLeading + grid.contentWidth - splitPosterSize.width }

    // MARK: - Zweigeteilt (iPad hoch)

    /// Bühnenhöhe bei `columns` Plakatspalten: Wortmarkenband, Plakat (Breite × 1,5), Seitenpunkte-Band.
    private static func splitStageHeight(grid: GridMetrics, topInset: CGFloat, columns: Int) -> CGFloat {
        topInset + wordmarkBand + grid.columnSpanWidth(columns) * posterAspect + dotsBand
    }

    /// **Reine Rechnung der Plakatspalten:** 5, solange die Bühne samt dem Titel der ersten Reihe (Reihenabstand
    /// plus eine Titelzeile) in die sichtbare Höhe passt; sonst 4. Ohne Messung (Höhe 0) 5.
    private static func posterColumns(grid: GridMetrics, topInset: CGFloat, visibleHeight: CGFloat) -> Int {
        guard visibleHeight > 0 else { return splitPreferredPosterColumns }
        let height = splitStageHeight(grid: grid, topInset: topInset, columns: splitPreferredPosterColumns)
        return height + grid.stageToFirstSection + firstRowTitleLine <= visibleHeight
            ? splitPreferredPosterColumns : splitFallbackPosterColumns
    }

    /// Plakat im zweigeteilten Kopf: 5 (sonst 4) von 12 Spalten, 2:3 — füllt seine Spalte genau, ohne
    /// Balken. Die Spaltenhöhe ist die Plakathöhe.
    public var splitPosterSize: CGSize {
        let width = grid.columnSpanWidth(fillsWindow ? Self.splitPreferredPosterColumns : splitPosterColumns)
        guard fillsWindow else { return CGSize(width: width, height: width * Self.posterAspect) }
        // Bildschirmfüllend nutzt das Plakat die Höhe zwischen Wortmarke und Fuß, höchstens 5 Spalten breit.
        let height = min(filledHeight - topInset - Self.wordmarkBand - footInset, width * Self.posterAspect)
        return CGSize(width: height / Self.posterAspect, height: height)
    }

    /// Platz über dem Plakat: Sicherheitsrand plus Wortmarkenband; bildschirmfüllend steht es unten bündig mit dem Infoblock.
    public var splitTopClearance: CGFloat {
        fillsWindow ? filledHeight - footInset - splitPosterSize.height : topInset + Self.wordmarkBand
    }

    /// Höhe der zweigeteilten Bühne: Wortmarkenband, Plakat, Platz für die Seitenpunkte. Hängt nur an
    /// Fensterbreite, Fensterhöhe und Sicherheitsrand, nie am Titel (A15).
    public var splitContentHeight: CGFloat {
        guard !fillsWindow else { return filledHeight }
        return arrangement == .split ? Self.splitStageHeight(grid: grid, topInset: topInset, columns: splitPosterColumns) : 0
    }

    // MARK: - Gesamthöhe

    /// Höhe der ganzen Bühne — die Höhe, die alle Folien teilen. Szenenbild: das Bild; Plakat: Bild, Infoblock und
    /// Punkteband. Darunter steht der Reihenabstand (`GridMetrics.stageToFirstSection`) vor der ersten Reihe.
    public var stageHeight: CGFloat {
        switch arrangement {
        case .scene: imageHeight
        case .poster where overlaysPoster: narrowPosterStageHeight
        case .poster: imageHeight - titleOverlap + infoBlockHeight + Self.dotsBand
        case .split: splitContentHeight
        }
    }

    /// Abstand der Seitenpunkte vom unteren Rand der Bühne; sie stehen im Punkteband unter dem Infoblock.
    public var dotsBottomInset: CGFloat { footInset - Self.dotsBand + Spacing.s8 }

    // MARK: - Rückfall und Auslauf

    /// Mindestdeckung der Bodenfarbe über dem weichen Grund der zweigeteilten Bühne — die Leseregel des Detailkopfs.
    public func splitCover(scheme: ColorScheme, increasedContrast: Bool) -> Double {
        ImageFade.coverageAtTextTop(scheme: scheme, increasedContrast: increasedContrast)
    }

    /// Ort (0 oben, 1 unten), ab dem der Grund der zweigeteilten Bühne ganz in den Boden läuft: der Plakatfuß.
    public var splitSolidStart: CGFloat {
        guard arrangement == .split, stageHeight > 0 else { return 1 }
        return (splitTopClearance + splitPosterSize.height) / stageHeight
    }

    /// Welches Bild für eine Folie im Szenenbild-Aufbau gezeichnet wird.
    public enum SceneImage: Equatable, Sendable {
        /// Szenenbild füllt die Bühne.
        case fill(String)
        /// Plakat steht scharf und eingepasst auf seiner unscharfen Fassung.
        case fitted(String)
        /// Kein Bild: flache Fläche, der Titel steht im Textblock.
        case none
    }

    /// Rückfallwahl einer Folie ohne passendes Bild — innerhalb der gleichen Bühnenhöhe: Szenenbild
    /// füllt, sonst das Plakat eingepasst, sonst die Titelfläche. Dieselbe Regel wie die der
    /// Querkarten (`LandscapeCardImagePlan`); `isUnavailable` überspringt endgültig tote Adressen.
    public static func sceneImage(
        for item: CatalogItem, isUnavailable: (String) -> Bool = { _ in false }
    ) -> SceneImage {
        switch LandscapeCardImagePlan.first(for: item, isUnavailable: isUnavailable) {
        case .some(let candidate) where candidate.mode == .fill: .fill(candidate.urlString)
        case .some(let candidate): .fitted(candidate.urlString)
        case .none: .none
        }
    }

    /// Das Plakat einer Folie im Plakat- und zweigeteilten Aufbau (nie ein Szenenbild); `nil` ohne
    /// brauchbares Plakat — dann steht der Titel-Ersatz.
    public static func posterImage(
        for item: CatalogItem, isUnavailable: (String) -> Bool = { _ in false }
    ) -> String? {
        guard let poster = DisplayArtworkPriority.usable(item.posterURLString), !isUnavailable(poster) else {
            return nil
        }
        return poster
    }

    /// **Ladeauftrag eines Bühnenbildes — Adresse, Zielgröße und Modus als eine Bestellung**, vom
    /// Vorwärmen bis zum Rendern (wie bei den Querkarten): Sonst reicht ein vorgewärmter Eintrag für
    /// die Fläche nicht, und die Bühne dekodiert erneut.
    public struct ImageRequest: Equatable, Sendable {
        public let urlString: String
        public let size: CGSize
        /// Füllt das Bild die Fläche (Szenenbild) oder steht es eingepasst (Plakat)?
        public let fillsTarget: Bool
    }

    /// Das Bild, das eine Folie in diesem Aufbau zeigt; `nil` ohne Bild (Titel-Ersatz).
    public func imageRequest(
        for item: CatalogItem, isUnavailable: (String) -> Bool = { _ in false }
    ) -> ImageRequest? {
        let area = CGSize(width: drawnWidth, height: imageHeight)
        let fitted = CGSize(width: imageHeight / Self.posterAspect, height: imageHeight)
        switch arrangement {
        case .scene:
            switch Self.sceneImage(for: item, isUnavailable: isUnavailable) {
            case .fill(let url): return ImageRequest(urlString: url, size: area, fillsTarget: true)
            case .fitted(let url): return ImageRequest(urlString: url, size: fitted, fillsTarget: false)
            case .none: return nil
            }
        case .poster:
            return Self.posterImage(for: item, isUnavailable: isUnavailable).map {
                ImageRequest(urlString: $0, size: fitted, fillsTarget: false)
            }
        case .split:
            return Self.posterImage(for: item, isUnavailable: isUnavailable).map {
                ImageRequest(urlString: $0, size: splitPosterSize, fillsTarget: false)
            }
        }
    }
}

extension HomeStageMetrics {
    /// Um so viel rückt der Infoblock in den auslaufenden Plakatfuß (B-992), wie im Detailkopf. 0 in den
    /// anderen Aufbauten.
    public var titleOverlap: CGFloat {
        arrangement == .poster && !overlaysPoster
            ? ImageFade.posterTitleOverlap(imageHeight: imageHeight, clearance: topInset + Self.wordmarkBand) : 0
    }
}

extension HomeStageMetrics {
    /// Weg, auf dem der dunkle Grund über der Oberkante des Infoblocks einsetzt (Kinobühne).
    public static let scrimRunUp: CGFloat = Spacing.s96 + Spacing.s80
    /// Höhe des Bandes am Fuß der Bühne, in dem sie in den Boden der Seite läuft (Kinobühne).
    public static let pageFootBand: CGFloat = Spacing.s80

    /// Band des Pfeils „darunter geht es weiter“ unter den Seitenpunkten der bildschirmfüllenden Bühne.
    public static let arrowBand: CGFloat = Spacing.s24

    /// **Bildschirmfüllend** (Nutzerentscheid 2026-12-21): Im breiten Querfenster (iPad quer) füllt die Bühne in beiden
    /// Darstellungen das ganze Fenster wie auf dem Apple TV; die Reihen erscheinen erst beim Scrollen, darauf weist der Pfeil hin.
    public var fillsWindow: Bool { filledHeight > 0 }

    /// Abstand des Infoblocks vom Bühnenfuß: Punkteband, bildschirmfüllend dazu Pfeilband und unterer Sicherheitsrand.
    public var footInset: CGFloat { Self.dotsBand + (fillsWindow ? Self.arrowBand + bottomInset : 0) }

    /// Fensterhöhe, wenn das Fenster breiter als hoch ist und der Infoblock samt Rändern (`need`) hineinpasst; sonst 0.
    static func filledHeight(window: CGSize, need: CGFloat) -> CGFloat {
        WindowShape(width: window.width, height: window.height) == .wide && window.height >= need ? window.height : 0
    }

    /// Oberkante des Infoblocks, von der Oberkante der Bühne gemessen.
    public var infoTop: CGFloat { max(stageHeight - infoBlockHeight - footInset, 0) }

    /// Liegt der Infoblock auf dem Plakat (Kinobühne im schmalen Fenster)? Dann trägt er wie auf dem Szenenbild den
    /// dunklen Grund und den Lichthof.
    public var overlaysPoster: Bool { arrangement == .poster && narrowPosterStageHeight > 0 }

    /// **Schatten hinter dem Infoblock, wenn er auf dem Bild steht** (Kinobühne, Nutzerentscheide 2026-12-21): auf dem
    /// Szenenbild und auf dem Plakat des schmalen Fensters, so stark wie das Bild es verlangt. Sonst `nil` (dort `fade`).
    public var sceneScrim: StageSceneScrim? {
        guard arrangement == .scene || overlaysPoster else { return nil }
        return StageSceneScrim(
            area: CGSize(width: drawnWidth, height: imageHeight),
            textFrame: CGRect(x: contentLeading, y: infoTop, width: textBlockWidth, height: infoBlockHeight),
            fillsArea: arrangement == .scene, hasSoftBackdrop: overlaysPoster
        )
    }

    /// **Fuß der Bühne in den Boden der Seite** (Kinobühne): über die ganze Bühnenhöhe gerechnet, nur das unterste Band
    /// läuft als S-Kurve ohne Kante in den Seitenboden. Im dunklen Modus sind Bühnen- und Seitenboden gleich; im hellen
    /// geht die dunkle Bühne hier ins Helle über. Bildschirmfüllend läuft er in den dunklen Bühnenboden; der Übergang in
    /// die Seite liegt dann unter der Bühne (`HeroBannerView`), sonst stünde er als heller Streifen am Fensterrand.
    public func pageFoot() -> ImageFade {
        ImageFade(imageHeight: stageHeight, footBand: Self.pageFootBand)
    }

    /// **Liegt die Statusleiste noch auf der dunklen Bühne?** `stageBottom` ist die Unterkante der Bühne im Fenster. Es
    /// zählt die Mitte des gezeichneten Übergangs in die Seite: sonst im Fußband der Bühne, bildschirmfüllend darunter.
    public func isUnderStatusBar(stageBottom: CGFloat) -> Bool {
        let transition = fillsWindow ? stageBottom + grid.stageToFirstSection / 2 : stageBottom - Self.pageFootBand / 2
        return transition > Self.statusBarTextLine
    }

    /// Höhe, auf der Uhrzeit und Akku im Fenster stehen.
    static let statusBarTextLine: CGFloat = Spacing.s24

    /// **Kinobühne** (Nutzerentscheide 2026-12-21): Die Start-Bühne zeichnet auf iPhone, iPad und Apple TV in jedem
    /// Aufbau und auf heller wie dunkler Seite dunkel mit heller Schrift; nur ihr Fuß läuft in den Boden der Seite.
    public static let stageScheme: ColorScheme = .dark
}

extension HomeStageMetrics {
    /// Auslauf des Bildes für das Farbschema. Szenenbild: gerechnet bis zur Oberkante des Infoblocks.
    /// Plakat: kurze S-Kurve bis in den Infoblock (B-992). Zweigeteilt: kein Auslauf (weicher Grund, `splitCover`).
    public func fade(scheme: ColorScheme, increasedContrast: Bool) -> ImageFade? {
        switch arrangement {
        case .scene:
            ImageFade(
                imageHeight: imageHeight, textBlockHeight: infoBlockHeight + footInset,
                scheme: scheme, increasedContrast: increasedContrast
            )
        case .poster where overlaysPoster:
            ImageFade(
                imageHeight: imageHeight, scrimTextTop: infoTop, runUp: Self.scrimRunUp,
                coverage: ImageFade.stageScrimCoverage(increasedContrast: increasedContrast),
                bottomCoverage: ImageFade.coverageAtBottom
            )
        case .poster:
            ImageFade(
                posterHeight: imageHeight, titleOverlap: titleOverlap,
                scheme: scheme, increasedContrast: increasedContrast
            )
        case .split:
            nil
        }
    }
}
