#if os(iOS)
import IPTVDesignSystem
import IPTVPlayback
import SwiftUI

// Ausgelagert aus `PhonePlayerOverlay.swift` (Datei-Längen-Gate, Muster
// `PhonePlayerOverlay+CenterCluster.swift`): die Titelzeile des unteren Blocks — Plakat,
// Kategorie-Badge und Titel. Reine Verschiebung; nur die Breiten-Bedingung am Plakat ist neu
// (s. `titlePoster`).

extension PhonePlayerOverlay {
    /// Titelzeile für Film und Serie: Titel links, Pille „Wiedergabe" rechts.
    ///
    /// B-901: Die Pille kürzt ihre Beschriftung nie (B-879). Bei Bedienungshilfe-Schrift im
    /// Hochformat war sie so breit, dass für den Titel nichts blieb — er schrumpfte auf null.
    /// Bekommt der Titel nicht mindestens `minimumTitleWidth`, zeigt die Pille nur ihr Symbol
    /// (Nutzerentscheid 2026-11-18, Muster der Symbol-Pillen aus B-891); der Text bleibt
    /// VoiceOver-Label und Großanzeige. Die feste Ideal-Breite misst den Titel für `ViewThatFits`
    /// unabhängig von seiner Länge — ein langer Titel bei Standardschrift wird wie bisher gekürzt
    /// und schaltet die Pille nicht um.
    var vodTitleRow: some View {
        ViewThatFits(in: .horizontal) {
            vodTitleRow(iconOnly: false)
            vodTitleRow(iconOnly: true)
        }
    }

    private func vodTitleRow(iconOnly: Bool) -> some View {
        HStack(alignment: .bottom, spacing: Spacing.s12) {
            badgeAndTitle
                .frame(minWidth: minimumTitleWidth, idealWidth: minimumTitleWidth, alignment: .leading)
                // Sonst teilt sich der Titel den Rest mit dem Abstandhalter und kürzt zu früh.
                .layoutPriority(1)
                // Messnaht: die tatsächliche Titelspalte nach dem Rahmen (Mindestbreite, B-901).
                .designMeasured("player.titleColumn")
            Spacer(minLength: Spacing.s12)
            pillRow(axis: .horizontal, iconOnly: iconOnly)
        }
    }

    // Aus `PhonePlayerOverlay.swift` hierher verschoben (B-901), weil die Titelzeile sie braucht
    // und `private` nur je Datei gilt (SE-0169).
    /// Sender- und Einstellungen-Pille. Kein toter Doppel-Trigger unter dem offenen Track-Sheet.
    /// Feste Breite: Die Pillen kürzen nie ihre Beschriftung (B-879).
    var pillRow: some View { pillRow(axis: .horizontal) }

