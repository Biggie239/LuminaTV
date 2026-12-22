import IPTVDesignSystem
import SwiftUI

/// Bildebene und Textblock der Home-Bühne (B-898 R4) — Überzeile, Titel, Meta-Zeile und
/// Kurzbeschreibung im Auslauf, dazu Bild, Plakat, Auslauf und Kopfschatten.
///
/// B-594: Ausgelagert aus `TVHomeHeroStage.swift` (Datei-Längen-Gate, Muster `PlayerZapBanner.swift`).
/// Die Member sind deshalb nicht `private` (SE-0169 begrenzt `private` auf die Deklarationsdatei).
/// Die Projektdatei wurde von Hand angepasst, NICHT über XcodeGen — das entfernt die eingecheckte
/// CocoaPods-Integration (Projektregel).
///
/// **Die Zeilen haben feste Höhen** (`TVHomeStageMetrics`), auch wenn eine Folie keine Meta-Zeile oder
/// Beschreibung hat — die Knopfreihe darunter springt nie. Der Block steht auf dem Auslauf des
/// Bildes; Titel und Beschreibung tragen die Textrollen des Modus (`primaryText`/`secondaryText`).
extension TVHomeHeroStage {
    // MARK: - Bildebene

    /// Der Bildauftrag dieser Folie — **derselbe**, den das Vorwärmen bestellt (`TVHomeStageMetrics`).
    var imageRequest: HomeStageMetrics.ImageRequest? {
        metrics.imageRequest(for: slide.item, isUnavailable: isImageUnavailable)
    }

    /// Bild (oder weiche Plakatfassung), Auslauf und Kopfschatten über dem Boden. Dekorativ: für
    /// VoiceOver unsichtbar, ohne Trefferfläche.
    var backdropLayer: some View {
        DesignTokens.background(for: colorScheme)
            .overlay { imageLayer }
            // Im Plakat-Aufbau liegt der Auslauf ZWISCHEN weicher Fassung und scharfem Plakat
            // (`posterLayout`), sonst dunkelte er das Plakat mit ab (Sichtprüfung R4).
            .overlay {
                if !drawsSceneImage, usesOuterFade { fadeLayer }
            }
            .overlay {
                Rectangle().fill(metrics.sceneFade().gradient(color: DesignTokens.background(for: colorScheme)))
            }
            .overlay(alignment: .top) { topScrim }
            .clipped()
            .accessibilityHidden(true)
    }

