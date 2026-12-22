#if os(tvOS)
import SwiftUI
import IPTVPlayerSession

/// Träger der Systemaktionen auf Apple TV mit AVKit (B-907 PR 4b). Er umschließt die Wiedergabefläche, hält den
/// Zustand der Systemleiste und meldet das Angebot an den bestehenden Treiber, der die einmalige VoiceOver-Ansage
/// je Ticket macht (die eine Senke; Automat und Treiber sind unverändert).
///
/// **Kein Zähllauf:** Auf dem Systemweg gibt es keine Zählung, `begin` des Automaten liefe ohne Zählung ins Leere.
/// Deshalb gibt es kein `.task(id:)` und kein Auslösen; der Träger ruft nur `observe`.
struct SkipOfferSystemActionsHost<Content: View>: View {
    let offer: SkipOfferSystemOffer?
    let isPiPActive: Bool
    @ViewBuilder let content: (SkipOfferSystemWiring) -> Content

    @State private var driver = SkipOfferCountdownDriver<PlayerOfferTicket>()
    @State private var bar = SkipOfferTransportBarModel()

    var body: some View {
        content(wiring)
            .onChange(of: stage, initial: true) { _, new in
                guard let new, let offer else { return }
                driver.observe(new, live: { live(for: offer) })
            }
    }

    /// Verdeckt nach der einen Regel des Systemwegs (`SkipOfferSystemCoverage`).
    private var stage: SkipOfferStage<PlayerOfferTicket>? {
        guard let offer else { return nil }
        return SkipOfferStage(
            ticket: offer.ticket,
            presentation: offer.presentation,
            isCovered: SkipOfferSystemCoverage.isCovered(
                barCovers: bar.coversOffer, isPiPActive: isPiPActive, surfaceCovers: offer.surfaceCovers
            ),
            isPlaying: offer.isPlaying
        )
    }

    /// Der Zustand dieses Moments: die Wurzel liest die Sitzung, der Träger fügt Leiste und Bild-im-Bild hinzu.
    private func live(for offer: SkipOfferSystemOffer) -> SkipOfferLive<PlayerOfferTicket>? {
        offer.live().map {
            SkipOfferLive(
                ticket: $0.ticket,
                presentation: $0.presentation,
                isPlaying: $0.isPlaying,
                storedCovered: SkipOfferSystemCoverage.isCovered(
                    barCovers: bar.coversOffer, isPiPActive: isPiPActive, surfaceCovers: $0.storedCovered
                )
            )
        }
    }

    private var wiring: SkipOfferSystemWiring {
        SkipOfferSystemWiring(
            list: offer.map { SkipOfferSystemActionList(ticket: $0.ticket, presentation: $0.presentation) },
            onSkip: { offer?.onSkip($0) },
            onPlayNext: { offer?.onPlayNext($0) },
            onResumeTitle: { offer?.onResumeTitle($0) },
            willTransition: { [bar] in bar.willTransition(toVisible: $0) },
            didFinish: { [bar] in bar.didFinish(transition: $0, finished: $1) },
            resetBar: { [bar] in bar.resetToUnknown() }
        )
    }
}

/// Der Zustand der Systemleiste als beobachtbare Hülle um den reinen Wert, damit die Ansicht bei Wechsel neu rechnet.
@MainActor
@Observable
final class SkipOfferTransportBarModel {
    private var bar = SkipOfferTransportBar()

    var coversOffer: Bool { bar.coversOffer }

    func willTransition(toVisible visible: Bool) -> Int {
        bar.willTransition(toVisible: visible)
    }

    func didFinish(transition: Int, finished: Bool) {
        bar.didFinish(transition: transition, finished: finished)
    }

    func resetToUnknown() {
        bar.resetToUnknown()
    }
}
#endif
