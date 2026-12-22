#if os(iOS)
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
import IPTVPresentation
import SwiftUI

/// **Beschreibung der laufenden Sendung im Live-Player** (B-890, iPhone/iPad).
///
/// Dritter Blattzustand neben `PhonePlayerTrackSheet` und `PhoneChannelListSheet`: derselbe rechts
/// angedockte Glass-Streifen (340 pt, volle Höhe) über dem weiterlaufenden Video. Gezeigt werden
/// Sender, Titel, Zeit, die Beschreibung (scrollbar, in Leseblöcken) und „Danach: Titel".
///
/// Reine Anzeige + Schließen-Closure (Muster `PhonePlayerTrackSheet`): Öffnen, Schließen und das
/// Pausieren des Ausblendens bleiben Host-Zustand in `VLCPlayerControls`. Das Blatt liegt
/// **außerhalb** des Sekundentakts der Bedienung (B-732) — es braucht keine Uhr, die Sendung kommt
/// beobachtbar über den Live-EPG-Pfad und folgt so einem Sendungs- oder Senderwechsel.
struct PhoneProgrammeInfoSheet: View {
    let channelName: String
    let logoURL: String?
    /// B-904: Logo-Schlüssel, gepaart mit `logoURL` (derselbe Sender). Ohne Vorgabe.
    let epgIcon: EPGIconKey?
    let programme: ProgrammeInfo
    let next: ProgrammeInfo?
    let onClose: () -> Void

    /// Gleiche Breite wie die übrigen Blätter (Handoff #11b) — der untere Block rückt um sie ein.
    static let width: CGFloat = PhonePlayerTrackSheet.width

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            content
                .frame(width: Self.width)
                .frame(maxHeight: .infinity)
                .designMeasured("player.sheet")
                .background(PlayerSheetBackdrop())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s12) {
                    Text(verbatim: programme.title)
                        .font(TextRole.rowTitle.font)
                        .foregroundStyle(PlayerChromePalette.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    // Neutral statt Amber (Amber nur an Häkchen, Spulleiste und Fokus); Zeiten in Tabellenziffern.
                    Text(verbatim: timeLine)
                        .font(TextRole.description.font)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(PlayerChromePalette.textSecondary)
                    descriptionView
                        .padding(.top, Spacing.s4)
                    if let next {
                        Text("Danach: \(String(next.title))")
                            .font(TextRole.meta.font)
                            .foregroundStyle(PlayerChromePalette.textSecondary)
                            .padding(.top, Spacing.s8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.top, PlayerChromeMetrics.sheetTopInset)
        .padding(.horizontal, PlayerChromeMetrics.sheetEdge)
        .padding(.bottom, PlayerChromeMetrics.sheetEdge)
    }

    private var header: some View {
        HStack(spacing: Spacing.s12) {
            logo
            Text(verbatim: channelName)
                .font(TextRole.meta.font)
                .fontWeight(.semibold)
                .foregroundStyle(PlayerChromePalette.textSecondary)
                // Bei Bedienungshilfe-Schrift braucht ein Sendername mehr als zwei Zeilen, bevor er kürzt.
                .lineLimit(3)
            Spacer(minLength: Spacing.s12)
            PlayerSheetCloseButton(action: onClose)
        }
    }

    /// Logofeld Rolle Klein (48 × 32) aus `ChannelLogoView` — zeigt ohne Logo-Adresse die Initialen.
    /// Dunkel erzwungen, weil das Blatt über dem Video immer dunkel ist.
    private var logo: some View {
        ChannelLogoView(
            urlString: logoURL, name: channelName,
            slot: LogoFieldMetrics.slot(role: .small, class: .small), epgIcon: epgIcon
        )
        .keyed()
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var descriptionView: some View {
        if let text = programme.desc, !text.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.s12) {
                ForEach(Array(ProgrammeDescriptionBlocks.split(text).enumerated()), id: \.offset) { _, block in
                    Text(verbatim: block)
                        .font(TextRole.description.font)
                        .foregroundStyle(PlayerChromePalette.textPrimary)
                }
            }
        } else {
            // Die Sendung wechselte, und die neue hat keine Beschreibung: ruhige Leerzeile.
            Text("Keine Beschreibung vorhanden")
                .font(TextRole.description.font)
                .foregroundStyle(PlayerChromePalette.textSecondary)
        }
    }

    private var timeLine: String {
        let start = programme.start.formatted(date: .omitted, time: .shortened)
        let stop = programme.stop.formatted(date: .omitted, time: .shortened)
        return "\(start)–\(stop)"
    }
}
#endif
