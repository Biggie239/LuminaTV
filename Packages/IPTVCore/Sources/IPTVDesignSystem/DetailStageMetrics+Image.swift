import CoreGraphics
import Foundation

// Bildauftrag, Detailplakat (w780) und kleines Anbieterplakat des Detailkopfs (B-898 R5a) — aus
// `DetailStageMetrics.swift` herausgelöst (Dateilänge), ohne Verhaltensänderung.

extension DetailStageMetrics {
    // MARK: - Bildauftrag

    /// **Ladeauftrag eines Kopfbildes — Adresse, Zielgröße und Modus als eine Bestellung**, vom
    /// Vorwärmen bis zum Rendern.
    public struct ImageRequest: Equatable, Sendable {
        /// Adresse, die geladen wird (Detailplakat: `w780`).
        public let urlString: String
        /// Adresse der Bildkette: Ein endgültiger Ladefehler wird unter **dieser** Adresse gemeldet,
        /// damit `markPosterUnavailable` und die Auswahl der nächsten Adresse dieselbe Zeichenkette sehen.
        public let originalURLString: String
        public let size: CGSize
        /// Füllt das Bild die Fläche (Szenenbild) oder steht es eingepasst (Plakat)?
        public let fillsTarget: Bool
        /// Ist es ein Plakat (nie ein Szenenbild)?
        public let isPoster: Bool

        /// Was geschieht bei einem endgültigen Ladefehler? Scheitert die **große Variante** (`w780`), gilt der
        /// Fehler nicht der Adresse der Bildkette (`w500`, die auch die Karten abfragen): Der Detailkopf versucht
        /// die Originaladresse, der gemeinsame Speicher erfährt nichts. Jeder andere Fehler wird unter der
        /// geladenen Adresse gemeldet (PR #755).
        public var failureAction: FailureAction {
            urlString != originalURLString ? .retryWithOriginal(originalURLString) : .report(urlString)
        }
    }

    public enum FailureAction: Equatable, Sendable {
        /// Die große Variante ist gescheitert; die Originaladresse laden, nichts melden.
        case retryWithOriginal(String)
        /// Die geladene Adresse ist tot; der Bildkette melden.
        case report(String)
    }

    /// Das Bild des Kopfes in diesem Aufbau; `nil` ohne Bild. `scene` ist die Szenenbild-Adresse nach Güte, `poster` die
    /// Plakat-Adresse nach Güte (jeweils ohne endgültig tote Adressen). Szenenbild-Aufbau: Szenenbild, sonst das Plakat an
    /// seinem Platz im Plakat-Aufbau. Plakat: nur das Plakat.
    public func imageRequest(scene: String?, poster: String?, enlargedFailed: Set<String> = []) -> ImageRequest? {
        if arrangement == .scene, let scene = Self.usable(scene) {
            let area = CGSize(width: drawnWidth, height: headHeight)
            return ImageRequest(urlString: scene, originalURLString: scene, size: area, fillsTarget: true, isPoster: false)
        }
        return Self.usable(poster).map(Self.posterRequest(size: posterSize, enlargedFailed: enlargedFailed))
    }

    /// Fläche des Plakats: gestapelt oben über die Breite, sonst rechts neben dem Infoblock.
    var posterSize: CGSize {
        guard isStacked else { return sidePosterSize }
        return CGSize(width: min(drawnWidth, stackedPosterHeight / Self.posterAspect), height: stackedPosterHeight)
    }

    /// **Die Adresse des Gegenbildes** (B-898 R3b): Unter „Automatisch“ zeigt derselbe Kopf nach dem Drehen
    /// die andere Darstellung. Hier steht, welche Adresse er dann zuerst bestellt — aus `imageRequest` der
    /// Maße des **anderen Aufbaus**, nie von Hand gebaut (Lehre aus #738: sonst läge `w500` auf der Platte,
    /// während der Kopf `w780` verlangt). `nil`, wenn das Gegenbild dieselbe Adresse wie das gezeigte hat
    /// oder gar keine hat. Gewärmt wird nur die erste Adresse der Kette; der Rückfall auf das Original
    /// lädt bei Bedarf nach.
    public func counterpartImageURLString(
        scene: String?, poster: String?, enlargedFailed: Set<String> = []
    ) -> String? {
        let other = DetailStageMetrics(
            arrangement: arrangement == .scene ? .split : .scene,
            windowWidth: grid.windowWidth,
            visibleHeight: stage.visibleHeight,
            topInset: stage.topInset,
            bottomInset: stage.bottomInset,
            leadingInset: stage.leadingInset,
            trailingInset: stage.trailingInset,
            dynamicTypeSize: dynamicTypeSize
        )
        guard let counterpart = other.imageRequest(scene: scene, poster: poster, enlargedFailed: enlargedFailed),
              counterpart.urlString != imageRequest(scene: scene, poster: poster, enlargedFailed: enlargedFailed)?.urlString
        else { return nil }
        return counterpart.urlString
    }

