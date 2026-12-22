import CoreGraphics
import Foundation
import ImageIO

/// Dünner `Sendable`-Wrapper um `CGImage` für den Actor-Hop beim Dekodieren (B-455): `CGImage`
/// ist laut Apple-Dokumentation ein unveränderlicher, thread-sicherer Referenztyp, trägt aber
/// selbst keine `Sendable`-Konformität. Der `@unchecked Sendable` hier ist bewusst eng auf genau
/// diesen bekanntlich sicheren Fall begrenzt — kein genereller Warning-Silencer.
struct DecodedPosterImage: @unchecked Sendable {
    let cgImage: CGImage
    /// Abmessungen der Quelle in Pixeln (nach Ausrichtung). Nur im Fill-Modus gelesen (B-823),
    /// sonst `nil` — der Cache braucht sie, um eine Fill-Anfrage gegen ein vorhandenes Bild zu
    /// beurteilen.
    var sourcePixelSize: CGSize?
}

/// B-823: Längste Decode-Kante für ein **formatfüllend** (`.fill`) angezeigtes Bild.
///
/// Die längste-Kante-Regel (`posterImageRequestPixelSize`) passt für Poster, die ihre Fläche im
/// Seitenverhältnis ausfüllen. Bei `.fill` wird die Quelle skaliert, bis BEIDE Achsen die Fläche
/// decken, und der Überstand beschnitten: Ein 16:9-Bild in einer hochformatigen Bühne muss auf der
/// kurzen Kante die Höhe der Fläche erreichen, nicht nur ihre Breite. Maßgeblich ist daher
/// `max(Ziel-B / Quell-B, Ziel-H / Quell-H)`. Nie größer als die Quelle selbst.
func posterFillDecodeEdge(source: CGSize, fillPixels: CGSize) -> Int {
    let fallback = max(1, Int(max(fillPixels.width, fillPixels.height).rounded(.up)))
    guard source.width > 0, source.height > 0,
          fillPixels.width.isFinite, fillPixels.height.isFinite
    else { return fallback }
    let scale = max(fillPixels.width / source.width, fillPixels.height / source.height)
    let longest = max(source.width, source.height)
    return max(1, Int(min((scale * longest).rounded(.up), longest)))
}

/// Quellabmessungen per ImageIO-Properties, ohne zu dekodieren. Die EXIF-Ausrichtung 5–8 vertauscht
/// die Achsen; der Thumbnail-Pfad wendet sie an (`kCGImageSourceCreateThumbnailWithTransform`).
func posterSourcePixelSize(of source: CGImageSource) -> CGSize? {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
          width > 0, height > 0
    else { return nil }
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    return (5...8).contains(orientation)
        ? CGSize(width: height, height: width)
        : CGSize(width: width, height: height)
}

/// Reine Dekodier-Funktion (kein Actor-, kein UIKit-Zugriff): wandelt rohe Bild-Bytes über
/// ImageIO in ein `CGImage`. Bewusst ImageIO statt `UIImage(data:)` — die Projektregel "kein
/// UIKit" verbietet den naheliegenderen `UIImage`-Weg; ImageIO deckt denselben Bedarf
/// rein über CoreGraphics/Foundation ab. Läuft typischerweise in einem Hintergrund-Task (siehe
/// `CachedPosterImage`), damit größere Poster nicht den Main-Thread blockieren.
///
/// `maxPixelSize`: TMDB liefert Poster als `w500` (~500×750 px, siehe
/// `TMDBModels.swift`) — deutlich größer als eine Poster-Karte (~104–226 pt) je gebraucht. Statt
/// voll zu dekodieren und danach zu skalieren, erzeugt ImageIO das heruntergerechnete Bild direkt
/// aus der Quelle (`CGImageSourceCreateThumbnailAtIndex`, effizienter Downsample-Pfad seit WWDC18
/// "Image and Graphics Best Practices") — begrenzt die LÄNGERE Kante auf `maxPixelSize`, Seiten-
/// verhältnis bleibt erhalten. Reduziert sowohl Dekodier-Kosten als auch den Cache-Speicherbedarf
/// (`decodedImageMemoryCost`). `nil` (z.B. in Tests ohne Zielgröße) behält die Originalauflösung.
///
/// `fillPixels` (B-823): Zielfläche in Gerätepixeln für ein formatfüllend angezeigtes Bild. Gesetzt,
/// ersetzt die aus den Quellabmessungen berechnete Kante (`posterFillDecodeEdge`) `maxPixelSize`;
/// ohne Wert bleibt alles wie zuvor.
func decodePosterImage(
    data: Data, maxPixelSize: Int? = nil, fillPixels: CGSize? = nil
) -> DecodedPosterImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    var sourcePixelSize: CGSize?
    var maxPixelSize = maxPixelSize
    if let fillPixels {
        sourcePixelSize = posterSourcePixelSize(of: source)
        if let sourcePixelSize {
            maxPixelSize = posterFillDecodeEdge(source: sourcePixelSize, fillPixels: fillPixels)
        }
    }
    if let maxPixelSize, maxPixelSize > 0 {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return DecodedPosterImage(cgImage: thumbnail, sourcePixelSize: sourcePixelSize)
        }
        // Thumbnail-Erzeugung kann bei sehr kleinen/exotischen Quellen scheitern — dann lieber
        // die Volldekodierung als gar kein Bild.
    }
    guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return DecodedPosterImage(cgImage: cgImage, sourcePixelSize: sourcePixelSize)
}

