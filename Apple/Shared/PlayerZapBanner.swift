#if os(tvOS)
import IPTVDesignSystem
import IPTVPlayerSession
import IPTVEPG
import IPTVModels
import IPTVPlayback
import IPTVSync
import SwiftUI

/// Live-Senderinformation für tvOS: Logo, Sendername, EPG-Zeile und Amber-Fortschritt. Reine
/// Anzeige aus bereits aufgelösten Werten (Muster `ChannelDetailTarget`, B-432) — löst selbst
/// nichts nach und kennt `PlayerZapController` NICHT direkt; der Aufrufer reicht die Werte als
/// Primitive durch.
///
/// **Sichtbarkeit/Lifecycle:** Der Aufrufer rendert diese Information ausschließlich mit den
/// sichtbaren Player-Controls. Sie gehört damit zu derselben Bühne wie Audio-, Untertitel- und
/// Bildformat-Steuerung, ohne selbst Interaktionen oder Fokusziele anzulegen.
///
/// **Banner ist REINE Anzeige, NIE fokussierbar:** kein `.focusable()`, `allowsHitTesting(false)`
/// beim Aufrufer — nimmt nie an Fokus-/Hit-Testing teil. Ein einziges kombiniertes Accessibility-
/// Element „<Sender>, Sendung <…>, <n> von <N>" statt vieler Einzel-Elemente (Handoff-Vorgabe).
///
/// **Leerzustände layout-fest:** ohne Logo-URL erscheint eine Initialen-Fläche in derselben
/// Größe (kein Layout-Sprung); ohne EPG-Daten entfällt nur die EPG-Zeile+Fortschrittsbalken, Logo/
/// Name/Position/Nachbarn bleiben unverändert an ihrem Platz.
struct PlayerZapBanner: View {
    let channelName: String
    let logoURL: String?
    /// B-904 PR 3: Logo-Schlüssel des angezeigten Senders, bewusst ohne Vorgabe.
    let epgIcon: EPGIconKey?
    let position: (index: Int, total: Int)
    let previousChannelName: String?
    let nextChannelName: String?
    /// `nil` ohne (noch) geladene EPG-Daten (`PlayerZapController.loadEPGForCurrentChannel()` ist
    /// on-demand je Zap-Ziel, Regel 7) — die EPG-Zeile blendet dann einfach aus.
    let nowNext: NowNext?
    /// Bei sichtbaren Player-Controls wird der Sender-/EPG-Inhalt Teil derselben unteren Bühne
    /// statt als zweite, darübergelegte Glass-Karte gerendert. Wenn nur gezappt wird, bleibt die
    /// kompakte Karte bewusst eigenständig, damit sie auf dem laufenden Video lesbar bleibt.
    let isEmbeddedInControls: Bool
    /// Zappen ist in V1 zurückgestellt. Im eingebetteten Controls-Zustand bleiben deshalb
    /// Senderposition und Nachbar-Andeutungen ausgeblendet.
    let showsNavigationHints: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    /// Höhe des Logofelds Rolle Banner (Apple TV, 144 × 96) — Mindesthöhe der Kopfzeilen.
    private static let logoSize: CGFloat = LogoFieldMetrics.field(role: .banner, class: .tv).height
    /// Maße aus der reinen Rechnung (R9-4): Rand 80, Abstand der Live-Zeile und der Karte, Spur 8.
    private static let metrics = TVPlayerOverlay.metrics