    /// Bildauftrag für ein Plakat (`w780`, Rückfall Original); auch vom Apple-TV-Kopf genutzt (`TVDetailStageMetrics`).
    static func posterRequest(size: CGSize, enlargedFailed: Set<String>) -> (String) -> ImageRequest {
        { original in
            ImageRequest(
                urlString: enlargedFailed.contains(original) ? original : detailPosterURL(original), originalURLString: original,
                size: size, fillsTarget: false, isPoster: true
            )
        }
    }

    private static func usable(_ value: String?) -> String? {
        DisplayArtworkPriority.usable(value)
    }

    // MARK: - Detailplakat: TMDB w780

    /// **Das Detailplakat lädt TMDB `w780` statt `w500`** (Nutzerentscheid 2026-11-22): Auf einem
    /// randlosen Plakat über 393 pt Breite (1179 px) wäre `w500` sichtbar unscharf. Karten und
    /// Raster bleiben bei `w500`; nur diese Funktion — und damit nur der Detailkopf — schreibt die
    /// Adresse um. Der Cache-Schlüssel ist die Adresse; das Vorwärmen bestellt über denselben
    /// `imageRequest` dieselbe Adresse. Fremde Adressen (Anbieter-Cover, andere Größen) bleiben unberührt.
    public static func detailPosterURL(_ urlString: String) -> String {
        guard var components = URLComponents(string: urlString),
              components.host == tmdbImageHost,
              components.path.hasPrefix(tmdbSmallPosterPath)
        else { return urlString }
        components.path = tmdbLargePosterPath + components.path.dropFirst(tmdbSmallPosterPath.count)
        return components.string ?? urlString
    }

    private static let tmdbImageHost = "image.tmdb.org"
    private static let tmdbSmallPosterPath = "/t/p/w500/"
    private static let tmdbLargePosterPath = "/t/p/w780/"

    // MARK: - Kleines Anbieterplakat

    /// **Ist das Plakat klein?** Nach der **orientierten Quellbreite** in Pixeln (nicht nach der
    /// dekodierten Bitmap, die auf die Zielgröße verkleinert sein kann). Eine unbekannte Quellgröße
    /// zählt als groß: Das Plakat steht erst wie ein großes und wechselt, wenn die Breite bekannt ist
    /// — der Kopf springt dabei nicht, denn die Kopfhöhe ist für beide gleich (Fassung 2, Punkt 7).
    public static func isSmallPoster(sourcePixelWidth: Int?) -> Bool {
        PosterStageDecision.eligibility(sourcePixelWidth: sourcePixelWidth) == .tooSmall
    }

    /// Größe eines kleinen Plakats: so groß wie das eingepasste Plakat, höchstens `smallPosterMaxZoom`
    /// mal die Quelle **in Displaypixeln** (Quellpixel × 2 ÷ Displayskala = Punkte). Das Seitenverhältnis
    /// der Quelle bleibt; die Fläche bleibt die volle Kopfhöhe — der Rest ist weiche Fassung.
    public static func smallPosterSize(fitted: CGSize, sourcePixelSize: CGSize, displayScale: CGFloat) -> CGSize {
        guard sourcePixelSize.width > 0, sourcePixelSize.height > 0, displayScale > 0,
              fitted.width > 0, fitted.height > 0 else { return fitted }
        let maxWidth = sourcePixelSize.width * smallPosterMaxZoom / displayScale
        let maxHeight = sourcePixelSize.height * smallPosterMaxZoom / displayScale
        let factor = min(maxWidth / fitted.width, maxHeight / fitted.height, 1)
        return CGSize(width: fitted.width * factor, height: fitted.height * factor)
    }
}
