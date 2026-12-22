import IPTVDesignSystem
import SwiftUI

/// **Bühne der Detailseiten auf dem Apple TV** (B-898 R6a, Plan R6 Abschnitt 4): Bild (oder die weiche
/// Fassung des Plakats) vollflächig, oben der Kopfschatten, unten der Auslauf in den Boden. Links unten
/// im Auslauf stehen Überzeile, Titel, Meta-Zeile, Wertungsreihe, Beschreibung (zwei Zeilen),
/// Fortschrittsbalken und die Knopfreihe — der Block steht **unten bündig**, die Knopfreihe immer
/// `bottomInset` über dem Bühnenfuß. Alle Maße kommen aus `TVDetailStageMetrics`; die Ansicht rechnet
/// nicht selbst (Muster `TVHomeHeroStage`).
///
/// Die Ansicht ist reine Anzeige: Knopfreihe (`actions`) und Hinweis (`notice`, Ladeanzeige oder
/// Fehlertext an der Stelle der Beschreibung) kommen als Inhalte von außen; Fokus, Fortschritt und
/// Wiedergabe bleiben beim Screen. Kein `if` um den Bühneninhalt (PR #600), kein `ViewThatFits` um die
/// Knöpfe — nur das Bild bekommt `.id(url)` und wird bei einer neuen Adresse frisch aufgebaut.
///
/// **VoiceOver:** Bild, Auslauf und Kopfschatten sind stumm. Überzeile und Titel sind ein Element mit
/// Überschrift-Kennung, die Meta-Zeile ein Element, jede Wertung eins, dann die Beschreibung.
///
/// Bildebene und Plakat wohnen in `TVDetailStageView+Image.swift` (Dateilängen-Gate, Muster
/// `TVHomeHeroStage+Header`); die Member sind deshalb nicht `private` (SE-0169).
struct TVDetailStageView<Notice: View, Actions: View>: View {
    /// Art des Titels für die Überzeile.
    enum Kind {
        case film
        case series
    }

    let metrics: TVDetailStageMetrics
    let kind: Kind
    let title: String
    /// Solange `true`, steht die Titelgruppe unsichtbar an ihrem Platz (B-972); die Ansage kennt den Titel sofort.
    var isTitleHeld = false
    let meta: DetailMetaRow.Content
    let ratings: [DetailRating]
    let descriptionText: String?
    /// Szenenbild- und Plakat-Adresse nach Güte (ohne endgültig tote Adressen).
    let sceneURL: String?
    let posterURL: String?
    /// Fortschritt in [0, 1] für den Balken über der Knopfreihe; die Zeile selbst steht nur, wenn
    /// `metrics.rows.progress` gilt.
    let progressFraction: Double?
    /// Steht ein Hinweis (Ladefehler) an, hat er Vorrang vor einer gespeicherten Beschreibung (PR #759).
    var showsNotice = false
    /// Meldet einen endgültigen Ladefehler (Adresse der Bildkette, Art) an den Aufrufer.
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    @ViewBuilder let notice: () -> Notice
    @ViewBuilder let actions: () -> Actions

    /// Modus der Seite; die Bühne selbst zeichnet in `colorScheme`, erst unter ihr geht es in den Seitenboden über.
    @Environment(\.colorScheme) private var pageScheme
    /// Kinobühne (Nutzerentscheid 2026-12-22): in Hell und Dunkel dunkel mit heller Schrift, wie die Start-Bühne.
    var colorScheme: ColorScheme { HomeStageMetrics.stageScheme }
    @Environment(\.colorSchemeContrast) var contrast
    /// Adressen der Bildkette, deren große Variante (`w780`) gescheitert ist: Dann lädt die Bühne das Original.
    @State var enlargedFailed: Set<String> = []
    /// Das Szenenbild, das gerade wirklich zu sehen ist (B-998).
    @State var shownScene: ShownScene?

    var body: some View {
        // Bild und Auslauf sind eine Ebene für sich; Text und Knöpfe liegen darüber und bleiben bei
        // jedem Wechsel des Bildes dieselben Ansichten (Fokus bleibt auf dem Knopf).
        backdropLayer
            .frame(height: metrics.stageHeight)
            .overlay(alignment: .bottomLeading) { textColumn }
            .frame(height: metrics.stageHeight, alignment: .top)
            .clipped()
            .environment(\.colorScheme, colorScheme)
            // Unter der Bühne, im Abstand zum ersten Abschnitt: Darin stünde der Übergang als heller Streifen am Bildschirmrand.
            .overlay(alignment: .bottom) {
                StagePageTransition(height: metrics.grid.stageToFirstSection, stage: colorScheme, page: pageScheme)
            }
    }