    var body: some View {
        // Sekundentakt fürs Fortschrittsbalken/EPG-Zeile; der Inhalt bleibt während sichtbarer
        // Controls aktuell statt einen einmaligen Schnappschuss zu zeigen.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if isEmbeddedInControls {
                // Die Live-Zeile steht dort, wo bei Film und Serie die Spulleiste steht (`liveRowBottomInset`), auf der
                // Randlinie der Bedienung (80) — in der Fläche ohne sicheren Bereich, wie die Bedienung selbst.
                bannerContent(now: context.date)
                    .frame(maxWidth: .infinity, minHeight: Self.metrics.liveRowHeight, alignment: .leading)
                    .padding(.horizontal, Self.metrics.margin)
                    .padding(.bottom, Self.metrics.liveRowBottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea()
            } else {
                // Die kompakte Karte bleibt eigenständig (nur Zappen, keine Bedienung): Glas mit Radius „Fläche“.
                let insets = Self.metrics.zapCardInsets
                bannerContent(now: context.date)
                    .padding(.horizontal, insets.horizontal)
                    .padding(.vertical, insets.vertical)
                    .frame(maxWidth: .infinity, minHeight: Self.logoSize + 2 * insets.vertical, alignment: .leading)
                    // Unter dem Glas liegt die Textdeckung der Palette (70 %, mit „Kontrast erhöhen“ 90 %): Über einem rein weißen
                    // Bild blieb das Glas mittelgrau und der Sekundärtext unter 3:1 (gemessen 2,47:1, R9-4).
                    .background(
                        PlayerChromePalette.ground.opacity(
                            colorSchemeContrast == .increased
                                ? PlayerChromePalette.increasedContrastTextCoverage : PlayerChromePalette.textCoverage
                        ),
                        in: .rect(cornerRadius: Radius.current.surface)
                    )
                    .iptvGlass(.regular, in: .rect(cornerRadius: Radius.current.surface))
                    .padding(.horizontal, Self.metrics.margin)
                    .padding(.bottom, Self.metrics.zapCardBottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityLabel))
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: nowNext?.now?.start
        )
    }

    private var accessibilityLabel: String {
        var parts = [channelName]
        if let nowTitle = nowNext?.now?.title {
            parts.append(String(localized: "Sendung \(String(nowTitle))"))
        }
        if showsNavigationHints {
            parts.append(String(localized: "\(position.index.formatted()) von \(position.total.formatted())"))
        }
        return parts.joined(separator: ", ")
    }

    private func bannerContent(now: Date) -> some View {
        HStack(alignment: .center, spacing: Spacing.s24) {
            logoView
            infoColumn(now: now)
            Spacer(minLength: Spacing.s24)
            if showsNavigationHints {
                neighborHints
            }
        }
    }

    /// Logofeld Rolle Banner (144 × 96) aus `ChannelLogoView` (Ladeweg, Kachelton, Initialen). Dunkel
    /// erzwungen, weil das Banner über dem Video liegt; `.keyed()` hält nach dem Zappen das
    /// Logo des vorigen Senders heraus.
    private var logoView: some View {
        ChannelLogoView(
            urlString: logoURL, name: channelName,
            slot: LogoFieldMetrics.slot(role: .banner, class: .tv), epgIcon: epgIcon
        )
        .keyed()
        .environment(\.colorScheme, .dark)
    }

    /// Sendername in der Rolle „Reihentitel“, Programmzeile Text 29, Nachbarn und Position Meta (R9-4). Farben nur in den
    /// Rollen „primär“ und „sekundär“ des dunklen Modus, nie über Deckkraft gedimmt.
    private func infoColumn(now: Date) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s16) {
                Text(channelName)
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .lineLimit(1)
                if showsNavigationHints {
                    Text("\(position.index.formatted()) von \(position.total.formatted())")
                        .font(TextRole.meta.font)
                        .foregroundStyle(PlayerChromePalette.textSecondary)
                }
            }
            if let nowProgramme = nowNext?.now {
                epgSection(nowProgramme: nowProgramme, next: nowNext?.next, now: now)
            }
        }
    }

    @ViewBuilder
    private func epgSection(nowProgramme: ProgrammeInfo, next: ProgrammeInfo?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text(epgLineText(nowProgramme: nowProgramme, next: next))
                .font(TextRole.body.font)
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .lineLimit(1)
            // Flacher Balken (Spur 8, flaches Amber) aus dem Paket — wie Zeilenbalken und Spulleiste.
            PlayerProgressBar(progress: fraction(nowProgramme: nowProgramme, now: now), height: Self.metrics.trackHeight)
        }
    }

    private func epgLineText(nowProgramme: ProgrammeInfo, next: ProgrammeInfo?) -> String {
        let range = "\(timeFormatted(nowProgramme.start))–\(timeFormatted(nowProgramme.stop))"
        var text = String(localized: "Jetzt: \(String(nowProgramme.title)) · \(String(range))")
        if let next {
            text += " · " + String(localized: "danach: \(String(next.title))")
        }
        return text
    }

    private func timeFormatted(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func fraction(nowProgramme: ProgrammeInfo, now: Date) -> Double {
        let total = nowProgramme.stop.timeIntervalSince(nowProgramme.start)
        guard total > 0 else { return 0 }
        let elapsed = now.timeIntervalSince(nowProgramme.start)
        return min(max(elapsed / total, 0), 1)
    }

    @ViewBuilder
    private var neighborHints: some View {
        VStack(alignment: .trailing, spacing: Spacing.s8) {
            if let previousChannelName {
                Text("‹ \(String(previousChannelName))")
                    .lineLimit(1)
            }
            if let nextChannelName {
                Text("\(String(nextChannelName)) ›")
                    .lineLimit(1)
            }
        }
        .font(TextRole.meta.font)
        .foregroundStyle(PlayerChromePalette.textSecondary)
        .frame(minWidth: Spacing.s80, alignment: .trailing)
    }
}

