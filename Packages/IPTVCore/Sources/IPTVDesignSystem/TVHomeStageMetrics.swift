import CoreGraphics
import SwiftUI

/// **Maße der Start-Bühne auf dem Apple TV** (B-898 R4, Plan Fassung 2) — eine reine Rechnung ohne
/// Rendering, das Gegenstück zu `HomeStageMetrics` auf iPhone und iPad.
///
/// Die Bühne füllt den Bildschirm: Bild (oder weiche Plakatfassung) vollflächig, oben der
/// Kopfschatten, unten der Auslauf (`ImageFade`) in den Boden. Links unten im Auslauf steht der
/// Textblock (Überzeile, Titel, Meta, Beschreibung) mit der **Knopfreihe „Abspielen“ und „Details“**
/// darunter — die Apple TV behält die Knöpfe, anders als iPhone und iPad (Nutzerentscheid
/// 2026-11-22). Im Modus „Plakat“ steht derselbe Textblock links, das Plakat scharf rechts an der
/// Randlinie, dahinter seine weiche Fassung.
///
/// **Die Höhe hängt nie am Inhalt** (B-427, Plan 3): weder am Titel noch an der Folie noch am
/// Nachladen. Folien ohne passendes Bild zeigen ihren Rückfall *innerhalb* derselben Bühne.
///
/// **Ein Ladeauftrag für Zeichnen und Vorwärmen** (Lehre aus #738): `imageRequest` ist die einzige
/// Stelle, die Adresse, Zielgröße und Modus eines Bühnenbildes festlegt.
public struct TVHomeStageMetrics: Equatable, Sendable {
    /// Aufbau der Bühne.
    public enum Arrangement: Equatable, Sendable {
        /// Szenenbild vollflächig; Rückfall Plakat (scharf rechts) oder flache Fläche.
        case scene
        /// Plakat scharf rechts an der Randlinie, dahinter seine weiche Fassung vollflächig.
        case poster
    }

    // MARK: - Konstanten (Apple TV, feste Punktgrößen)

    /// Spalten des Textblocks von zwölf Hilfsspalten: bei 1920 pt Breite 860 pt.
    public static let textColumns = 6

    // Zeilenhöhen der tvOS-Schriften (`TextRole`): Überzeile (Rolle „Klein“, 25) 32, Titel
    // (Rolle „Display“, 76) bis zu zwei Zeilen à 92, Meta (25) 32, Beschreibung (29) zwei Zeilen à 36.
    public static let overlineHeight: CGFloat = 32
    public static let titleHeight: CGFloat = 184
    public static let metaHeight: CGFloat = 32
    public static let descriptionHeight: CGFloat = 72
    /// Abstand Überzeile → Titel und Titel → Meta.
    public static let textGap: CGFloat = Spacing.s16
    /// Abstand Meta → Beschreibung.
    public static let metaToDescription: CGFloat = Spacing.s24
    /// Abstand Beschreibung → Knopfreihe.
    public static let descriptionToButtons: CGFloat = Spacing.s24
    /// Höhe der Knopfreihe (Apple-TV-Bedienelement).
    public static let buttonRowHeight: CGFloat = Spacing.s64
    /// Mindestabstand der Knopfreihe zum Bühnenfuß: über dem sicheren unteren Rand (60) und dem Pfeil.
    public static let minimumBottomInset: CGFloat = Spacing.s64
    /// Platz unter dem oberen Sicherheitsrand für Wortmarke und Tab-Leiste, bis das Plakat beginnt
    /// (60 + 80 = 140 bei 1080).
    public static let wordmarkBand: CGFloat = Spacing.s80
    /// Plakat: Breite × 1,5.
    public static let posterAspect: CGFloat = 1.5
    /// Radius des scharfen Plakats (Radius „Karte“ der Apple TV).
    public static var posterRadius: CGFloat { Radius.tv.card }
    /// Höhe der Brücke aus der Tab-Leiste (2 pt, unsichtbar).
    public static let entryGuideHeight: CGFloat = Spacing.hairlineTV

