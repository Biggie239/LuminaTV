import CoreGraphics
import Foundation
import SwiftUI

/// **Maße der Detail-Bühne auf dem Apple TV** (B-898 R6a, Plan R6 Abschnitt 4 und 7) — eine reine
/// Rechnung ohne Rendering, das Gegenstück zu `TVHomeStageMetrics` (Start-Bühne) und
/// `DetailStageMetrics` (iPhone und iPad).
///
/// Die Bühne füllt den Bildschirm: Bild (oder die weiche Fassung des Plakats) vollflächig, oben der
/// Kopfschatten, unten der Auslauf (`ImageFade`) in den Boden. Links unten im Auslauf stehen
/// Überzeile, Titel, Meta-Zeile, Wertungsreihe, Beschreibung (zwei Zeilen), Fortschrittsbalken und
/// die Knopfreihe. Die gemeinsamen Zeilenhöhen und Abstände liest die Rechnung aus
/// `TVHomeStageMetrics`: Eine Korrektur der Start-Bühne wirkt hier mit.
///
/// **Die Höhe hängt nie am Inhalt** (B-427): weder am Titel noch an den Angaben noch am Nachladen.
/// **Der Auslauf rechnet immer mit dem größten Block** (`textBlockHeight`, alle Zeilen samt
/// Fortschrittsbalken, zweizeiliger Wertungsreihe und Fußabstand) — gleich, welche Zeilen gerade stehen. Der Block steht unten
/// bündig: Entfällt eine Zeile, rücken nur die Zeilen darüber nach unten; die Knopfreihe bleibt
/// immer `bottomInset` über dem Bühnenfuß (`buttonRowBottomInset`).
///
/// **Ein Ladeauftrag für Zeichnen und Vorwärmen** (Lehre aus #738): `imageRequest` ist die einzige
/// Stelle, die Adresse, Zielgröße und Modus des Bühnenbildes festlegt.
public struct TVDetailStageMetrics: Equatable, Sendable {
    /// Aufbau der Bühne.
    public enum Arrangement: Equatable, Sendable {
        /// Szenenbild vollflächig; Rückfall Plakat (scharf rechts) oder flache Fläche.
        case scene
        /// Plakat scharf rechts an der Randlinie, dahinter seine weiche Fassung vollflächig.
        case poster
    }

    /// Welche Zeilen stehen (oder sind reserviert) — aus `DetailHeadReservation` und den Angaben.
    /// Überzeile, Titel und Knopfreihe stehen immer.
    public struct Rows: Equatable, Sendable {
        public var meta: Bool
        public var ratings: Bool
        public var description: Bool
        /// Fortschrittsbalken über der Knopfreihe (nur mit gespeichertem Fortsetzungspunkt).
        public var progress: Bool

        public init(meta: Bool, ratings: Bool, description: Bool, progress: Bool = false) {
            self.meta = meta
            self.ratings = ratings
            self.description = description
            self.progress = progress
        }

        /// Alle Zeilen — der größte Block.
        public static let all = Rows(meta: true, ratings: true, description: true, progress: true)
    }

    // MARK: - Konstanten (Apple TV, feste Punktgrößen)