    /// Das Bild der Folie innerhalb der festen Bühnenhöhe. Szenenbild füllt; als Rückfall steht das
    /// Plakat scharf rechts auf seiner weichen Fassung, ohne Plakat eine flache Fläche. Nur dieses
    /// Bild bekommt `.id(url)` und wird bei einer neuen Adresse frisch aufgebaut — Text und Knöpfe
    /// behalten ihre Identität (Fokus bleibt auf dem Knopf).
    @ViewBuilder
    private var imageLayer: some View {
        if let request = imageRequest, let url = URL(string: request.urlString) {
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
                            .overlay { StageSceneScrimLayer(scrim: metrics.sceneScrim, bitmap: bitmap) }
                            .reportsShownScene(url, in: $shownScene)
                    } else {
                        posterLayout(image, bitmap: bitmap)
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

    /// Plakat scharf rechts an der Randlinie (Radius „Karte“), dahinter **dieselbe Bitmap** als
    /// winzige, hochskalierte Fassung vollflächig (`SoftPosterBackdrop`) — keine Live-Unschärfe, ein
    /// Bildauftrag. Das Plakat ist eine Überlagerung und verändert die Größe der Fassung nicht.
    private func posterLayout(_ image: Image, bitmap: CGImage) -> some View {
        SoftPosterBackdrop(bitmap: bitmap)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { fadeLayer }
            .overlay(alignment: .topTrailing) {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(width: metrics.posterSize.width, height: metrics.posterSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: TVHomeStageMetrics.posterRadius, style: .continuous))
                    .padding(.top, metrics.posterTop)
                    .padding(.trailing, metrics.posterTrailing)
            }
            // Eine Ebene für die Überblendung: Ohne Gruppe blendet SwiftUI Fassung und Auslauf
            // einzeln, und mitten im Folienwechsel schien die weiche Fassung durch den Auslauf —
            // im hellen Modus als graue Kante am Bühnenfuß (gemessen #E6E6E6 statt #F4F2F0).
            .compositingGroup()
    }

    /// Der Auslauf der ganzen Bühne gilt für Szenenbild und „ohne Bild“; im Plakat-Aufbau bringt
    /// `imageLayer` ihn selbst mit, unter dem scharfen Plakat.
    private var usesOuterFade: Bool {
        imageRequest?.fillsTarget ?? true
    }

    /// Füllt ein Szenenbild die Bühne? Dann steht der Textblock mit Lichthof auf dem dunklen Grund im Bild (Kinobühne); Plakat, Rückfall, „ohne Bild“ und der Platzhalter vor dem ersten Bild behalten den Auslauf.
    var drawsSceneImage: Bool {
        guard let request = imageRequest, request.fillsTarget else { return false }
        return ShownScene.isShowing(shownScene, requested: request.urlString)
    }

    /// Ohne Bild: flache Fläche 2, der Auslauf und der Textblock tragen die Bühne.
    private var flatSurface: some View {
        DesignTokens.surface2(for: colorScheme)
    }

    /// Weicher Auslauf in den Boden — in beiden Aufbauten und beiden Modi. Die Deckung an der
    /// Text-Oberkante erfüllt die Leseregel (`ImageFade`), gerechnet für Text samt Knopfreihe.
    private var fadeLayer: some View {
        Rectangle()
            .fill(
                metrics.fade(scheme: colorScheme, increasedContrast: contrast == .increased)
                    .gradient(color: DesignTokens.background(for: colorScheme))
            )
    }

    /// Leichter Kopfschatten für Tab-Leiste und Wortmarke: linear von `topScrimOpacity` an der
    /// Oberkante auf null (Werte und Begründung in `TVHomeStageMetrics`).
    private var topScrim: some View {
        LinearGradient(
            colors: [Color.black.opacity(TVHomeStageMetrics.topScrimOpacity), .clear],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: TVHomeStageMetrics.topScrimHeight)
    }

    // MARK: - Textblock

    /// Überzeile mit NEU, Titel, Meta-Zeile und Beschreibung als EIN Element für VoiceOver (die
    /// Knöpfe darunter bleiben separat mit eigenem Label). Das Element ist zugleich verstellbar:
    /// Hoch/Runter blättert durch die Folien, der Wert nennt „Titel n von m“.
    var stageHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleGroup
            metaRow
                .padding(.top, TVHomeStageMetrics.textGap)
            overviewRow
                .padding(.top, TVHomeStageMetrics.metaToDescription)
        }
        .frame(width: metrics.textBlockWidth, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(headerAccessibilityLabel)
        .accessibilityValue(Text("Titel \((slideIndex + 1).formatted()) von \(slideCount.formatted())"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onPage(.next)
            case .decrement: onPage(.previous)
            @unknown default: break
            }
        }
    }

