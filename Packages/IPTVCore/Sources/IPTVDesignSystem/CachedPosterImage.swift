import SwiftUI

/// Cache-first-Ersatz für `AsyncImage(url:)` in Poster-Karten (B-455). Liest `PosterImageCache`
/// SYNCHRON beim Aufbau des `body` — ein Cache-Treffer (z.B. weil `LazyVGrid` dieselbe Karte beim
/// Zurückscrollen neu aufbaut) landet dadurch schon im allerersten Render-Durchlauf im Bild-Zweig,
/// ohne den Platzhalter auch nur für einen Frame zu zeigen. Bei einem echten Cache-Miss (erstes
/// Erscheinen dieser URL im Prozess) lädt `load()` einmalig nach und blendet das Bild sanft ein
/// (B-455: "sanfter Fade statt hartem Pop" beim Farbverlauf→Bild-Wechsel) — ein Cache-Treffer
/// braucht keine Animation, das Bild ist ja schon "da".
///
/// B-673: Ein Treffer zählt nur, wenn seine Auflösung für Anzeigegröße und Display-Skalierung
/// reicht. Größere Aufrufer laden gezielt nach; der Cache behält dabei nur die beste Fassung je
/// Adresse, sodass eine kleine Karte kein späteres großes Plakat mehr dauerhaft unscharf macht.
///
/// `.id(url)` am Aufrufer erzwingt bei einem URL-Wechsel eine frische Instanz (Muster von
/// `AsyncImage` selbst übernommen, das intern ebenfalls auf die URL reagiert) — verhindert, dass
/// eine wiederverwendete View-Identität kurz das alte Bild einer anderen URL zeigt.
/// `public` seit B-533-1-Fix: die zwei tvOS-Start-Views (`TVHomeHeroStage`,
/// `TVContinueWatchingCard`) brauchen denselben gecachten Ladeweg wie `ContentPosterCard`, sonst
/// entsteht ein Cross-Rail-Cache-Miss (derselbe Titel lädt doppelt aus dem Netz) und eine
/// Motion-Inkonsistenz (`AsyncImage` poppt hart statt sanft einzublenden). Rein additive
/// Sichtbarkeits-Weitung — Verhalten und interne API (`PosterImageCache` bleibt `internal`,
/// wird nirgends direkt von außen gebraucht) sind unverändert.
/// Identität des Ladevorgangs: Adresse UND Anzeigegröße (B-596). Die Größe zählt mit, damit eine
/// geänderte Anzeigefläche den Ladeweg neu anstößt; er ist billig, weil er den Bild-Cache trifft.
private struct LoadIdentity: Equatable {
    let url: URL
    let targetSize: CGSize
    let requiredPixelSize: Int
    let fillPixels: CGSize?
}

@MainActor
public struct CachedPosterImage<Content: View, Placeholder: View>: View {
    let url: URL
    /// Anzeigegröße der Karte in Punkten (`ContentPosterCard.width/height`) — begrenzt zusammen
    /// mit `displayScale` die Downsample-Zielgröße beim Laden (TMDB-`w500`-
    /// Poster sind deutlich größer als jede Karte, siehe `decodePosterImage`-Doku).
    let targetSize: CGSize
    @ViewBuilder let content: (Image, CGImage) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    /// B-753: Meldet, dass diese Adresse KEIN Bild liefern konnte und der Platzhalter stehen
    /// bleibt — der Aufrufer kann daraufhin eine Ersatzadresse besorgen (Katalog-Raster:
    /// TMDB-Plakat statt totem Anbieter-Cover).
    ///
    /// **Feuert nur beim endgueltigen Scheitern, nie beim Abbruch.** Eine weggescrollte Karte
    /// hat kein totes Bild, sie hat nur aufgehoert zuzusehen; wer sie mitzaehlte, verbannte
    /// funktionierende Anbieter-Cover allein deshalb, weil der Nutzer schnell scrollt.
    /// Ebenso still bleibt der Fall, in dem bereits eine kleinere Fassung sichtbar ist: Dort
    /// ist ein Bild da, nur noch nicht in voller Aufloesung.
    ///
    /// **Mit der Fehlerart**: Wer daraufhin eine Ersatzadresse waehlt, muss
    /// wissen, ob die Adresse nicht taugt oder ob es gerade nur nicht ging.
    let onUnavailable: ((PosterFailureKind) -> Void)?
    /// B-823: Der Aufrufer zeigt das Bild formatfüllend (`.aspectRatio(contentMode: .fill)`) und
    /// beschneidet den Überstand. Dann reicht die längste Kante der Fläche nicht: Beide Achsen
    /// müssen die Gerätepixel erreichen, die Decode-Kante folgt aus den Quellabmessungen. Ohne
    /// diesen Schalter (Vorgabe) bleibt jeder bestehende Aufrufer unverändert.
    let fillsTarget: Bool