    // MARK: - Textblock und Knopfreihe (links unten im Auslauf)

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleGroup
            if metrics.rows.meta {
                DetailMetaRow(content: meta, lineHeight: TVHomeStageMetrics.metaHeight)
                    .frame(width: metrics.textBlockWidth, alignment: .leading)
                    .padding(.top, TVHomeStageMetrics.textGap)
            }
            if metrics.rows.ratings {
                TVDetailRatingRow(ratings: ratings, width: metrics.wideRowWidth)
                    .padding(.top, TVDetailStageMetrics.ratingGap)
            }
            if metrics.rows.description {
                descriptionSlot
                    .padding(.top, TVHomeStageMetrics.metaToDescription)
            }
            if metrics.rows.progress {
                progressBar
                    .padding(.top, TVDetailStageMetrics.descriptionToProgress)
            }
            actions()
                .frame(width: metrics.wideRowWidth, height: TVHomeStageMetrics.buttonRowHeight, alignment: .leading)
                .padding(.top, metrics.rows.progress
                    ? TVDetailStageMetrics.progressToButtons : TVHomeStageMetrics.descriptionToButtons)
        }
        .environment(\.textOnImage, drawsSceneImage)
        .padding(.leading, metrics.contentLeading)
        .padding(.bottom, metrics.bottomInset)
    }

    /// Überzeile und Titel unten bündig in einer Gruppe fester Höhe: Ein einzeiliger Titel bleibt dicht
    /// an der Meta-Zeile, die Überzeile hängt direkt über ihm. Ein Element für VoiceOver, Überschrift.
    private var titleGroup: some View {
        VStack(alignment: .leading, spacing: TVHomeStageMetrics.textGap) {
            Spacer(minLength: 0)
            Text(kind == .series ? "Serie" : "Film")
                .font(TextRole.small.font)
                .textCase(.uppercase)
                .tracking(TextRole.smallTracking)
                .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: drawsSceneImage))
                .stageHalo()
                .frame(height: TVHomeStageMetrics.overlineHeight, alignment: .leading)
            Text(verbatim: title)
                .font(TextRole.display.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(TextRole.displayLineLimit)
                .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                .stageHalo()
        }
        .frame(width: metrics.textBlockWidth, height: TVDetailStageMetrics.titleGroupHeight, alignment: .bottomLeading)
        .opacity(isTitleHeld ? 0 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(String(localized: kind == .series ? "Serie" : "Film")), \(title)"))
        .accessibilityAddTraits(.isHeader)
    }

    /// Zwei Zeilen Beschreibung; fehlt sie (Laden) oder steht ein Fehler an, steht an derselben Stelle der
    /// Hinweis — ein Fehler verdrängt auch eine lokal gespeicherte Beschreibung (PR #759). Die Höhe ist fest —
    /// die Knopfreihe springt nie.
    private var descriptionSlot: some View {
        Group {
            if !showsNotice, let text = DisplayArtworkPriority.usable(descriptionText) {
                Text(verbatim: text)
                    .font(TextRole.description.font)
                    .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: drawsSceneImage))
                    .stageHalo()
                    .lineLimit(TVDetailStageMetrics.descriptionLineLimit)
                    .multilineTextAlignment(.leading)
            } else {
                // Hinweise kommen von außen (Laden, Fehler, offline); der Lichthof umfasst sie als Ganzes (B-998).
                notice().stageHalo()
            }
        }
        .frame(width: metrics.textBlockWidth, height: TVHomeStageMetrics.descriptionHeight, alignment: .topLeading)
    }

    /// Flacher Amber-Balken über einer Spur; Restzeit und Zustand stehen im Knopf (VoiceOver: stumm).
    private var progressBar: some View {
        let fraction = min(max(progressFraction ?? 0, 0), 1)
        return Capsule()
            .fill(DesignTokens.chipFill(for: colorScheme))
            .frame(width: metrics.textBlockWidth, height: TVDetailStageMetrics.progressBarHeight)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(DesignTokens.actionFill)
                    .frame(width: metrics.textBlockWidth * fraction)
            }
            .accessibilityHidden(true)
    }
}