    /// Überzeile und Titel liegen unten bündig in einer Gruppe fester Höhe: Ein einzeiliger Titel
    /// bleibt dicht an der Meta-Zeile, die Überzeile hängt direkt über ihm.
    private var titleGroup: some View {
        VStack(alignment: .leading, spacing: TVHomeStageMetrics.textGap) {
            Spacer(minLength: 0)
            overlineRow
            Text(stageTitle)
                .font(TextRole.display.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(TextRole.displayLineLimit)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                .stageHalo()
        }
        .frame(
            height: TVHomeStageMetrics.overlineHeight + TVHomeStageMetrics.textGap + TVHomeStageMetrics.titleHeight,
            alignment: .bottomLeading
        )
    }

    /// Überzeile „FILM“/„SERIE“, daneben „NEU“ bei ehrlichem Provider-Datum (B-462).
    private var overlineRow: some View {
        HStack(spacing: Spacing.s8) {
            Text(slide.item.kind == .series ? "Serie" : "Film")
                .font(TextRole.small.font)
                .textCase(.uppercase)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: drawsSceneImage))
                .stageHalo()
            if isNew { PosterBadge(.new).fixedSize() }
        }
        .frame(height: TVHomeStageMetrics.overlineHeight, alignment: .leading)
    }

    private var isNew: Bool {
        HeroNewBadgeDecision.isNew(addedAt: slide.content.newBadgeDate)
    }

    /// B-594: Zweizeilige Kurzbeschreibung aus dem bereits gecachten Enrichment-Read. Zwei Zeilen
    /// sind immer reserviert, auch ohne Beschreibung — sonst rückte die Meta-Zeile je Folie anders
    /// an die Knöpfe. Fehlt die Beschreibung, bleibt die Fläche leer.
    var overviewRow: some View {
        let overview = DisplayArtworkPriority.usable(slide.overviewText) ?? ""
        return Text(overview.isEmpty ? " " : overview)
            .font(TextRole.description.font)
            .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: drawsSceneImage))
            .stageHalo()
            .lineLimit(2, reservesSpace: true)
            .multilineTextAlignment(.leading)
            .frame(height: TVHomeStageMetrics.descriptionHeight, alignment: .topLeading)
    }

    /// Der Sprach-Marker gehört zur Provider-Sortierung, nicht zum Namen auf der Bühne. Die
    /// Bereinigung bleibt bewusst lokal: Katalog, Details und Wiedergabe behalten den Roh-Titel.
    var stageTitle: String {
        slide.item.title.replacingOccurrences(
            of: #"^\s*DE\s*[-|:]\s*"#,
            with: "",
            options: .regularExpression
        )
    }

    /// `★ Bewertung`, Jahr und Genre — nur vorhandene Felder rendern. Rating kommt aus dem bereits
    /// gecachten Enrichment-Read (`buildHeroSlides`), das Jahr aus dem ohnehin vorhandenen
    /// `CatalogItem`.
    ///
    /// **B-597: Der Aufbau liegt geteilt in `HeroMetaSegments`** — die iPhone-Bühne zeigt dieselbe
    /// Zeile, und der Produktentscheid lautet ausdrücklich, dass beide Bühnen identisch bleiben.
    /// Getrennte `Text`-Elemente in einem `HStack` statt `Text`-Verkettung über `+` (seit tvOS 26
    /// zugunsten von String-Interpolation deprecated).
    var metaSegments: [HeroMetaSegment] {
        HeroMetaSegments.build(
            ratingText: slide.ratingText, yearText: slide.yearText, genreText: slide.genreText
        )
    }

    /// Die Zeile bleibt auch ohne Angaben reserviert, damit Beschreibung und Knöpfe nicht je Folie
    /// wandern. Alles in Text sekundär; der Stern ist Bild und nicht Amber (Plan 3, A8).
    @ViewBuilder
    var metaRow: some View {
        let segments = metaSegments
        Group {
            if segments.isEmpty {
                Text(verbatim: " ")
            } else {
                HStack(spacing: Spacing.s8) {
                    ForEach(segments) { segment in
                        if segment.id > 0 {
                            Text(verbatim: "·").stageHalo()
                        }
                        Text(segment.text).stageHalo()
                    }
                }
            }
        }
        .font(TextRole.meta.font)
        .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: drawsSceneImage))
        .lineLimit(1)
        .frame(height: TVHomeStageMetrics.metaHeight, alignment: .leading)
    }

    /// EIN Label für den Textblock: Überzeile, Titel, „Neu“ und die Meta-Ansage (B-597: „Bewertung 7,8,
    /// 2024, Drama“ statt vorgelesenem Sternchen).
    private var headerAccessibilityLabel: Text {
        var parts = [String(localized: slide.item.kind == .series ? "Serie" : "Film"), stageTitle]
        if isNew { parts.append(String(localized: "Neu")) }
        let meta = HeroMetaSegments.accessibilityPhrase(
            ratingText: slide.ratingText, yearText: slide.yearText, genreText: slide.genreText
        )
        if !meta.isEmpty { parts.append(String(meta)) }
        if let overview = DisplayArtworkPriority.usable(slide.overviewText) { parts.append(overview) }
        return Text(verbatim: parts.joined(separator: ", "))
    }
}