/// Näherungsweiser dekodierter Speicherbedarf in Bytes (4 Bytes/Pixel, RGBA) — reine Funktion für
/// den `NSCache.totalCostLimit`-Deckel unten (ein reiner `countLimit`
/// begrenzt nur die ANZAHL, nicht die Größe der Einträge — die damals erlaubten 400
/// volldekodierten TMDB-`w500`-Poster à ~1,5 MB wären ~600 MB resident gewesen und hätten die
/// App genau beim langen Grid-Scrollen killen können, den dieser Fix eigentlich adressiert.
/// Genau deshalb ist die Stückzahl bis heute die SEKUNDÄRE Grenze: Sie darf mitwachsen,
/// solange der Byte-Deckel zuerst greift — siehe `PosterImageCache.countLimit`).
func decodedImageMemoryCost(width: Int, height: Int) -> Int {
    max(0, width) * max(0, height) * 4
}

/// Längere Zielkante in Gerätepixeln. Der Cache vergleicht Bildqualität in Pixeln, während
/// SwiftUI-Karten ihre Größe in Punkten angeben; die Display-Skalierung verbindet beide Welten.
func posterImageRequestPixelSize(targetSize: CGSize, displayScale: CGFloat) -> Int {
    let pixelSize = max(targetSize.width, targetSize.height) * displayScale
    guard pixelSize.isFinite else { return 1 }
    return max(1, Int(pixelSize.rounded(.up)))
}

/// Prozessweiter In-Memory-Bild-Cache für Poster-Karten (B-455 Root Cause, Gerätetest 2026-07-12):
/// `AsyncImage` hat KEINEN eigenen Bild-Cache über die Lebenszeit seiner View hinaus — verwirft
/// `LazyVGrid` beim Scrollen eine weit weggescrollte Karte und baut sie beim Zurückscrollen neu
/// auf, startet `AsyncImagePhase` IMMER wieder bei `.empty`, obwohl dasselbe Bild kurz zuvor schon
/// geladen war. Sichtbarer Effekt: Platzhalter-/Farbverlauf-Blitz bei jedem Zell-Neubau während
/// des Scrollens — nicht nur einmalig beim ersten Laden. Dieser Cache hält bereits dekodierte
/// `CGImage`s fest (URL-Schlüssel, `NSCache` mit automatischer Speicher-Eviction unter Druck),
/// damit ein Zell-Neubau das Bild SOFORT synchron zeigen kann statt erneut zu laden/dekodieren.
///
/// `@MainActor` statt `actor`: jeder Zugriff kommt ohnehin aus SwiftUI-View-Code (MainActor) —
/// eine synchrone Lese-API ist Voraussetzung dafür, dass `CachedPosterImage.init` das gecachte
/// Bild bereits vor dem ersten Render-Durchlauf setzen kann (kein Ein-Frame-Flackern).
@MainActor
final class PosterImageCache {
    static let shared = PosterImageCache()

