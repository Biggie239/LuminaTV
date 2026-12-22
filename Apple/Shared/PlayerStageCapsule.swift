#if DEBUG
import IPTVDesignSystem
import SwiftUI

/// Kapsel „Überspringen“ / „Nächste Folge“ im Prüfstand (B-898 R9-5, nur DEBUG): eine **ausdrücklich rein visuelle
/// Teilansicht** ohne Automat, Ticket, Sitzung und Fokusregeln. Sie nimmt die echten Bausteine des Aussehens
/// (`CapsuleChrome`, `SkipOfferCountdownRing`, `SkipOfferButton.Metrics`, Platz aus `SkipOfferPlacement`, Texte aus
/// `SkipOfferText`) und baut den Knopf mit demselben Aufbau wie `SkipOfferButton.primaryButton`/`cancelButton` nach —
/// über einem Testbild, mit „Bewegung reduzieren“ und (Apple TV) mit festem Fokus auf einem der beiden Knöpfe. Den
/// echten Weg (Automat, Fokus, Kommandos) belegt die Serienwiedergabe mit `-UITestEpisodeSegments YES`.
struct PlayerStageCapsule: View {
    enum Kind {
        case skip, nextEpisode, countdown(focus: SkipOfferFocusTarget)
    }

    let kind: Kind
    /// Restsekunden der Zählung (nur Anzeige).
    private let remaining = 7

    #if os(tvOS)
    @FocusState private var focus: SkipOfferFocusTarget?
    #endif

    var body: some View {
        GeometryReader { proxy in
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.horizontal, SkipOfferPlacement.horizontalInset(windowWidth: proxy.size.width))
                .padding(.bottom, SkipOfferPlacement.hiddenBottomInset)
        }
        #if os(tvOS)
        .focusSection()
        .onAppear {
            if case let .countdown(target) = kind { focus = target } else { focus = .primary }
        }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .skip:
            primary(title: .skip, showsRing: false)
        case .nextEpisode:
            primary(title: .nextEpisode, showsRing: false)
        case .countdown:
            #if os(tvOS)
            HStack(spacing: SkipOfferButton.Metrics.spacing) {
                primary(title: .nextEpisode, showsRing: true)
                cancel
            }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SkipOfferButton.Metrics.spacing) {
                    primary(title: .nextEpisode, showsRing: true)
                    cancel
                }
                VStack(alignment: .trailing, spacing: SkipOfferButton.Metrics.spacing) {
                    primary(title: .nextEpisode, showsRing: true)
                    cancel
                }
            }
            #endif
        }
    }

    private func primary(title: SkipOfferText, showsRing: Bool) -> some View {
        let button = Button {} label: {
            HStack(spacing: 10) { // raster-ausnahme: Abstand Ring–Text wie `SkipOfferButton`
                if showsRing {
                    SkipOfferCountdownRing(remaining: remaining)
                } else {
                    Image(systemName: "forward.fill").accessibilityHidden(true)
                }
                Text(title.key)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .modifier(CapsuleChrome())
        }
        #if os(tvOS)
        return button.buttonStyle(SkipOfferCapsuleFocusStyle()).focused($focus, equals: .primary)
            .overlay { SkipOfferFocusRing(isFocused: focus == .primary) }.designMeasured("capsule.primary")
        #else
        return button.buttonStyle(.plain).designMeasured("capsule.primary")
        #endif
    }

    private var cancel: some View {
        let button = Button {} label: {
            Text(SkipOfferText.cancel.key)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(CapsuleChrome())
        }
        #if os(tvOS)
        return button.buttonStyle(SkipOfferCapsuleFocusStyle()).focused($focus, equals: .cancel)
            .overlay { SkipOfferFocusRing(isFocused: focus == .cancel) }.designMeasured("capsule.cancel")
        #else
        return button.buttonStyle(.plain).designMeasured("capsule.cancel")
        #endif
    }
}
#endif
