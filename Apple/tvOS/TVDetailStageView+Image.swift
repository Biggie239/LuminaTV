import IPTVDesignSystem
import SwiftUI

/// Bildebene der Detail-Bühne (B-898 R6a) — Bild, Plakat, Auslauf und Kopfschatten.
///
/// Ausgelagert aus `TVDetailStageView.swift` (Dateilängen-Gate, Muster `TVHomeHeroStage+Header`). Die
/// Projektdatei wurde mit XcodeGen ergänzt und die Pod-Integration danach neu erzeugt (Projektregel).
extension TVDetailStageView {
    // MARK: - Bildauftrag

    /// Der Bildauftrag dieser Bühne — Szenenbild, Plakat und Rückfall in **einer** Bestellung
    /// (`TVDetailStageMetrics.imageRequest`).
    var imageRequest: DetailStageMetrics.ImageRequest? {
        metrics.imageRequest(scene: sceneURL, poster: posterURL, enlargedFailed: enlargedFailed)
    }

    /// Bild (oder weiche Plakatfassung), Auslauf und Kopfschatten über dem Boden. Dekorativ: für
    /// VoiceOver unsichtbar, ohne Trefferfläche.
    var backdropLayer: some View {
        DesignTokens.background(for: colorScheme)
            .overlay { imageLayer }
            // Im Plakat-Aufbau liegt der Auslauf ZWISCHEN weicher Fassung und scharfem Plakat
            // (`TVDetailPosterLayer`), sonst dunkelte er das Plakat mit ab (Sichtprüfung R4).
            .overlay {
                if drawsSceneImage { sceneFadeLayer } else if usesOuterFade { fadeLayer }
            }
            .overlay(alignment: .top) { topScrim }
            .clipped()
            .accessibilityHidden(true)
    }

    /// Das Bild innerhalb der festen Bühnenhöhe. Nur dieses Bild bekommt `.id(url)` und wird bei einer
    /// neuen Adresse frisch aufgebaut — Text und Knöpfe behalten ihre Identität.
    @ViewBuilder
    private var imageLayer: some View {
        if let request = imageRequest, let url = URL(string: request.urlString) {
            CachedPosterImage(
                url: url,
                targetSize: request.size,
                onUnavailable: { handleFailure(of: request, kind: $0) },
                fillsTarget: request.fillsTarget,
                contentWithBitmap: { image, bitmap in
                    if request.fillsTarget {
                        // `Color.clear` gibt die Größe vor: Der Überstand des Füllens verschöbe sonst den Schatten.
                        Color.clear
                            .overlay { image.resizable().scaledToFill() }
                            .clipped()
                            .overlay { StageSceneScrimLayer(scrim: metrics.sceneScrim, bitmap: bitmap) }
                            .reportsShownScene(url, in: $shownScene)
                    } else {
                        TVDetailPosterLayer(image: image, bitmap: bitmap, url: url, metrics: metrics, fade: fade)
                    }
                },
                placeholder: {
                    flatSurface.overlay {
                        if !request.fillsTarget { fadeLayer }
                    }
                }
            )
            .id(url)
        } else {
            flatSurface
        }
    }

    /// Der Auslauf der ganzen Bühne gilt für Szenenbild und „ohne Bild“; im Plakat-Aufbau bringt
    /// `imageLayer` ihn selbst mit, unter dem scharfen Plakat.
    private var usesOuterFade: Bool {
        imageRequest?.fillsTarget ?? true
    }

    /// Füllt ein Szenenbild die Bühne? Dann steht der Textblock mit Lichthof auf dem Schatten im Bild (Kinobühne), und das
    /// Fußband läuft in den dunklen Boden; Plakat, Rückfall und „ohne Bild“ behalten den Auslauf.
    var drawsSceneImage: Bool {
        guard let request = imageRequest, request.fillsTarget else { return false }
        return ShownScene.isShowing(shownScene, requested: request.urlString)
    }

    /// Das Fußband unter der Knopfreihe (B-998).
    private var sceneFadeLayer: some View {
        Rectangle().fill(metrics.sceneFade().gradient(color: DesignTokens.background(for: colorScheme)))
    }