    /// Bildschirmbreite der Apple TV in pt (Entwurfsgrundlage 1920 × 1080, auch auf 4K).
    public static let referenceWidth: CGFloat = 1_920
    /// Niedrigste Bühnenhöhe: Eine sichtbare Höhe darunter wird auf diesen Wert angehoben.
    public static let minimumStageHeight: CGFloat = 320
    /// Nennhöhe, mit der das Vorwärmen die Zahl der sichtbaren Reihen zählt — wertgleich zum
    /// früheren Wert der festen Bühne (`HeroStageLayout.fixedStage` mit 780). Die tatsächliche
    /// Bühnenhöhe ist `stageHeight`.
    public static let preheatStageHeight: CGFloat = 780

    // MARK: - Wortmarke und Kopfschatten

    /// Abstand der Wortmarken-Zeile unter dem oberen Sicherheitsrand (`headerTopSpacing` der
    /// Startseite).
    public static let wordmarkTopSpacing: CGFloat = Spacing.s16
    /// Leichter Kopfschatten für Tab-Leiste und Wortmarke: 35 % Schwarz, linear auf null. Bewusst
    /// leicht (Nutzerentscheid 2026-11-22): Ein stärkerer Schatten (62 %, damit das amberfarbene
    /// „TV“ auch auf ganz weißen Bildern 3:1 hält) dunkelte das obere Bilddrittel sichtbar ab. Auf
    /// sehr hellen Szenenbildern ist die Wortmarke damit schwächer — angenommen.
    public static let topScrimOpacity: Double = 0.35
    /// Höhe des Kopfschattens.
    public static let topScrimHeight: CGFloat = Spacing.s96 + Spacing.s24

    /// Höhe der Bühne aus der sichtbaren Scroll-Höhe und **beiden** überzeichneten Sicherheitsrändern —
    /// die eine Rechnung für das Layout (`HomeContentLayoutContext.heroViewportHeight`) und das
    /// Vorwärmen (Das Vorwärmen setzte den unteren Rand gleich dem oberen).
    public static func stageHeight(viewportHeight: CGFloat, safeTop: CGFloat, safeBottom: CGFloat) -> CGFloat {
        max(viewportHeight + max(safeTop, 0) + max(safeBottom, 0), minimumStageHeight)
    }

    // MARK: - Eingabe

    public let arrangement: Arrangement
    public let screen: CGSize
    public let safeTop: CGFloat
    public let safeBottom: CGFloat
    /// Linke Randlinie von Textblock, Knopfreihe und (gespiegelt) Plakat.
    public let contentLeading: CGFloat
    public let grid: GridMetrics

    public init(
        arrangement: Arrangement,
        screen: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        contentLeading: CGFloat
    ) {
        self.arrangement = arrangement
        self.screen = CGSize(width: max(screen.width, 0), height: max(screen.height, 0))
        self.safeTop = max(safeTop, 0)
        self.safeBottom = max(safeBottom, 0)
        self.contentLeading = max(contentLeading, 0)
        self.grid = GridMetrics(windowWidth: self.screen.width, isTV: true)
    }

    // MARK: - Höhen und Breiten

    /// Höhe der ganzen Bühne: die sichtbare Scroll-Höhe, nie der Inhalt.
    public var stageHeight: CGFloat { screen.height }

    /// Gezeichnete Breite der Bühne (Bild und Plakatfassung laufen über die volle Breite).
    public var drawnWidth: CGFloat { screen.width }

    /// Breite des Textblocks: sechs Hilfsspalten (860 bei 1920).
    public var textBlockWidth: CGFloat { grid.columnSpanWidth(Self.textColumns) }

    /// Höhe des Textes ohne Knöpfe: 32 + 16 + 184 + 16 + 32 + 24 + 72 = 376.
    public var textContentHeight: CGFloat {
        Self.overlineHeight + Self.textGap + Self.titleHeight + Self.textGap
            + Self.metaHeight + Self.metaToDescription + Self.descriptionHeight
    }

    /// Höhe von Text und Knopfreihe: 376 + 24 + 64 = 464.
    public var contentHeight: CGFloat {
        textContentHeight + Self.descriptionToButtons + Self.buttonRowHeight
    }

    /// Abstand der Knopfreihe zum Bühnenfuß: mindestens 64, nie weniger als der untere Sicherheitsrand.
    public var bottomInset: CGFloat { max(Self.minimumBottomInset, safeBottom) }

    /// Höhe des Blocks aus Text, Knöpfen und Fußabstand, gemessen vom Bühnenfuß: 464 + 64 = 528.
    /// Grundlage des Auslaufs.
    public var textBlockHeight: CGFloat { contentHeight + bottomInset }