    /// Primäre, entscheidende Grenze: begrenzt den TATSÄCHLICHEN
    /// Speicherverbrauch unabhängig von Bildgröße und Anzahl.
    ///
    /// **Von 64 auf 128 MB angehoben (B-786, Nutzerentscheid 2026-09-05).** Die Startseite darf
    /// künftig bis zu sechs Entdecken-Reihen tragen; zusammen mit Weiterschauen, Favoriten und den
    /// zwei Trend-Reihen sind das zehn Reihen à 20 Karten. Auf iPhone und iPad kostet ein Plakat
    /// in Anzeigegröße rund 0,58 MB (312×468 px @3x × 4 Byte), zehn Reihen also grob 117 MB — mit
    /// 64 MB hätte sich das Vorladen aus B-775 zur Hälfte selbst wieder verdrängt.
    ///
    /// **B-898 R2: auf 192 MB nachgerechnet.** Plakate in Reihen werden auf dem iPhone größer
    /// (rund 1,0 bis 1,3 MB je Plakat @3x statt 0,58 MB); die Rechnung je Geometrie steht in
    /// `PosterCacheBudget`. Die Zahl dort ist die Quelle; die Absätze unten beschreiben den
    /// Stand von B-786 und gelten sinngemäß mit der größeren Obergrenze weiter.
    ///
    /// **Warum das vertretbar ist:** `NSCache` ist eine Obergrenze, keine Reservierung. Unter
    /// Speicherdruck räumt das System selbsttätig ab (`NSCache` mit automatischer Eviction, siehe
    /// Typ-Doku oben). Die App belegt also nicht dauerhaft 128 MB, sie darf nur bis dahin, wenn
    /// Platz ist.
    ///
    /// **Auf tvOS wäre die Anhebung nicht nötig** — dort liegen Plakate @1x bei rund 0,21 MB, zehn
    /// Reihen kosten etwa 42 MB und hätten auch in 64 MB gepasst. Der Deckel bleibt trotzdem
    /// plattformgleich: Eine Obergrenze, die nie erreicht wird, kostet nichts, und zwei Zahlen
    /// wären eine Fallunterscheidung ohne Nutzen.
    ///
    /// **Was die Anhebung NICHT löst:** 128 MB fassen die Reihenplakate ohne Luft für die
    /// bildschirmbreiten Bühnen-Backdrops, und 200 Bilder beim Kaltstart zu holen bleibt viel
    /// Arbeit, unabhängig vom Speicher. Dafür deckelt B-786 zusätzlich das Vorladen selbst.
    ///
    /// **Der Wert selbst liegt in `PosterCacheBudget`** (B-786, PR 2): Die Startseite muss ihr
    /// Vorladen gegen dasselbe Budget zuschneiden, und dafür müsste sonst dieser ganze Typ
    /// öffentlich werden. Hier bleibt nur die Zuweisung.
    ///
    /// `nonisolated`, weil eine unveränderliche Zahl keine Isolation braucht: Die
    /// `@MainActor`-Isolation des Caches schützt seinen Zustand, nicht diese Konstante.
    nonisolated static let totalCostLimitBytes = PosterCacheBudget.totalBytes

    /// Sekundäre Grenze — verhindert unnötig viele Einträge, greift aber selten zuerst
    /// (der Speicher-Deckel limitiert in der Regel früher). Wächst mit `totalCostLimitBytes` mit:
    /// Allein zehn Startseiten-Reihen bringen 200 Plakate mit, dazu kommen Raster, Suche und
    /// Detailseiten aus derselben prozessweiten Ablage. Bliebe die Stückzahl bei 400, würde
    /// ausgerechnet sie zur bindenden Grenze — und zwar bevor der Speicher überhaupt voll ist.
    nonisolated static let countLimit = 800

    private let cache: NSCache<NSURL, CGImageBox> = {
        let cache = NSCache<NSURL, CGImageBox>()
        cache.countLimit = PosterImageCache.countLimit
        cache.totalCostLimit = PosterImageCache.totalCostLimitBytes
        return cache
    }()

    private init() {}

    /// Liefert nur eine Fassung, deren längere Kante die aktuelle Anzeigeanforderung erfüllt.
    /// Eine kleinere Fassung bleibt im Cache, gilt für größere Karten aber als Miss und wird
    /// dadurch gezielt durch eine besser aufgelöste Fassung ersetzt (B-673).
    func image(for url: URL, minimumPixelSize: Int = 1) -> CGImage? {
        guard let cached = cache.object(forKey: url as NSURL),
              cached.supportedPixelSize >= max(1, minimumPixelSize)
        else { return nil }
        return cached.cgImage
    }

    /// B-823: Fill-Anfrage. Ein Treffer braucht bekannte Quellabmessungen — ohne sie lässt sich nicht
    /// beurteilen, ob die Fassung beide Achsen der Fläche deckt, und die Anfrage gilt als Miss.
    /// Reicht die gespeicherte Fassung für diese Anfrage? Eine Fill-Anfrage wird gegen die Fläche
    /// geprüft, alle anderen wie zuvor gegen die längste Kante.
    func hasImage(for key: PosterImagePreheater.RequestKey) -> Bool {
        if let fillPixels = key.fillPixels {
            return image(for: key.url, fillPixels: fillPixels) != nil
        }
        return image(for: key.url, minimumPixelSize: key.requiredPixelSize) != nil
    }