    /// Ohne Bild: flache Fläche 2 (keine Initiale), der Auslauf und der Textblock tragen die Bühne.
    private var flatSurface: some View {
        DesignTokens.surface2(for: colorScheme)
    }

    private var fade: ImageFade {
        metrics.fade(scheme: colorScheme, increasedContrast: contrast == .increased)
    }

    /// Weicher Auslauf in den Boden — gerechnet für den größten Block (`TVDetailStageMetrics`).
    private var fadeLayer: some View {
        Rectangle().fill(fade.gradient(color: DesignTokens.background(for: colorScheme)))
    }

    /// Leichter Kopfschatten für Tab-Leiste und Wortmarke (Werte wie auf der Start-Bühne).
    private var topScrim: some View {
        LinearGradient(
            colors: [Color.black.opacity(TVHomeStageMetrics.topScrimOpacity), .clear],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: TVHomeStageMetrics.topScrimHeight)
    }

    /// Fehler eines Bildauftrags: Die große Variante fällt auf das Original zurück, alles andere geht an die Bildkette.
    private func handleFailure(of request: DetailStageMetrics.ImageRequest, kind: PosterFailureKind) {
        switch request.failureAction {
        case .retryWithOriginal(let original): enlargedFailed.insert(original)
        case .report(let address): onImageUnavailable?(address, kind)
        }
    }
}

// MARK: - Plakat

/// Plakat scharf rechts an der Randlinie (Radius „Karte“), dahinter **dieselbe Bitmap** als winzige,
/// hochskalierte Fassung vollflächig (`SoftPosterBackdrop`) — keine Live-Unschärfe, ein Bildauftrag.
/// Der Auslauf liegt zwischen Fassung und Plakat. Ein kleines Anbieterplakat (Quellbreite unter 400 px,
/// `DetailStageMetrics.isSmallPoster`) wird höchstens 2-fach in Displaypixeln vergrößert und steht
/// mittig im Plakatfeld; das Feld behält seine Größe, die Bühne springt nicht. Eine unbekannte
/// Quellgröße zählt als groß.
struct TVDetailPosterLayer: View {
    let image: Image
    let bitmap: CGImage
    let url: URL
    let metrics: TVDetailStageMetrics
    let fade: ImageFade

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var sourceSize: CGSize?

    private struct SourceKey: Hashable {
        let url: URL
        let bitmapWidth: Int
    }

    private var posterSize: CGSize {
        guard DetailStageMetrics.isSmallPoster(sourcePixelWidth: sourceSize.map { Int($0.width) }) else {
            return metrics.posterSize
        }
        return DetailStageMetrics.smallPosterSize(
            fitted: metrics.posterSize, sourcePixelSize: sourceSize ?? .zero, displayScale: displayScale
        )
    }

    var body: some View {
        let field = metrics.posterSize
        let size = posterSize
        SoftPosterBackdrop(bitmap: bitmap, identity: url)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                Rectangle().fill(fade.gradient(color: DesignTokens.background(for: colorScheme)))
            }
            .overlay(alignment: .topTrailing) {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: TVHomeStageMetrics.posterRadius, style: .continuous))
                    .frame(width: field.width, height: field.height)
                    .padding(.top, metrics.posterTop)
                    .padding(.trailing, metrics.posterTrailing)
            }
            // Eine Ebene für die Überblendung (Befund der Start-Bühne: sonst schien die weiche Fassung
            // durch den Auslauf).
            .compositingGroup()
            // Die Quellbreite kommt aus den Kopfdaten der Platte (kein Netz): Sie ist da, sobald das
            // Bild geladen ist.
            .task(id: SourceKey(url: url, bitmapWidth: bitmap.width)) {
                let size = await PosterImagePreheater.shared.sourcePixelSize(for: url, allowNetwork: false)
                // Eine abgelöste Abfrage kehrt mit `nil` zurück und darf die bekannte Größe nicht löschen.
                guard !Task.isCancelled else { return }
                sourceSize = size
            }
    }
}