// MARK: - Live-Info-Anbindung

/// Ausgelagert aus `TVPlayerPanels.swift`, damit dessen Fokus-/Panel-Logik unter dem
/// Projektlimit für Dateilänge bleibt. Zappen ist in V1 bewusst entfernt; die Anzeige bleibt
/// dennoch Teil der sichtbaren Controls, damit Kanalname und laufende Sendung erhalten bleiben.
extension VLCPlayerControls {
    @ViewBuilder
    var liveInfoBanner: some View {
        // B-891 PR 5: Zeitversetzt steht dort die Zeitleiste; die eingefrorene Sendung nennt die
        // Kopfzeile (`TVPlayerOverlay.headerSubtitle`). Die Live-Zeile mit ihrem Fortschritt
        // beschriebe eine andere Stelle als die, die gerade läuft.
        if item.kind == .live, timeShiftedArchive == nil,
           let zapController,
           let channel = zapController.currentChannel,
           let position = zapController.position {
            PlayerZapBanner(
                channelName: channel.name,
                logoURL: channel.logoURL,
                epgIcon: channel.epgIconKey,
                position: position,
                previousChannelName: zapController.previousChannel?.name,
                nextChannelName: zapController.nextChannel?.name,
                nowNext: zapController.currentNowNext,
                isEmbeddedInControls: true,
                showsNavigationHints: false
            )
            .allowsHitTesting(false)
        }
    }

}

// MARK: - Kopfzeile (aus `TVPlayerOverlay.swift` verschoben, Task 6, Datei-Längen-Gate)

/// Nicht mehr `private extension` (SE-0169, Muster `TVPlayerPanels.swift`/`VLCPlayerControls`):
/// diese Datei ist NICHT die Deklarationsdatei von `TVPlayerOverlay` — `headerRow` (aus `body`
/// aufgerufen) und die Maße (`Self.metrics`) brauchen deshalb
/// mindestens `internal`-Sichtbarkeit (dort entsprechend freigegeben).
extension TVPlayerOverlay {
    var headerRow: some View {
        HStack(alignment: .center, spacing: PlayerChromeMetrics.tvHeaderSpacing) {
            pauseStatusChip
            posterView
            titleAndCategory
            Spacer(minLength: Spacing.s24)
            topRightPill
        }
    }