    @State private var cgImage: CGImage?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        url: URL,
        targetSize: CGSize,
        onUnavailable: ((PosterFailureKind) -> Void)? = nil,
        fillsTarget: Bool = false,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.init(
            url: url, targetSize: targetSize, onUnavailable: onUnavailable, fillsTarget: fillsTarget,
            contentWithBitmap: { image, _ in content(image) }, placeholder: placeholder
        )
    }

    /// Wie `init(url:…content:)`, reicht aber zusätzlich das dekodierte Bitmap durch — für einen
    /// Aufrufer, der daraus **einmal** eine winzige Fassung ableitet (Hintergrund eines eingepassten
    /// Plakats der Start-Bühne), statt das Bild live weichzuzeichnen. Derselbe Bildauftrag, kein
    /// zweiter Abruf.
    public init(
        url: URL,
        targetSize: CGSize,
        onUnavailable: ((PosterFailureKind) -> Void)? = nil,
        fillsTarget: Bool = false,
        @ViewBuilder contentWithBitmap content: @escaping (Image, CGImage) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.targetSize = targetSize
        self.onUnavailable = onUnavailable
        self.fillsTarget = fillsTarget
        self.content = content
        self.placeholder = placeholder
        // Die echte Display-Skalierung kommt erst aus der Environment. Der größenbewusste,
        // synchrone Cache-Lookup geschieht deshalb in `resolvedImage` beim ersten `body`-Aufbau.
        _cgImage = State(initialValue: nil)
    }

    public var body: some View {
        Group {
            if let cgImage = resolvedImage {
                content(Image(decorative: cgImage, scale: displayScale), cgImage)
            } else {
                placeholder()
            }
        }
        // B-596: Die Anzeigegröße gehört in die Task-Identität. Ändert sie sich
        // bei gleichem Bild — auf der Start-Bühne etwa, wenn die Rails nachträglich erscheinen und
        // die Bühne um 120 pt schrumpft —, läuft der Ladeweg erneut. Er ist billig: Er trifft den
        // Bild-Cache. (Die Helligkeitsmessung, die daran hing, ist mit B-839 entfallen.)
        .task(id: LoadIdentity(
            url: url,
            targetSize: targetSize,
            requiredPixelSize: requiredPixelSize,
            fillPixels: fillPixels
        )) {
            await load(requiredPixelSize: requiredPixelSize)
        }
    }

    private var requiredPixelSize: Int {
        posterImageRequestPixelSize(targetSize: targetSize, displayScale: displayScale)
    }

    /// Zielfläche in Gerätepixeln, nur im Fill-Modus (B-823).
    private var fillPixels: CGSize? {
        fillsTarget
            ? CGSize(width: targetSize.width * displayScale, height: targetSize.height * displayScale)
            : nil
    }

    /// Cache-Treffer, der für diese Anzeige reicht: Fill gegen die Fläche, sonst gegen die
    /// längste Kante.
    private func sufficientCachedImage(requiredPixelSize: Int) -> CGImage? {
        if let fillPixels {
            return PosterImageCache.shared.image(for: url, fillPixels: fillPixels)
        }
        return PosterImageCache.shared.image(for: url, minimumPixelSize: requiredPixelSize)
    }

    /// Ausreichend große Cache-Treffer erscheinen synchron. Eine kleinere vorhandene Fassung
    /// bleibt als sichtbarer Fallback erhalten, während `load` das Qualitäts-Upgrade versucht.
    /// Das lokale Bild schützt zusätzlich vor einer `NSCache`-Eviction während dieses Versuchs.
    private var resolvedImage: CGImage? {
        // Fill: Ob das lokale Bild genügt, weiß nur der Cache (Quellabmessungen); er hält es
        // ohnehin, sonst fiele es unten auf `cgImage` als sichtbare Zwischenfassung zurück.
        if fillPixels == nil, let cgImage,
           max(cgImage.width, cgImage.height) >= requiredPixelSize {
            return cgImage
        }
        if let cached = sufficientCachedImage(requiredPixelSize: requiredPixelSize) {
            return cached
        }
        return cgImage ?? PosterImageCache.shared.image(for: url)
    }

    /// Messkontext eines Ladevorgangs (B-711): eine Uhr, ein Start, ein Durchgang.
    private struct PixelMeasurement {
        let began: ContinuousClock.Instant
        let clock: ContinuousClock
        let generation: UInt64
    }

    private func load(requiredPixelSize: Int) async {
        let clock = ContinuousClock()
        let measurement = PixelMeasurement(
            began: clock.now, clock: clock,
            generation: await PosterPixelProbe.shared.currentGeneration
        )
        // Zweite Prüfung nach dem synchronen `body`-Lookup: Ein paralleler Ladevorgang derselben
        // URL kann den Cache zwischenzeitlich gefüllt haben.
        if let cached = sufficientCachedImage(requiredPixelSize: requiredPixelSize) {
            cgImage = cached
            await recordPixels(.memory, measurement: measurement)
            return
        }
        // Ein kleineres Bild ist kein Qualitäts-Treffer, aber weiterhin besser als der
        // Platzhalter. Lokal festhalten, damit es auch bei Netz-/Dekodierfehlern oder einer
        // zwischenzeitlichen `NSCache`-Eviction sichtbar bleibt.
        // Für die Messung ist das die sichtbare Ankunft: Das Qualitäts-Upgrade
        // dahinter erzeugt KEIN weiteres Sample — sonst meldete eine Detailseite, die das
        // kleinere Karten-Bild wiederverwendet, lange Netzzeiten trotz sofort sichtbarer Pixel.
        var fallbackVisible = false
        if let fallback = cgImage ?? PosterImageCache.shared.image(for: url) {
            cgImage = fallback
            fallbackVisible = true
            await recordPixels(.memory, measurement: measurement)
            guard !Task.isCancelled else { return }
        }
        await fetchAndApply(
            requiredPixelSize: requiredPixelSize, measurement: measurement,
            recordArrival: !fallbackVisible
        )
    }

    /// Netz-/Datei-Pfad hinter den Cache-Prüfungen. `recordArrival` ist falsch, wenn schon ein
    /// Fallback sichtbar war — dann erzeugt dieser Versuch keine weiteren Samples.
    private func fetchAndApply(
        requiredPixelSize: Int, measurement: PixelMeasurement, recordArrival: Bool
    ) async {
        let result = await PosterImagePreheater.shared.prefetch(
            url: url,
            requiredPixelSize: requiredPixelSize,
            fillPixels: fillPixels
        )
        switch result {
        case let .loaded(fromDisk):
            guard let image = sufficientCachedImage(requiredPixelSize: requiredPixelSize) else {
                if recordArrival { await recordPixels(.failed, measurement: measurement) }
                // Die Bytes waren gut genug zum Dekodieren, nur im Speicher liegt das Ergebnis
                // nicht mehr (Verdraengung). Das ist ein Zufall dieses Augenblicks, kein Urteil
                // ueber die Adresse.
                reportUnavailableIfNothingVisible(.transient)
                return
            }
            await applyDecoded(
                image,
                requiredPixelSize: requiredPixelSize,
                measurement: measurement,
                recordArrival: recordArrival,
                bytesSource: bytesSource(fromDisk: fromDisk)
            )
        case let .terminalFailure(kind):
            if recordArrival { await recordPixels(.failed, measurement: measurement) }
            reportUnavailableIfNothingVisible(kind)
        case .cancelled:
            if recordArrival { await recordPixels(.cancelled, measurement: measurement) }
        }
    }

    /// B-753: Der Rueckruf gilt der leeren Kachel, nicht dem gescheiterten Versuch. Ist trotz
    /// des Fehlschlags schon ein Bild sichtbar (kleinere Fassung aus dem Speicher), sieht der
    /// Nutzer ein Plakat — dann waere ein Ersatzweg falsch, er wuerde ein gutes Bild ersetzen.
    /// Geprueft wird erst hier, nach allen Wartestellen: Eine inzwischen abgebaute Ansicht meldet nichts mehr (B-972).
    private func reportUnavailableIfNothingVisible(_ kind: PosterFailureKind) {
        guard !Task.isCancelled, cgImage == nil else { return }
        onUnavailable?(kind)
    }

    /// **Woher die Bytes kamen** (B-723). Eine lokale Datei bleibt `file` — sie stammt aus dem
    /// Download-Bildspeicher und hat mit dem Poster-Zwischenspeicher nichts zu tun.
    private func bytesSource(fromDisk: Bool) -> PosterPixelSource {
        if url.isFileURL { return .file }
        return fromDisk ? .disk : .network
    }

    private func applyDecoded(
        _ image: CGImage,
        requiredPixelSize: Int,
        measurement: PixelMeasurement,
        recordArrival: Bool,
        bytesSource: PosterPixelSource
    ) async {
        PosterImageCache.shared.store(
            image, for: url, requestedPixelSize: requiredPixelSize
        )
        let bestAvailable = sufficientCachedImage(requiredPixelSize: requiredPixelSize) ?? image
        // „Bewegung reduzieren" (B-823): ohne Einblendung, das Bild erscheint sofort.
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            cgImage = bestAvailable
        }
        // Die Uhr stoppt, sobald die Pixel sichtbar sind. War schon ein Fallback
        // sichtbar, ist die Ankunft längst gemeldet.
        if recordArrival {
            await recordPixels(bytesSource, measurement: measurement)
        }
    }

    private func recordPixels(
        _ source: PosterPixelSource, measurement: PixelMeasurement
    ) async {
        let duration = measurement.began.duration(to: measurement.clock.now)
        let milliseconds = Int(
            duration.components.seconds * 1_000
                + duration.components.attoseconds / 1_000_000_000_000_000
        )
        await PosterPixelProbe.shared.record(
            source, milliseconds: milliseconds, generation: measurement.generation
        )
    }
}