    /// Höhe der Wertungsreihe: Kapsel auf dem Apple TV (`GridMetrics.chip`, 56), eine Zeile.
    public static var ratingRowHeight: CGFloat { GridMetrics(windowWidth: 0, isTV: true).chip.height }
    /// **Zwei Zeilen höchstens** (B-909 PR 5, Nutzerentscheid F5): Reicht die Breite nicht, bricht die Reihe um;
    /// was auch dann nicht passt, entfällt von hinten (`RatingRowPacking`). Der Zeilenabstand ist der
    /// Chip-Abstand.
    public static let ratingMaxLines = 2
    public static var ratingLineGap: CGFloat { GridMetrics(windowWidth: 0, isTV: true).chip.gap }
    /// Höhe der Reihe mit `lines` Zeilen (1 bis `ratingMaxLines`): die reservierte Höhe wächst nur im
    /// Umbruchfall, und dann um genau eine Zeile samt Zeilenabstand.
    public static func ratingRowHeight(lines: Int) -> CGFloat {
        let count = CGFloat(min(max(lines, 1), ratingMaxLines))
        return count * ratingRowHeight + (count - 1) * ratingLineGap
    }
    /// Fußabstand des Scroll-Pfeils (auch der Start-Bühne): Luft zwischen Knopfreihe und Bühnenfuß, derselbe Wert
    /// wie auf der Startseiten-Bühne. Bewusst neben der Skala (30 statt 32): Der Wert ist gemessen und bleibt.
    public static let scrollArrowBottomInset: CGFloat = 30
    /// Abstand Meta → Wertungsreihe und Wertungsreihe → Beschreibung.
    public static let ratingGap: CGFloat = Spacing.s24
    /// Höhe des Fortschrittsbalkens und Abstand zu Beschreibung (oben) und Knopfreihe (unten). Zusammen
    /// 24 pt mehr im größten Block (Nutzerentscheid 2026-11-23, F2).
    public static let progressBarHeight: CGFloat = Spacing.progressBarTV
    public static let descriptionToProgress: CGFloat = Spacing.s24
    public static let progressToButtons: CGFloat = Spacing.s16
    /// Eine Beschreibungszeile (Rolle „Beschreibung“, 29 pt): die Hälfte der zweizeiligen Höhe der Bühne.
    public static var descriptionLineHeight: CGFloat { TVHomeStageMetrics.descriptionHeight / CGFloat(descriptionLineLimit) }
    /// Beschreibung: zwei Zeilen in der Bühne.
    public static let descriptionLineLimit = 2
    /// Mindestabstand zwischen breiter Zeile und Plakat im Plakat-Aufbau.
    public static let posterGap: CGFloat = Spacing.s40
    /// Zeilenzahl der Folgenbeschreibung, mit und ohne Fokus gleich (B-957, Nutzerentscheid 2026-12-14): Die Zeile
    /// klappt beim Fokus nicht mehr auf, damit die Liste beim Durchscrollen ruhig bleibt. Zwei Zeilen werden immer
    /// reserviert, auch bei kürzerem Text.
    public static let episodeDescriptionLines = 2
    /// Breite des Folien-Standbilds: zwei von zwölf Hilfsspalten (Serie, R6b).
    public static let episodeArtworkColumns = 2
    /// Folgenzeile (Serie, R6b): Innenabstand rundum, Abstand Standbild → Text, Zeilenabstand der Liste und
    /// Kantenlänge des Statusfeldes rechts. Die Zeile hat keine Kartenfläche; der Fokusring läuft um die ganze
    /// Zeile (Radius `episodeRadius`).
    public static let episodeRowInset: CGFloat = Spacing.s16
    public static let episodeContentGap: CGFloat = Spacing.s24
    public static let episodeRowSpacing: CGFloat = Spacing.s16
    public static let episodeStatusBox: CGFloat = Spacing.s40
    /// Abstand der Staffelchips zueinander und der Hinweiszeile „Folgenliste vom …“ zu ihnen.
    public static let seasonChipGap: CGFloat = Spacing.s16
    /// Radius von Standbild und Fokusring der Folgenzeile.
    public static var episodeRadius: CGFloat { Radius.tv.card }
    /// Plakat: Breite × 1,5 (2:3), wie auf der Start-Bühne.
    public static let posterAspect: CGFloat = TVHomeStageMetrics.posterAspect

    /// Aufbau aus dem gespeicherten Rohwert der Darstellung (`ArtworkPresentation.detailKey`; leer =
    /// keine eigene Wahl). Dieselbe Auswertung wie überall (`ArtworkPresentation.style(raw:context:)`) mit dem
    /// festen Kontext des Apple TV: „Automatisch“ wird dort nicht angeboten (Nutzerentscheid 2026-11-24), ein
    /// gespeichertes „automatic“ zählt wie „nie gewählt“.
    public static func arrangement(presentationRaw: String) -> Arrangement {
        let style = ArtworkPresentation.style(raw: presentationRaw, context: .fixed)
        return style == .poster ? .poster : .scene
    }

    // MARK: - Eingabe

    public let arrangement: Arrangement
    public let screen: CGSize
    public let safeTop: CGFloat
    public let safeBottom: CGFloat
    /// Linke Randlinie von Textblock, Knopfreihe und (gespiegelt) Plakat.
    public let contentLeading: CGFloat
    public let rows: Rows
    public let grid: GridMetrics

    public init(
        arrangement: Arrangement,
        screen: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        contentLeading: CGFloat,
        rows: Rows = .all
    ) {
        self.arrangement = arrangement
        self.screen = CGSize(width: max(screen.width, 0), height: max(screen.height, 0))
        self.safeTop = max(safeTop, 0)
        self.safeBottom = max(safeBottom, 0)
        self.contentLeading = max(contentLeading, 0)
        self.rows = rows
        self.grid = GridMetrics(windowWidth: self.screen.width, isTV: true)
    }

    // MARK: - Höhen und Breiten

    /// Höhe der ganzen Bühne: der Bildschirm, nie der Inhalt.
    public var stageHeight: CGFloat { screen.height }

    /// Gezeichnete Breite der Bühne (Bild und Plakatfassung laufen über die volle Breite).
    public var drawnWidth: CGFloat { screen.width }