    /// Status-Glyph, KEIN Button — die Bedienung läuft über den Scrubber (s. Typ-Doku). Zeigt den
    /// AKTUELLEN Zustand, nicht die nächste Aktion (Handoff-Mock „pausiert" zeigt die Pause-
    /// Balken) — deshalb aus der Accessibility-Reihenfolge genommen (Redundanz zum Scrubber-Wert).
    /// B-603: Beim Laden und Puffern zeigt der Chip eine Ladeanzeige. Vorher stand dort das
    /// Pause-Symbol, was einen ladenden Stream wie einen selbst pausierten aussehen ließ. Nur in
    /// diesem Fall bekommt der Chip eine VoiceOver-Ansage — er ist die einzige Stelle, die den
    /// Ladezustand meldet; in den übrigen Fällen bleibt er wie bisher stumm (der Scrubber sagt
    /// dasselbe). Die Fokusstruktur ist unberührt: Der Chip war und bleibt kein Fokusziel.
    var pauseStatusChip: some View {
        let display = PlaybackControlDisplayState(playbackState)
        return Group {
            if display == .loading {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
            } else {
                Image(systemName: display == .playing ? "play.fill" : "pause.fill")
                    .font(TextRole.meta.font.weight(.semibold))
            }
        }
        .foregroundStyle(PlayerChromePalette.glyph)
        // R9-4: Statussymbol 56 im Glas-Rechteck mit Radius „mittel“ (16).
        .frame(width: PlayerChromeMetrics.tvStatusBoxSize, height: PlayerChromeMetrics.tvStatusBoxSize)
        .iptvGlass(.clear, in: .rect(cornerRadius: Radius.current.medium), interactive: false)
        .accessibilityHidden(display != .loading)
        .accessibilityLabel(Text("Wird geladen…"))
    }

