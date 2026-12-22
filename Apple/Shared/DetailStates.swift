import SwiftUI
import IPTVDesignSystem

#if !os(tvOS)
// Zustände der Detailseiten auf iPhone und iPad (B-898 R5b, Plan R5 3.3 und Fassung 2, Punkt 10):
// Ladeanzeige, Fehlermeldung und der neutrale Seitenrahmen, solange eine Serie lädt. Wortlaute und die
// B-653-Regeln, wann welcher Hinweis steht, bleiben bei den Screens.

/// Ladeanzeige an der Stelle, an der der Inhalt erscheint (Film: Beschreibung, Serie: Folgenbereich).
/// VoiceOver: „Wird geladen…".
struct DetailLoadingIndicator: View {
    var body: some View {
        ProgressView()
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel(Text("Wird geladen…"))
    }
}

/// Fehlermeldung statt der Beschreibung (Film). Der Abspielen-Knopf bleibt davon unberührt — Metadaten sind
/// Komfort, kein Blocker. Der Wortlaut kommt vom Screen.
struct DetailErrorNote: View {
    let message: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(message)
            .font(TextRole.description.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Vollflächige Fehlermeldung der Serie: Symbol, Meldung und „Erneut versuchen" als **Sekundärknopf**
/// (nie Amber — Amber gehört der Hauptaktion).
struct DetailRetryPanel: View {
    let message: String
    let onRetry: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Passt der Inhalt, steht er mittig; bei den größten Schriftgrößen scrollt er (Dynamic Type bis AX5).
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: some View {
        VStack(spacing: Spacing.s16) {
            Image(systemName: "exclamationmark.triangle")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text(message)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)
            Button("Erneut versuchen", action: onRetry)
                .buttonStyle(.leinwandSecondary)
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s32)
        .frame(maxWidth: .infinity)
    }
}

/// **Neutraler Seitenrahmen der Serie** (Xtream und M3U): Kopf mit Titel, ohne Angaben, Wertung und Knopf,
/// darunter ein Zustand (`below`: Ladeanzeige, Offline-Hinweis). Der Kopf steht mit denselben Maßen wie der
/// geladene — Bild, Titelblock und der erste Abschnitt behalten ihre Plätze, wenn der Inhalt eintrifft.
/// Meta-Zeile und Wertungsreihe reservieren ihre Höhe, solange ein Ladeversuch läuft
/// (`DetailHeadReservation`).
///
/// `artwork == nil`: neutraler Kopf ohne Bild (beim Laden: kein Anbieterbild, das danach ersetzt würde).
struct DetailNeutralPage<Below: View>: View {
    struct Artwork {
        let sceneURL: String?
        let posterURL: String?
        let onImageUnavailable: (String, PosterFailureKind) -> Void
    }

    let title: String
    let artwork: Artwork?
    let presentationRaw: String
    let reservation: DetailHeadReservation
    /// Gespeicherte Wertungen im Offline-Kopf (B-909 PR 3); sonst leer.
    var ratings: [DetailRating] = []
    /// Der Titel ist noch gehalten (`DetailHeadReveal`): Er steht unsichtbar an seinem Platz.
    var isTitleHeld = false
    @ViewBuilder let below: () -> Below

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.artworkContext) private var artworkContext

    var body: some View {
        GeometryReader { proxy in
            let metrics = DetailStageMetrics.forDetail(
                style: ArtworkPresentation.style(raw: presentationRaw, context: artworkContext), proxy: proxy, dynamicTypeSize: dynamicTypeSize,
                content: DetailHeadContent(title: title, ratings: ratings), reservation: reservation
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DetailStageView(
                        metrics: metrics,
                        kind: .series,
                        title: title,
                        isTitleHeld: isTitleHeld,
                        meta: DetailMetaRow.Content(),
                        ratings: ratings,
                        sceneURL: artwork?.sceneURL,
                        posterURL: artwork?.posterURL,
                        onImageUnavailable: artwork?.onImageUnavailable,
                        warmsCounterpart: ArtworkPresentation.choice(raw: presentationRaw, context: artworkContext) == .automatic,
                        actions: { EmptyView() }
                    )
                    .detailScrollHint(metrics)
                    below()
                        .frame(maxWidth: .infinity)
                        .padding(.leading, metrics.contentLeading)
                        .padding(.trailing, metrics.contentTrailing)
                        .detailFirstSection(metrics)
                        .padding(.bottom, Spacing.s32)
                }
            }
            .ignoresSafeArea(edges: .top)
            .detailStageBars(metrics)
        }
    }
}
#endif