    /// Breite des Textblocks: sechs Hilfsspalten (860 bei 1920).
    public var textBlockWidth: CGFloat { grid.columnSpanWidth(TVHomeStageMetrics.textColumns) }

    /// Breite der Wertungs- und der Knopfreihe: im Szenenbild bis zur rechten Randlinie (1760 bei
    /// Rand 80), im Plakat-Aufbau bis `posterGap` vor das Plakat (1136).
    public var wideRowWidth: CGFloat {
        switch arrangement {
        case .scene:
            max(screen.width - contentLeading - posterTrailing, 0)
        case .poster:
            max(screen.width - posterTrailing - posterSize.width - Self.posterGap - contentLeading, 0)
        }
    }

    /// Höhe von Überzeile und Titelfeld samt Abstand dazwischen (232) — immer reserviert.
    public static var titleGroupHeight: CGFloat {
        TVHomeStageMetrics.overlineHeight + TVHomeStageMetrics.textGap + TVHomeStageMetrics.titleHeight
    }

    /// Höhe des Blocks aus Text und Knopfreihe für genau die Zeilen in `rows` (ohne Fußabstand).
    public var contentHeight: CGFloat { Self.contentHeight(rows: rows) }

    /// Höhe von Text und Knopfreihe für die gegebenen Zeilen. Gap-Regel: Jede vorhandene Zeile trägt
    /// ihren Abstand **nach oben**; die Knopfreihe 24 unter der Beschreibung beziehungsweise 16 unter
    /// dem Fortschrittsbalken.
    public static func contentHeight(rows: Rows) -> CGFloat {
        var height = titleGroupHeight
        if rows.meta { height += TVHomeStageMetrics.textGap + TVHomeStageMetrics.metaHeight }
        if rows.ratings { height += ratingGap + ratingRowHeight }
        if rows.description { height += TVHomeStageMetrics.metaToDescription + TVHomeStageMetrics.descriptionHeight }
        if rows.progress {
            height += descriptionToProgress + progressBarHeight + progressToButtons
        } else {
            height += TVHomeStageMetrics.descriptionToButtons
        }
        return height + TVHomeStageMetrics.buttonRowHeight
    }

    /// Abstand der Knopfreihe zum Bühnenfuß: mindestens 64, nie weniger als der untere
    /// Sicherheitsrand — unabhängig von `rows`.
    public var bottomInset: CGFloat { max(TVHomeStageMetrics.minimumBottomInset, safeBottom) }

    /// Gleichnamig zur Start-Bühne: Die Knopfreihe sitzt immer `bottomInset` über dem Bühnenfuß.
    public var buttonRowBottomInset: CGFloat { bottomInset }

    /// **Der größte Block** (alle Zeilen, Fortschrittsbalken, zweizeilige Wertungsreihe, Fußabstand): 568 + 72 + 64 = 704. Grundlage
    /// des Auslaufs, gleich für jede Kombination von `rows`.
    public var textBlockHeight: CGFloat { Self.maxContentHeight + bottomInset }

    /// Höhe des größten tatsächlich möglichen Blocks: alle Zeilen, Fortschrittsbalken **und die Wertungsreihe in zwei
    /// Zeilen** (Umbruchfall, B-909 PR 5). Der Auslauf deckt damit auch die höchste Textkante.
    public static var maxContentHeight: CGFloat {
        contentHeight(rows: .all) + ratingRowHeight(lines: ratingMaxLines) - ratingRowHeight
    }

    /// Obere Kante des größten Blocks, gemessen von der Oberkante der Bühne (448 bei 1080).
    public var textTop: CGFloat { max(stageHeight - textBlockHeight, 0) }

    /// Lage der unsichtbaren Brücke aus der Tab-Leiste: direkt über der Knopfreihe, gemessen vom
    /// Bühnenfuß (nur bei Befund im Fokusprotokoll eingebaut).
    public var entryGuideBottomInset: CGFloat { bottomInset + TVHomeStageMetrics.buttonRowHeight }

    // MARK: - Plakat

    /// Plakat im Plakat-Aufbau und als Rückfall: von `safeTop + 80` (140) bis zum Fußabstand, 2:3.
    public var posterSize: CGSize {
        let height = max(stageHeight - safeTop - TVHomeStageMetrics.wordmarkBand - bottomInset, 0)
        return CGSize(width: height / Self.posterAspect, height: height)
    }

    /// Abstand der Plakat-Oberkante zur Oberkante der Bühne.
    public var posterTop: CGFloat { safeTop + TVHomeStageMetrics.wordmarkBand }

    /// Das Plakat steht an der rechten Randlinie, gespiegelt zur linken.
    public var posterTrailing: CGFloat { contentLeading }

    // MARK: - Auslauf