    /// Bei Live (B-913): Querkachel 116 × 80 aus `ChannelLogoView` statt des beschnittenen
    /// Hochformat-Plakats — dunkel erzwungen (Kopf über dem Video), `.keyed()` gegen ein
    /// stehen gebliebenes Logo des vorigen Senders; ohne Adresse erscheinen Initialen.
    ///
    /// Sonst (Film/Serie, unverändert): Design-Entscheid (`PlayerOverlayContext`-Doku): ohne URL
    /// blendet der Poster-Slot komplett aus, kein Platzhalter-Bild. Ein vorhandener, aber (noch)
    /// nicht geladener/fehlgeschlagener Ladevorgang zeigt einen neutralen Verlauf (Muster
    /// `DetailComponents`/`TVMovieDetailLayout`).
    @ViewBuilder
    var posterView: some View {
        if isLive {
            ChannelLogoView(
                urlString: context?.posterURL, name: title,
                slot: LogoFieldMetrics.slot(role: .playerHeader, class: .tv), epgIcon: liveEPGIcon
            )
            .keyed()
            .environment(\.colorScheme, .dark)
        } else if let posterURLString = context?.posterURL, let url = URL(string: posterURLString) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().aspectRatio(contentMode: .fill)
                } else {
                    posterPlaceholder
                }
            }
            .frame(width: PlayerChromeMetrics.tvPosterSize.width, height: PlayerChromeMetrics.tvPosterSize.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.current.card, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 10, y: 6)
            .accessibilityHidden(true)
        }
    }

    var posterPlaceholder: some View {
        LinearGradient(
            colors: [.black, DesignTokens.elevatedBackground(for: .dark)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var titleAndCategory: some View {
        VStack(alignment: .leading, spacing: PlayerChromeMetrics.tvHeaderTitleSpacing) {
            Text(title)
                .font(TextRole.rowTitle.font)
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .lineLimit(1)
            if let categoryLabel = headerSubtitle, !categoryLabel.isEmpty {
                Text(categoryLabel)
                    .font(TextRole.meta.font)
                    .foregroundStyle(PlayerChromePalette.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    /// B-533④ Task 6: LIVE-Pille bei Live statt „Endet um" — `isLive` kommt vom Aufrufer
    /// (`VLCPlayerControls.tvOSOverlay(time:)`, `item.kind == .live`) statt aus `time == nil`
    /// abgeleitet zu werden, damit ein VOD-Start mit noch fehlender `playbackTime` (kurzes
    /// Zeitfenster vor dem ersten Tick) nicht versehentlich die LIVE-Pille zeigt.
    @ViewBuilder
    var topRightPill: some View {
        if isTimeShifted {
            timeShiftPill
        } else if isLive {
            livePill
        } else {
            endsAtPill
        }
    }

    /// Roter Punkt + „LIVE“ (Handoff-Vorgabe, Muster `ContentPosterCard.liveBadge`). **Abzeichen, deckend ohne Glas**
    /// (R9-4, A2): Meta 25, Fläche des dunklen Modus, Radius „klein“.
    var livePill: some View {
        TVPlayerHeaderBadge(showsLiveDot: true) { Text("LIVE") }
            .accessibilityLabel(Text("Livewiedergabe"))
    }

    /// B-891 PR 5: Kopfpille im zeitversetzten Zustand — Optik der LIVE-Pille, aber neutral: kein
    /// roter Punkt, der Text allein trägt den Zustand (nie nur über Farbe).
    var timeShiftPill: some View {
        TVPlayerHeaderBadge(showsLiveDot: false) { Text("Zeitversetzt") }
            .accessibilityLabel(Text("Zeitversetzte Wiedergabe"))
    }

    /// Zweite Kopfzeile: Kategorie wie bisher; zeitversetzt die eingefrorene Sendung
    /// („<Sendung> · <von>–<bis>", wie der Senderblock auf dem iPhone).
    var headerSubtitle: String? {
        guard isTimeShifted, let archive else { return context?.categoryLabel }
        let from = archive.programmeStart.formatted(date: .omitted, time: .shortened)
        let until = archive.programmeEnd.formatted(date: .omitted, time: .shortened)
        let range = "\(from)–\(until)"
        return archive.programmeTitle.isEmpty ? range : "\(archive.programmeTitle) · \(range)"
    }

    /// Reine Rechnung über `PlaybackOverlayClock.endDate` (Task 1) — nur mit bekannter Dauer,
    /// blendet sonst komplett aus (Handoff-Vorgabe).
    @ViewBuilder
    var endsAtPill: some View {
        if let time,
           let endDate = PlaybackOverlayClock.endDate(now: .now, position: time.position, duration: time.duration) {
            let formatted = endDate.formatted(date: .omitted, time: .shortened)
            TVPlayerHeaderBadge(showsLiveDot: false) { Text("Endet um \(String(formatted))") }
                .accessibilityLabel(Text("Endet um \(String(formatted)) Uhr"))
        }
    }
}

/// Abzeichen der Kopfzeile auf dem Apple TV (LIVE, „Zeitversetzt“, „Endet um“): deckende Fläche ohne Glas (A2), Radius
/// „klein“, Maße und Farben wie die Kartenabzeichen (`CardMetrics.badgePadding`), Schrift „Meta“ halbfett, Text primär.
private struct TVPlayerHeaderBadge<Label: View>: View {
    let showsLiveDot: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: Spacing.s8) {
            if showsLiveDot {
                Circle()
                    .fill(DesignTokens.liveRed)
                    .frame(width: Spacing.s12, height: Spacing.s12)
            }
            label()
                .font(TextRole.meta.font.weight(.semibold))
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, CardMetrics.badgePadding.horizontal)
        .padding(.vertical, CardMetrics.badgePadding.vertical)
        .background(DesignTokens.background(for: .dark), in: .rect(cornerRadius: Radius.current.small, style: .continuous))
        // Ein VoiceOver-Element je Abzeichen (der Aufrufer setzt den Namen, z. B. „Livewiedergabe“).
        .accessibilityElement(children: .combine)
    }
}

#endif
