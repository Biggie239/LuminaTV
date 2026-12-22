#if os(iOS)
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
import IPTVPlayback
import IPTVPlayerSession
import IPTVSync
import SwiftUI

/// 11c-Live-Zweig von `PhonePlayerOverlay` (B-533⑤ Task 3) — ausgelagert aus
/// `PhonePlayerOverlay.swift` (Datei-Längen-Gate, Muster `TVPlayerPanels.swift`/
/// `PlayerZapBanner.swift` auf tvOS und `PhonePlayerTrackSheet.swift`, Task 2, auf iOS): LIVE-Pille,
/// Sender-Logo/-Name, EPG-Zeile und knopfloser Fortschritt mit Sendungszeiten. Reine Anzeige — kennt
/// weder Engine noch Auto-Hide-Timer, liest nur `PhonePlayerOverlay`s
/// eigene Felder (`zapController`, `liveLogoURLFallback`, `title`) UND dessen `@ScaledMetric`-/
/// statische Geometriewerte, die dafür NICHT mehr `private` sind (SE-0169 begrenzt `private`-
/// Zugriff auf die Deklarationsdatei) — genau wie `openPanel`/`isTrackSheetOpen` bei den
/// tvOS-/Task-2-Vorbildern.
extension PhonePlayerOverlay {
    /// LIVE-Abzeichen (roter Punkt + „LIVE“, deckend ohne Glas, Muster `PosterBadge`), gerendert von `topRow`
    /// (`PhonePlayerOverlay.swift`). Zustand nie nur über Farbe: der Punkt ist dekorativ, „LIVE“ als Text +
    /// Accessibility-Label tragen die Information redundant.
    var livePill: some View {
        PlayerHeaderBadge(showsLiveDot: true) {
            Text("LIVE")
        }
        .accessibilityLabel(Text("Livewiedergabe"))
        .designMeasured("player.badge")
    }

    /// Name des aktuell laufenden Kanals — bevorzugt aus dem Live-Kontext, sonst vom Start-Item
    /// (`title`, unverändert wie bei VOD).
    var liveChannelName: String {
        zapController?.currentChannel?.name ?? title
    }

    /// Logo-URL des laufenden Senders — Doku an `liveLogoURLFallback`. **Gibt es einen Zapp-Sender,
    /// gilt dessen Adresse, auch wenn er keine hat** (B-904 PR 3, Nebenbefund): Vorher fiel ein
    /// Sender ohne Logo über `??` auf das Logo des Start-Senders zurück und zeigte ein fremdes Logo.
    var liveLogoURLString: String? {
        if let channel = zapController?.currentChannel { return channel.logoURL }
        return liveLogoURLFallback
    }

    /// Logo-Schlüssel, nach derselben Regel gepaart wie die Adresse (B-904 PR 3).
    var liveEPGIcon: EPGIconKey? {
        if let channel = zapController?.currentChannel { return channel.epgIconKey }
        return liveEPGIconFallback
    }

    /// **Derselbe Schlüssel wie auf der Schreibseite** (B-707). Vorher las diese
    /// Stelle über die roh getrimmte Kennung — passend zum damaligen Ladeweg, aber beide gingen
    /// am Namens-Rückfall vorbei, und Sender ohne Kennung bekamen hier nie ein Programm.
    var liveNowNext: NowNext? {
        if let zapController { return zapController.currentNowNext }
        guard let liveLookup else { return nil }
        return liveEPGStore?.entry(for: liveLookup)
    }

    /// Sender-Logo (44 pt) + Name + EPG-Zeile (Handoff #11c) — ersetzt `badgeAndTitle` im
    /// Live-Zweig. Kombinierte VoiceOver-Zeile „<Sender>, jetzt <Sendung> bis <Zeit>"
    /// (Task-Vorgabe) statt der automatisch zusammengesetzten Kind-Texte.
    /// B-890: Nur mit Beschreibung der laufenden Sendung wird der Senderblock antippbar.
    var liveCanOpenProgrammeInfo: Bool {
        // B-891: Zeitversetzt zeigt der Block die eingefrorene Sendung und ist nicht antippbar.
        guard !isTimeShifted, onOpenProgrammeInfo != nil, let text = liveNowNext?.now?.desc else { return false }
        return !text.isEmpty
    }