    @ViewBuilder
    func pillRow(axis: Axis, includesArchive: Bool = true, iconOnly: Bool = false) -> some View {
        if !isAnySheetOpenForTransport {
            let layout = axis == .horizontal
                ? AnyLayout(HStackLayout(spacing: chrome.pillGap))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: chrome.pillGap))
            // Pillen einer Reihe teilen sich einen Glas-Container (Plan R9 §8).
            GlassEffectContainer(spacing: chrome.pillGap) {
                layout {
                    // B-891: „Von vorn" bzw. „Zurück zu Live" führt die Reihe an.
                    if includesArchive { archivePill(iconOnly: iconOnly) }
                    if onOpenChannelList != nil {
                        channelListPill(iconOnly: iconOnly)
                    }
                    if onOpenTrackSheet != nil {
                        trackSheetPill(iconOnly: iconOnly)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .designMeasured("player.pills")
            // Messnaht: gewählte Stufe (Anordnung, Symbol oder Text, mit oder ohne Archiv-Pille) im Namen der Marke.
            // Ganz unter `#if DEBUG`: In Release entsteht die Zeichenkette nicht.
            #if DEBUG
            .designMeasured(
                "player.pillVariant.\(axis == .horizontal ? "waagerecht" : "senkrecht")-\(iconOnly ? "symbol" : "text")"
                    + (includesArchive ? "" : "-ohneArchiv")
            )
            #endif
        }
    }

    /// Pille „Einstellungen" (Task 2: öffnet direkt `PhonePlayerTrackSheet`, kein `Menu` mehr).
    /// Seit B-669 heißt sie nicht mehr „Audio & Untertitel", weil dort auch das Tempo sitzt; das
    /// Sinnbild wechselt mit (Schieberegler statt Untertitel-Blase). Badge und Titel wohnen seit
    /// B-668 in `PhonePlayerOverlayTitleRow.swift`.
    func channelListPill(iconOnly: Bool) -> some View {
        playerPill(
            title: "Sender", systemImage: "list.bullet", accessibilityLabel: "Sender",
            iconOnly: iconOnly, action: { onOpenChannelList?() }
        )
    }

    // 44 pt Mindesthöhe (Touch-Ziel-Regel), bei großer Schrift wächst die Pille mit (B-879) —
    // beides trägt jetzt `playerPill` (`PhonePlayerLiveOverlay.swift`).
    func trackSheetPill(iconOnly: Bool) -> some View {
        playerPill(
            title: "Wiedergabe", systemImage: "slider.horizontal.3",
            accessibilityLabel: "Wiedergabe-Einstellungen",
            iconOnly: iconOnly, action: { onOpenTrackSheet?() }
        )
    }

    /// Kategorie-Badge ist optional (`categoryLabel`) — ohne Kontext entfällt NUR das Badge, der
    /// Titel bleibt immer sichtbar. Seit B-668 steht links davon das Plakat (nur VOD, s. `titlePoster`).
    var badgeAndTitle: some View {
        HStack(alignment: .center, spacing: Self.posterTitleSpacing) {
            titlePoster
            badgeAndTitleText
        }
        .designMeasured("player.title")
        // Badge + Titel als eine VoiceOver-Einheit statt zweier Fragmente. Das Plakat trägt nichts
        // bei, was der Titel nicht schon sagt, und ist deshalb ausgeblendet (s. `titlePoster`).
        .accessibilityElement(children: .combine)
    }

    /// B-668: Das Plakat im gewohnten Hochformat 2:3. Ohne Adresse entfällt die Fläche ganz; mit
    /// Adresse hält der Platzhalter sie frei, sonst spränge die Titelzeile beim Eintreffen des Bilds.
    ///
    /// **Nur, wenn die Zeile breit genug ist**: Auf dem iPhone ist Querformat nur
    /// während des Players erlaubt — wer aus dem Hochformat startet, sieht den Player zunächst
    /// hochkant. Dort teilen sich Plakat, Titel und die Pille rund 345 pt. Das Plakat kostet je
    /// nach Textgröße 50–66 pt davon, und der einzeilige Titel bliebe als Erster auf der Strecke.
    /// Im Querformat ist die Zeile mindestens 600 pt breit; der Schwellwert trennt beide Fälle
    /// sicher, ohne von Größenklassen abzuhängen (die auf dem iPhone in beiden Lagen `.compact`
    /// melden können).
    @ViewBuilder
    var titlePoster: some View {
        if !isLive, titleRowWidth >= Self.posterMinimumRowWidth,
           let posterURL, let url = URL(string: posterURL) {
            let width = min(posterWidth, Self.posterMaxWidth)
            let size = CGSize(width: width, height: width * Self.posterAspect)
            CachedPosterImage(url: url, targetSize: size) { image in
                image
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } placeholder: {
                // Dezente Fläche statt Loch (Fläche 2 des dunklen Modus, opak).
                PlayerChromePalette.activeRowGround.frame(width: size.width, height: size.height)
            }
            // Plakat mit Radius „mittel“ (8).
            .clipShape(RoundedRectangle(cornerRadius: Radius.current.medium, style: .continuous))
            // Muster von `CachedPosterImage` selbst: frische Instanz bei Adresswechsel.
            .id(url)
            .accessibilityHidden(true)
        }
    }

    /// Überzeile in Rolle „Klein“ (Versalien, Text sekundär, kein Amber), Titel in Rolle „Zeilentitel“ einzeilig.
    var badgeAndTitleText: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            if let categoryLabel, !categoryLabel.isEmpty {
                Text(categoryLabel.uppercased())
                    .font(TextRole.small.font)
                    .tracking(TextRole.smallTracking)
                    .foregroundStyle(PlayerChromePalette.textSecondary)
                    .lineLimit(1)
            }
            Text(title)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .lineLimit(1)
        }
    }
}

#if DEBUG
// MARK: - Vorschau Film bei großer Schrift (B-901, nur DEBUG)

/// Film mit Stunden-Laufzeit (Restzeit „−1:17:26"): Die Demo-Filme sind kürzer als eine Stunde,
/// die Zeitzeile ließ sich mit ihnen bei AX5 nicht prüfen.
private struct PhonePlayerFilmPreview: View {
    @State private var scrub: TimeInterval = 1023

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PhonePlayerOverlay(
                title: "Amber Horizon", categoryLabel: "Film", isLive: false,
                time: PlaybackTime(position: scrub, duration: scrub + 4646),
                playbackState: .paused, gravity: .fit,
                isTrackSheetOpen: false, isChannelListOpen: false, isProgrammeInfoOpen: false,
                onOpenProgrammeInfo: nil, zapController: nil, liveEPGStore: nil, liveLookup: nil,
                liveLogoURLFallback: nil, liveEPGIconFallback: nil, posterURL: nil,
                onDismiss: {}, onTogglePlayback: {}, onSkipBackward: {}, onSkipForward: {}, onGravityCycle: {},
                scrubBinding: $scrub, onScrubEditingChanged: { _ in }, onScrubBeganAt: { _ in },
                onScrubMovedTo: { _ in }, onScrubDragEnded: {},
                onOpenTrackSheet: {}, onOpenChannelList: nil,
                archive: nil, onStartFromBeginning: {}, onReturnToLive: {}
            )
        }
    }
}

#Preview("Film AX5 hoch") {
    PhonePlayerFilmPreview()
        .dynamicTypeSize(.accessibility5)
}

#Preview("Film AX5 quer", traits: .landscapeLeft) {
    PhonePlayerFilmPreview()
        .dynamicTypeSize(.accessibility5)
}
#endif

#endif