    /// Obere Kante des Textblocks, gemessen von der Oberkante der Bühne.
    public var textTop: CGFloat { max(stageHeight - textBlockHeight, 0) }

    /// Lage der unsichtbaren Brücke aus der Tab-Leiste: direkt über der Knopfreihe, gemessen vom
    /// Bühnenfuß. Sie bleibt damit das geometrisch nächste Ziel von der Tab-Leiste aus.
    public var entryGuideBottomInset: CGFloat { bottomInset + Self.buttonRowHeight }

    // MARK: - Plakat

    /// Plakat im Modus „Plakat“ und als Rückfall: von `safeTop + 80` (140) bis zum Fußabstand, 2:3.
    /// Bei 1080 pt Höhe 584 × 876.
    public var posterSize: CGSize {
        let height = max(stageHeight - safeTop - Self.wordmarkBand - bottomInset, 0)
        return CGSize(width: height / Self.posterAspect, height: height)
    }

    /// Abstand der Plakat-Oberkante zur Oberkante der Bühne.
    public var posterTop: CGFloat { safeTop + Self.wordmarkBand }

    /// Das Plakat steht an der rechten Randlinie, gespiegelt zur linken.
    public var posterTrailing: CGFloat { contentLeading }

    // MARK: - Auslauf

    /// Auslauf des Bildes in den Boden. Die Deckung an der Text-Oberkante erfüllt die Leseregel aus
    /// Plan 5.2 (`ImageFade.coverageAtTextTop`); gerechnet für den Block samt Knopfreihe.
    public func fade(scheme: ColorScheme, increasedContrast: Bool) -> ImageFade {
        ImageFade(
            imageHeight: stageHeight, textBlockHeight: textBlockHeight,
            scheme: scheme, increasedContrast: increasedContrast
        )
    }

    /// **Fußband der Bühne**: Im Fußabstand unter der Knopfreihe läuft sie in ihren eigenen, dunklen Boden. Der Übergang
    /// in den Boden der Seite liegt unter der Bühne, im Abstand zur ersten Reihe (`TVHomeHeroStage`).
    public func sceneFade() -> ImageFade {
        ImageFade(imageHeight: stageHeight, footBand: bottomInset)
    }

    /// Schatten hinter dem Textblock auf einem Szenenbild (Kinobühne, wie `HomeStageMetrics.sceneScrim`).
    public var sceneScrim: StageSceneScrim {
        StageSceneScrim(
            area: CGSize(width: drawnWidth, height: stageHeight),
            textFrame: CGRect(x: contentLeading, y: textTop, width: textBlockWidth, height: contentHeight),
            fillsArea: true
        )
    }

    // MARK: - Bildauftrag

    /// Das Bild, das eine Folie in diesem Aufbau zeigt — Adresse, Zielgröße und Modus als **eine**
    /// Bestellung für Zeichnen und Vorwärmen. `nil` ohne Bild: dann steht die flache Fläche mit
    /// Auslauf und dem Textblock.
    ///
    /// - Szenenbild: füllt die Bühne; Rückfall das Plakat, scharf mit weicher Fassung dahinter
    ///   (Kette `HomeStageMetrics.sceneImage`).
    /// - Plakat: nur das Plakat, nie ein Szenenbild.
    /// `isUnavailable` überspringt endgültig tote Adressen.
    public func imageRequest(
        for item: CatalogItem, isUnavailable: (String) -> Bool = { _ in false }
    ) -> HomeStageMetrics.ImageRequest? {
        switch arrangement {
        case .scene:
            switch HomeStageMetrics.sceneImage(for: item, isUnavailable: isUnavailable) {
            case .fill(let url):
                HomeStageMetrics.ImageRequest(
                    urlString: url, size: CGSize(width: drawnWidth, height: stageHeight), fillsTarget: true
                )
            case .fitted(let url):
                HomeStageMetrics.ImageRequest(urlString: url, size: posterSize, fillsTarget: false)
            case .none:
                nil
            }
        case .poster:
            HomeStageMetrics.posterImage(for: item, isUnavailable: isUnavailable).map {
                HomeStageMetrics.ImageRequest(urlString: $0, size: posterSize, fillsTarget: false)
            }
        }
    }
}