    @ViewBuilder
    var liveSenderInfo: some View {
        if liveCanOpenProgrammeInfo, let onOpenProgrammeInfo {
            Button(action: onOpenProgrammeInfo) {
                liveSenderInfoContent
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Zeigt die Beschreibung der laufenden Sendung"))
            .liveEPGRefresh(zapController)
        } else {
            liveSenderInfoContent
                .liveEPGRefresh(zapController)
        }
    }

    /// **Senderzeile ohne eigene Idealbreite** (B-940): `ViewThatFits` misst die Idealbreite jeder Stufe. Die Senderzeile
    /// (einzeilig, kürzt mit „…“) meldete dabei ihre volle Textlänge, sodass bei großer Schrift keine Stufe passte und
    /// stets die letzte gewählt wurde — auch wenn die Pillen selbst passten. Ohne Idealbreite urteilen die Stufen, in
    /// denen sie gestapelt oder gekürzt stehen darf, nur noch über die Pillen.
    var truncatableSenderInfo: some View {
        liveSenderInfo
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            // Messnaht (B-940): der tatsächliche Platz der gekürzten Senderzeile.
            .designMeasured("player.senderInfo")
    }

    private var liveSenderInfoContent: some View {
        HStack(spacing: Spacing.s12) {
            liveChannelLogo
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Text(liveChannelName)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .lineLimit(1)
                if let archive, isTimeShifted {
                    Text(timeShiftedProgrammeLine(archive))
                        .font(TextRole.meta.font)
                        .foregroundStyle(PlayerChromePalette.textSecondary)
                        .lineLimit(1)
                } else if let now = liveNowNext?.now {
                    Text(liveEPGLineText(now: now, next: liveNowNext?.next))
                        .font(TextRole.meta.font)
                        .foregroundStyle(PlayerChromePalette.textSecondary)
                        .lineLimit(1)
                }
            }
            if liveCanOpenProgrammeInfo {
                // Zustand nie nur über Farbe/Geste: ein sichtbares Zeichen zeigt, dass der Block antippbar ist.
                Image(systemName: "info.circle")
                    .font(TextRole.meta.font)
                    .foregroundStyle(PlayerChromePalette.textSecondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(liveAccessibilityLabel))
    }

    /// B-913: Kachel aus `ChannelLogoView` statt `AsyncImage` samt eigener Initialen. Dunkel
    /// erzwungen, weil der Kopf auf dem Video-Scrim liegt. `.keyed()` verhindert, dass nach
    /// einem Zappen das Logo des vorigen Senders stehen bleibt.
    var liveChannelLogo: some View {
        ChannelLogoView(urlString: liveLogoURLString, name: liveChannelName, slot: liveLogoSlot, epgIcon: liveEPGIcon)
            .keyed()
            .environment(\.colorScheme, .dark)
    }

    /// „<Sendung> · <von>–<bis> · danach: <…>" (Handoff-Akzeptanz #11c, wörtlich) — anders als
    /// `PlayerZapBanner.epgLineText` OHNE führendes „Jetzt:" (Mock zeigt die Sendung direkt).
    func liveEPGLineText(now: ProgrammeInfo, next: ProgrammeInfo?) -> String {
        let range = "\(liveTimeFormatted(now.start))–\(liveTimeFormatted(now.stop))"
        var text = "\(now.title) · \(range)"
        if let next {
            text += " · " + String(localized: "danach: \(String(next.title))")
        }
        return text
    }

    func liveTimeFormatted(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// Kombinierte VoiceOver-Zeile (Task-Vorgabe, wörtlich): „<Sender>, jetzt <Sendung> bis <Zeit>".
    /// Ohne laufende Sendung bleibt nur der Sendername übrig (kein „jetzt … bis …"-Fragment ins
    /// Leere).
    var liveAccessibilityLabel: String {
        if let archive, isTimeShifted {
            let from = liveTimeFormatted(archive.programmeStart)
            let until = liveTimeFormatted(archive.programmeEnd)
            return String(localized: "\(String(liveChannelName)), zeitversetzt: \(String(archive.programmeTitle)), \(String(from)) bis \(String(until))")
        }
        guard let now = liveNowNext?.now else { return liveChannelName }
        return String(localized: "\(String(liveChannelName)), jetzt \(String(now.title)) bis \(String(liveTimeFormatted(now.stop)))")
    }

    /// Fortschritt (Balken 4, ohne Knopf) und Zeitlabels (Sendungsbeginn/-ende) erscheinen nur mit
    /// laufender Sendung (`nowNext.now`); ohne EPG entfallen sie sauber.
    @ViewBuilder
    var liveProgressSection: some View {
        if let now = liveNowNext?.now {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                liveProgressBar(programme: now)
                liveTimeRow(programme: now)
            }
        }
    }

    func liveProgressBar(programme: ProgrammeInfo) -> some View {
        PlayerProgressBar(progress: Double(liveProgressFraction(programme: programme)), height: chrome.trackHeight)
    }

    /// Balkenfüllung = (jetzt−start)/(stop−start), geklemmt 0…1 (Muster `PlayerZapBanner.fraction`).
    /// `Date()` statt eines durchgereichten Zeitstempels: `body` sitzt bereits in der
    /// sekündlichen `TimelineView` von `VLCPlayerControls` (dieselbe Schleife wie beim VOD-
    /// Scrubber) und wird dadurch ohnehin regelmäßig neu ausgewertet.
    func liveProgressFraction(programme: ProgrammeInfo) -> CGFloat {
        let total = programme.stop.timeIntervalSince(programme.start)
        guard total > 0 else { return 0 }
        let elapsed = Date().timeIntervalSince(programme.start)
        return CGFloat(min(max(elapsed / total, 0), 1))
    }

    /// Zeitlabels Sendungsbeginn (links, primär) / Sendungsende (rechts, sekundär) in Rolle „Klein“ mit
    /// Tabellenziffern — ohne Deckkraft.
    func liveTimeRow(programme: ProgrammeInfo) -> some View {
        HStack {
            Text(liveTimeFormatted(programme.start))
                .font(TextRole.small.font.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .accessibilityHidden(true)
            Spacer()
            Text(liveTimeFormatted(programme.stop))
                .font(TextRole.small.font.weight(.regular))
                .monospacedDigit()
                .foregroundStyle(PlayerChromePalette.textSecondary)
                .accessibilityHidden(true)
        }
        .lineLimit(1)
        .dynamicTypeSize(...Self.timeLabelMaxTypeSize)
    }

}

// MARK: - B-891 PR 4: „von vorn"

/// Pillen und Anzeige für „laufende Sendung von vorn" (Plan 2.6, Begriffe F5). Alles hängt an
/// `archive`: Ohne Angebot und ohne Archiv entsteht hier keine einzige Ansicht.
extension PhonePlayerOverlay {
    /// Zeitversetzt: Scrubber, Sprungknöpfe, neutrale Kopfpille, eingefrorener Senderblock.
    var isTimeShifted: Bool {
        isLive && archive?.mode == .timeShifted
    }

    /// Das Angebot gilt nur bis zum Sendungsende; danach blendet die Pille bis zum nächsten
    /// Auffrischen selbst aus (`Date()` — `body` läuft im Sekundentakt von `VLCPlayerControls`).
    private var showsArchiveOfferPill: Bool {
        isLive && onStartFromBeginning != nil && archive?.showsOffer(now: Date()) == true
    }

    /// „Von vorn" bzw. „Zurück zu Live" in der Pillenzeile — gleiche Optik wie „Sender".
    @ViewBuilder
    func archivePill(iconOnly: Bool) -> some View {
        if isTimeShifted, let onReturnToLive {
            playerPill(
                title: "Zurück zu Live", systemImage: "dot.radiowaves.left.and.right",
                accessibilityLabel: "Zurück zu Live", hint: "Wechselt zurück zur Live-Übertragung",
                iconOnly: iconOnly, action: onReturnToLive
            )
        } else if showsArchiveOfferPill, let onStartFromBeginning {
            playerPill(
                title: "Von vorn", systemImage: "backward.end.fill",
                accessibilityLabel: "Von vorn", hint: "Spielt die laufende Sendung ab ihrem Anfang",
                iconOnly: iconOnly, action: onStartFromBeginning
            )
        }
    }

    /// Kompakte Höhe mit „Von vorn": Die Pillen dürfen auf ihr Symbol schrumpfen (Nutzerentscheid).
    var usesSymbolPills: Bool {
        verticalSizeClass == .compact && (isTimeShifted || showsArchiveOfferPill)
    }

    /// Eine Pille der Pillenzeile: Glas-Kapsel, Höhe 44, Innenabstand 16, Symbol zu Text 8 (`PlayerChromeMetrics`).
    /// `iconOnly`: nur das Symbol, mindestens 44 × 44 pt; der Text bleibt VoiceOver-Label, und die Großanzeige
    /// (langes Drücken) zeigt ihn.
    func playerPill(
        title: LocalizedStringKey, systemImage: String, accessibilityLabel: LocalizedStringKey,
        hint: LocalizedStringKey? = nil, iconOnly: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: chrome.pillSymbolSpacing) {
                Image(systemName: systemImage)
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(PlayerChromePalette.glyph)
                    .accessibilityHidden(true)
                if !iconOnly {
                    Text(title)
                        .font(TextRole.meta.font.weight(.semibold))
                        .foregroundStyle(PlayerChromePalette.textPrimary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, iconOnly ? Spacing.s8 : chrome.pillHorizontalPadding)
            .frame(minWidth: chrome.controls.minTarget.width, minHeight: chrome.pillHeight)
        }
        .buttonStyle(.iptvGlass)
        .iptvGlass(.clear, interactive: true)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityHint(hint.map { Text($0) } ?? Text(verbatim: ""))
        .accessibilityShowsLargeContentViewer {
            Label(title, systemImage: systemImage)
        }
        // Messnaht (nur Debug): der VoiceOver-Name der Pille, auch im Symbolzustand, als Teil der Messmarke — innerhalb von
        // `ViewThatFits` kommen Rahmen an, gemeldete Texte (`designReportedText`) nicht (gemessen R9-2). Ganz unter
        // `#if DEBUG`: In Release entsteht weder die Zeichenkette noch eine Reflexion.
        #if DEBUG
        .designMeasured("player.pillName.\(systemImage)=\(accessibilityLabel.designDebugKey ?? "")")
        #endif
    }

    /// Kopfabzeichen im zeitversetzten Zustand: Optik des LIVE-Abzeichens, aber neutral — kein roter Punkt,
    /// der Text allein trägt den Zustand (nie nur über Farbe).
    var timeShiftPill: some View {
        PlayerHeaderBadge(showsLiveDot: false) {
            Text("Zeitversetzt")
        }
        .accessibilityLabel(Text("Zeitversetzte Wiedergabe"))
        .designMeasured("player.badge")
    }

    /// „<Sendung> · <von>–<bis>" der eingefrorenen Sendung (ohne „danach": Die läuft live weiter).
    func timeShiftedProgrammeLine(_ archive: ArchiveControlsState) -> String {
        let range = "\(liveTimeFormatted(archive.programmeStart))–\(liveTimeFormatted(archive.programmeEnd))"
        return archive.programmeTitle.isEmpty ? range : "\(archive.programmeTitle) · \(range)"
    }

    /// VoiceOver-Wert des Scrubbers in Sendungszeit, z. B. „12 Minuten, 3 Sekunden von 1 Stunde".
    /// `nil` außerhalb des Archivs: Filme und Serien behalten den Systemwert.
    func archiveScrubberValue(position: TimeInterval, duration: TimeInterval) -> Text? {
        guard isTimeShifted else { return nil }
        // Gemeinsam mit dem Apple TV (`VLCPlayerControls.swift`).
        return Text(verbatim: ArchiveControlsState.spokenPlace(position: position, duration: duration))
    }
}

/// Abzeichen der Kopfzeile (LIVE, „Zeitversetzt“): deckende Fläche ohne Glas, Radius „klein“, Maße und Farben wie die
/// Kartenabzeichen (`PosterBadge`, R2). Die Schrift ist bis `accessibility1` skaliert; die Großanzeige (langes Drücken)
/// zeigt das Wort darüber hinaus groß.
struct PlayerHeaderBadge<Label: View>: View {
    let showsLiveDot: Bool
    @ViewBuilder let label: () -> Label

    var body: some View {
        HStack(spacing: Spacing.s4) {
            if showsLiveDot {
                Circle()
                    .fill(DesignTokens.liveRed)
                    .frame(width: Spacing.s8, height: Spacing.s8)
            }
            label()
                .font(TextRole.small.font.weight(.bold))
                .tracking(TextRole.smallTracking)
                .foregroundStyle(DesignTokens.primaryText(for: .dark))
                .lineLimit(1)
                .fixedSize()
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, CardMetrics.badgePadding.horizontal)
        .padding(.vertical, CardMetrics.badgePadding.vertical)
        .background(DesignTokens.background(for: .dark), in: .rect(cornerRadius: Radius.current.small, style: .continuous))
        .accessibilityShowsLargeContentViewer()
    }
}

#if DEBUG
extension LocalizedStringKey {
    /// Der Schlüssel als Text — nur für die Messnaht der Pillen; die Definition gibt es nur in Debug-Builds.
    var designDebugKey: String? {
        Mirror(reflecting: self).children.first { $0.label == "key" }?.value as? String
    }
}
#endif

extension View {
    /// Setzt den VoiceOver-Wert nur, wenn einer da ist — sonst bleibt der Systemwert des Sliders.
    @ViewBuilder
    func optionalAccessibilityValue(_ value: Text?) -> some View {
        if let value {
            accessibilityValue(value)
        } else {
            self
        }
    }
}

/// Live-EPG regelmäßig auffrischen, solange der Overlay sichtbar ist — der
/// persistente iPhone-Overlay hat keinen Zeilen-Tick wie die Kanal-Liste, sonst bliebe die
/// EPG-Zeile beim Sendungswechsel auf der alten Sendung. `loadIfNeeded` lädt nur bei Ablauf.
/// Als eigener Baustein, damit beide Zweige von `liveSenderInfo` (Knopf oder reine Anzeige)
/// dieselbe Schleife tragen.
private extension View {
    func liveEPGRefresh(_ zapController: PlayerZapController?) -> some View {
        task {
            guard let zapController else { return }
            while !Task.isCancelled {
                await zapController.refreshCurrentEPGIfNeeded()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}
#if DEBUG
// MARK: - Vorschau „von vorn" (B-891 PR 4, nur DEBUG)

/// Vorschau-Zustand ohne Sitzung und ohne Netz: das Overlay mit erfundenen Werten über einer
/// warmen Bildattrappe. Kein Produktionsschalter — nur für Sichtprüfung und gehostete Tests.
extension PhonePlayerOverlay {
    /// Sendung „Tagesschau extra", 45 min, seit 25 min auf Sendung.
    static func archivePreview(
        mode: ArchiveControlsState.Mode?, scrub: Binding<TimeInterval>, now: Date = Date()
    ) -> PhonePlayerOverlay {
        let start = now.addingTimeInterval(-25 * 60)
        let archive = mode.map {
            ArchiveControlsState(
                mode: $0, programmeTitle: "Tagesschau extra",
                programmeStart: start, programmeEnd: start.addingTimeInterval(45 * 60)
            )
        }
        return PhonePlayerOverlay(
            title: "Das Erste HD", categoryLabel: nil, isLive: true,
            time: mode == .timeShifted ? PlaybackTime(position: scrub.wrappedValue, duration: 45 * 60) : nil,
            playbackState: .playing, gravity: .fit,
            isTrackSheetOpen: false, isChannelListOpen: false, isProgrammeInfoOpen: false,
            onOpenProgrammeInfo: nil, zapController: nil, liveEPGStore: nil, liveLookup: nil,
            liveLogoURLFallback: nil, liveEPGIconFallback: nil, posterURL: nil,
            onDismiss: {}, onTogglePlayback: {}, onSkipBackward: {}, onSkipForward: {}, onGravityCycle: {},
            scrubBinding: scrub, onScrubEditingChanged: { _ in }, onScrubBeganAt: { _ in },
            onScrubMovedTo: { _ in }, onScrubDragEnded: {},
            onOpenTrackSheet: {}, onOpenChannelList: {},
            archive: archive, onStartFromBeginning: {}, onReturnToLive: {}
        )
    }
}

struct PhonePlayerArchivePreview: View {
    let mode: ArchiveControlsState.Mode?
    @State private var scrub: TimeInterval = 754

    var body: some View {
        ZStack {
            LinearGradient(colors: [.white, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
            PhonePlayerOverlay.archivePreview(mode: mode, scrub: $scrub)
        }
    }
}

#Preview("Live mit Angebot", traits: .landscapeLeft) {
    PhonePlayerArchivePreview(mode: .offered)
}

#Preview("Zeitversetzt quer", traits: .landscapeLeft) {
    PhonePlayerArchivePreview(mode: .timeShifted)
}

#Preview("Zeitversetzt hoch") {
    PhonePlayerArchivePreview(mode: .timeShifted)
}

#Preview("Zeitversetzt dunkel", traits: .landscapeLeft) {
    PhonePlayerArchivePreview(mode: .timeShifted)
        .preferredColorScheme(.dark)
}

#Preview("Zeitversetzt AX-Schrift", traits: .landscapeLeft) {
    PhonePlayerArchivePreview(mode: .timeShifted)
        .dynamicTypeSize(.accessibility3)
}

#Preview("Live mit Angebot AX-Schrift hoch") {
    PhonePlayerArchivePreview(mode: .offered)
        .dynamicTypeSize(.accessibility3)
}

#Preview("Fehler von vorn") {
    ZStack {
        Color.black.ignoresSafeArea()
        PlayerPlaybackErrorView(
            message: PlayerFailure.archiveUnavailable.localizedMessage,
            onRetry: {}, onDismiss: {}, onReturnToLive: {}
        )
    }
}
#endif
#endif