    func image(for url: URL, fillPixels: CGSize) -> CGImage? {
        guard let cached = cache.object(forKey: url as NSURL),
              let source = cached.sourcePixelSize,
              max(cached.cgImage.width, cached.cgImage.height)
                  >= posterFillDecodeEdge(source: source, fillPixels: fillPixels)
        else { return nil }
        return cached.cgImage
    }

    func image(for url: URL, targetSize: CGSize, displayScale: CGFloat) -> CGImage? {
        image(
            for: url,
            minimumPixelSize: posterImageRequestPixelSize(
                targetSize: targetSize,
                displayScale: displayScale
            )
        )
    }

    /// `cost` bildet den echten dekodierten Speicherbedarf ab (siehe `decodedImageMemoryCost`) —
    /// erst dadurch kann `totalCostLimit` oben tatsächlich Bytes statt nur Einträge deckeln.
    /// `requestedPixelSize` hält zusätzlich fest, bis zu welcher Zielgröße die Quelle bereits
    /// neu geladen wurde. Ist das Original selbst kleiner, bleibt es damit als bestmögliche
    /// Fassung verwendbar, statt bei jedem Zell-Neuaufbau erneut aus dem Netz zu kommen.
    /// `sourcePixelSize` (B-823) sind die Quellabmessungen der Adresse; sie gelten für die Adresse,
    /// nicht für die einzelne Fassung, und bleiben deshalb auch bei einer größeren vorhandenen
    /// Fassung erhalten bzw. werden nachgetragen.
    func store(
        _ image: CGImage, for url: URL, requestedPixelSize: Int? = nil,
        sourcePixelSize: CGSize? = nil
    ) {
        let key = url as NSURL
        let imagePixelSize = max(image.width, image.height)
        let supportedPixelSize = max(imagePixelSize, requestedPixelSize ?? imagePixelSize)

        if let cached = cache.object(forKey: key) {
            let cachedImagePixelSize = max(cached.cgImage.width, cached.cgImage.height)
            let combinedSupport = max(cached.supportedPixelSize, supportedPixelSize)

            let knownSource = cached.sourcePixelSize ?? sourcePixelSize
            if imagePixelSize <= cachedImagePixelSize {
                guard combinedSupport > cached.supportedPixelSize
                    || (cached.sourcePixelSize == nil && sourcePixelSize != nil)
                else { return }
                let cost = decodedImageMemoryCost(
                    width: cached.cgImage.width,
                    height: cached.cgImage.height
                )
                cache.setObject(
                    CGImageBox(
                        cgImage: cached.cgImage,
                        supportedPixelSize: combinedSupport,
                        sourcePixelSize: knownSource
                    ),
                    forKey: key,
                    cost: cost
                )
                return
            }

            let cost = decodedImageMemoryCost(width: image.width, height: image.height)
            cache.setObject(
                CGImageBox(
                    cgImage: image, supportedPixelSize: combinedSupport,
                    sourcePixelSize: knownSource
                ),
                forKey: key,
                cost: cost
            )
            return
        }

        let cost = decodedImageMemoryCost(width: image.width, height: image.height)
        cache.setObject(
            CGImageBox(
                cgImage: image, supportedPixelSize: supportedPixelSize,
                sourcePixelSize: sourcePixelSize
            ),
            forKey: key,
            cost: cost
        )
    }

    #if DEBUG
    /// Nur für Tests: bestätigt, dass ein Speicher-Deckel tatsächlich gesetzt ist (belegt keine
    /// öffentliche API).
    var totalCostLimitForTesting: Int { cache.totalCostLimit }

    /// Nur für Tests: belegt, dass die Stückzahl-Grenze mit dem Speicher-Deckel mitgewachsen ist
    /// und nicht selbst zur bindenden Grenze wird.
    var countLimitForTesting: Int { cache.countLimit }
    #endif
}

/// `NSCache` verlangt Referenztyp-Werte — dünne Box um `CGImage`.
private final class CGImageBox {
    let cgImage: CGImage
    let supportedPixelSize: Int
    let sourcePixelSize: CGSize?

    init(cgImage: CGImage, supportedPixelSize: Int, sourcePixelSize: CGSize? = nil) {
        self.cgImage = cgImage
        self.supportedPixelSize = supportedPixelSize
        self.sourcePixelSize = sourcePixelSize
    }
}