    /// Auslauf des Bildes in den Boden. Die Deckung an der Text-Oberkante des größten Blocks erfüllt
    /// die Leseregel (`ImageFade.coverageAtTextTop`) für jede Kombination der Zeilen.
    public func fade(scheme: ColorScheme, increasedContrast: Bool) -> ImageFade {
        ImageFade(
            imageHeight: stageHeight, textBlockHeight: textBlockHeight,
            scheme: scheme, increasedContrast: increasedContrast
        )
    }

    /// Schatten hinter dem Textblock auf einem Szenenbild (Kinobühne, wie `TVHomeStageMetrics.sceneScrim`). Gerechnet mit
    /// allen Zeilen: Entfällt eine, wird nicht neu gemessen.
    public var sceneScrim: StageSceneScrim {
        let height = Self.contentHeight(rows: .all)
        return StageSceneScrim(
            area: CGSize(width: drawnWidth, height: stageHeight),
            textFrame: CGRect(x: contentLeading, y: stageHeight - bottomInset - height, width: textBlockWidth, height: height),
            fillsArea: true
        )
    }

    /// **Fußband bei gezeichnetem Szenenbild** (B-998): nur im Fußabstand unter der Knopfreihe, in den dunklen Boden der
    /// Bühne; hinter dem Text liegt `sceneScrim`. Plakat und „ohne Bild“ behalten `fade(scheme:increasedContrast:)`.
    public func sceneFade() -> ImageFade {
        ImageFade(imageHeight: stageHeight, footBand: bottomInset)
    }

    // MARK: - Bildauftrag

    /// Das Bild der Bühne in diesem Aufbau — Adresse, Zielgröße und Modus als **eine** Bestellung.
    /// `scene` und `poster` sind die Adressen nach Güte (ohne endgültig tote). `nil` ohne Bild: dann
    /// steht die flache Fläche mit Auslauf und dem Textblock.
    ///
    /// - Szenenbild: füllt die Bühne; Rückfall das Plakat, scharf mit weicher Fassung dahinter.
    /// - Plakat: nur das Plakat, **nie ein Szenenbild**.
    /// Das Plakat lädt TMDB `w780` (`DetailStageMetrics.detailPosterURL`); scheitert diese Variante,
    /// zeigt `enlargedFailed` das Original.
    public func imageRequest(
        scene: String?, poster: String?, enlargedFailed: Set<String> = []
    ) -> DetailStageMetrics.ImageRequest? {
        switch arrangement {
        case .scene:
            if let scene = DisplayArtworkPriority.usable(scene) {
                return DetailStageMetrics.ImageRequest(
                    urlString: scene, originalURLString: scene,
                    size: CGSize(width: drawnWidth, height: stageHeight), fillsTarget: true, isPoster: false
                )
            }
            return DisplayArtworkPriority.usable(poster).map(
                DetailStageMetrics.posterRequest(size: posterSize, enlargedFailed: enlargedFailed)
            )
        case .poster:
            return DisplayArtworkPriority.usable(poster).map(
                DetailStageMetrics.posterRequest(size: posterSize, enlargedFailed: enlargedFailed)
            )
        }
    }

    // MARK: - Folgen-Standbild (Serie, R6b)

    /// Mindesthöhe einer Folgenzeile (Zeile ohne Beschreibung): das Standbild, plus Innenabstand oben und unten.
    public static var episodeRowHeight: CGFloat { episodeArtworkSize.height + 2 * Spacing.s16 }

    /// Obere Grenze der Höhe einer Folgenzeile **mit** Beschreibung (B-957), mit und ohne Fokus dieselbe: Titel
    /// (eine Zeile), Meta-Zeile und `episodeDescriptionLines` Zeilen Beschreibung mit je 8 pt Luft, mindestens
    /// das Standbild, plus Innenabstand. Die Zeilenhöhe der Metrik (36) liegt über der gemessenen (rund 34,6).
    public static var episodeRowWithDescriptionMaxHeight: CGFloat {
        let text = Self.descriptionLineHeight
            + TVHomeStageMetrics.metaHeight
            + CGFloat(episodeDescriptionLines) * Self.descriptionLineHeight
            + 2 * Spacing.s8
        return max(text, episodeArtworkSize.height) + 2 * Spacing.s16
    }

    /// Standbild einer Folgenzeile: zwei von zwölf Hilfsspalten, 16:9 (260 × 146,25 bei 1920).
    public static var episodeArtworkSize: CGSize {
        let grid = GridMetrics(windowWidth: TVHomeStageMetrics.referenceWidth, isTV: true)
        let width = grid.columnSpanWidth(episodeArtworkColumns)
        return CGSize(width: width, height: GridMetrics.height(forWidth: width, kind: .landscape))
    }
}
