import SwiftUI
import IPTVModels
import IPTVSync
import IPTVEPG
import IPTVDesignSystem
import IPTVPresentation

/// Live-Senderzeile auf dem Apple TV (B-787 PR 3; seit B-898 R8a-3 auf der Leinwand, Plan 6.2 und Abschnitt 8).
///
/// **Aufbau:** Logofeld Zeile 144 × 96, Abstand 32, Textspalte. Die Zeile hat **keine eigene Fläche** — sie liegt auf dem
/// Boden der Seite; der Fokus ist ein Ring um die ganze Zeile (Radius 16, Muster der Folgenzeile aus R6b), 24 Innenabstand
/// sind der Spalt zwischen Ring und Inhalt. Nichts skaliert, kein Schatten, kein Glas je Zeile.
///
/// **Der Textblock ist derselbe wie auf iPhone und iPad** (`ChannelNowNextSubrow` → `ChannelRowText`): Sendername (Meta),
/// Hauptzeile (Zeilentitel), flacher Balken aus zwei Formen (für VoiceOver versteckt, kein Prozentwert), „Danach 21:15 ·
/// Titel“ (N8), roter Punkt vor dem Namen nur an Live-Sendern (N2, für VoiceOver versteckt) und neutraler Stern bei einem
/// Favoriten. Maße kommen aus `ChannelRowMetrics` (Klasse Apple TV), der Modus der Liste bestimmt die **feste Höhe** (N7):
/// Die Zeile springt nicht, wenn Jetzt/Gleich eintrifft. Die Ansage kommt aus `ChannelRowAnnouncement` — eine Quelle für
/// alle Plattformen.
///
/// **EPG-Lifecycle unverändert (B-410/B-454-Vorgabe):** Die eigene Minuten-`TimelineView` mit `tick`/`loadIfNeeded` liegt
/// im geteilten `ChannelNowNextSubrow`; An- und Abmelden übernimmt `nowNextRegistration` — Tick-Aufwand skaliert mit den
/// SICHTBAREN Zeilen, nicht mit der Katalog-Größe (B-410, AttributeGraph-Crash-Historie).
///
/// **Kein verschachtelter Stern-Button:** Der Favoriten-Stern ist reine Anzeige — tvOS verträgt keine zwei unabhängig
/// fokussierbaren Controls in derselben Zeile gut (B-530-Crash-Historie): genau EIN Button je Zeile. Der Favoriten-Toggle
/// läuft über `.contextMenu` (Gedrückt halten).

struct TVLiveChannelRow: View {
    let channel: CachedChannelSnapshot
    let nowNextStore: NowNextViewStore?
    let isFavorite: Bool
    /// B-876 PR 8: einzeln gesperrt, die Sitzung ist aber offen — Schloss und „gesperrt" für VoiceOver.
    var isLocked: Bool = false
    /// R8a-3 (N7): Der Layoutmodus der **Liste** (`ChannelGroupScreen.rowLayoutMode`, eine Quelle für iOS und tvOS).
    var layoutMode: ChannelRowLayoutMode = .programmeBlock
    let onSelect: () -> Void
    let onToggleFavorite: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// Logofeld Zeile Apple TV (144 × 96) und die Zeilenmaße der Klasse Apple TV.
    private static let logoSlot = LogoFieldMetrics.slot(role: .row, class: .tv)
    private static let metrics = ChannelRowMetrics(fieldClass: .tv)

    /// Leere/whitespace-only `tvg-id` gilt als FEHLEND. B-707: Auch Sender OHNE Kennung bekommen
    /// einen Schlüssel — ihren Namen. Die Regel liegt im Paket, damit alle Bildschirme denselben Schlüssel bilden.
    private var epgIdentifiers: LiveProgrammeLayout.ChannelLookup? {
        LiveProgrammeLayout.channelLookup(
            tvgID: channel.tvgID, name: channel.name, epgName: channel.epgName,
            shiftSeconds: channel.epgShiftSeconds
        )
    }

    private var nowNext: NowNext? {
        guard let identifiers = epgIdentifiers else { return nil }
        return nowNextStore?.entry(for: identifiers)
    }

    /// Das Programm, das die Zeile zeigt **und ansagt**: im kompakten Modus keines (wie `ChannelRow.shownNowNext`).
    private var shownNowNext: NowNext? {
        layoutMode == .programmeBlock ? nowNext : nil
    }

    var body: some View {
        Button(action: onSelect) {
            rowLabel
        }
        // Die ganze Senderzeile ist ein Ziel; Logo und Stern sind nur Teil ihres Labels.
        .buttonStyle(.iptvTvFocus(cornerRadius: Radius.tv.card))
        .contextMenu {
            favoriteToggleButton
            ParentalChannelLockMenuItem(channel: channel)
        }
        .accessibilityLabel(accessibilityLabel)
        // Siehe `NowNextRegistration` (Apple/Shared): An- und Abmelden liegen an einem Ort, damit
        // ein Schlüsselwechsel — etwa durch eine Umbenennung beim Anbieter — ausgeglichen wird.
        .nowNextRegistration(epgIdentifiers, in: nowNextStore)
    }

    private var rowLabel: some View {
        let metrics = Self.metrics
        return HStack(spacing: metrics.logoToText) {
            ChannelLogoView(
                urlString: channel.logoURL, name: channel.name, slot: Self.logoSlot, epgIcon: channel.epgIconKey
            )
                .keyed()
            VStack(alignment: .leading, spacing: 0) {
                nowNextContent
            }
            Spacer(minLength: Spacing.s16)
            if isLocked {
                Image(systemName: "lock.fill")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, metrics.horizontalPadding)
        .padding(.vertical, metrics.verticalPadding)
        .frame(maxWidth: .infinity, minHeight: metrics.minimumHeight)
        .contentShape(RoundedRectangle(cornerRadius: Radius.tv.card, style: .continuous))
    }

    /// Die tickende Programmzeile ist der geteilte, vergleichbare Baustein (`ChannelNowNextSubrow`, B-732). Ohne Kennung
    /// oder Store (Sender-Sheet vor dem asynchronen Aufbau) zeigt der statische Ersatz wenigstens sofort den Sendernamen,
    /// in derselben festen Höhe.
    @ViewBuilder
    private var nowNextContent: some View {
        if let epgIdentifiers, let nowNextStore {
            ChannelNowNextSubrow(
                nowNext: shownNowNext,
                lookup: epgIdentifiers,
                store: nowNextStore,
                channelName: channel.name,
                isFavorite: isFavorite,
                isRadio: channel.isRadio,
                layoutMode: layoutMode,
                showsLiveDot: true
            )
            .equatable()
        } else {
            ChannelRowText(
                layout: LiveProgrammePresentation.make(for: nil, channelName: channel.name),
                progress: nil,
                isFavorite: isFavorite,
                isRadio: channel.isRadio,
                mode: layoutMode,
                showsLiveDot: true
            )
        }
    }

    private var favoriteToggleButton: some View {
        Button(
            isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
            systemImage: isFavorite ? "star.slash" : "star"
        ) {
            onToggleFavorite()
        }
    }

    /// Eine Quelle mit iPhone und iPad (`ChannelRowAnnouncement`): „Sender, läuft: Titel, bis HH:mm[, Favorit][, gesperrt]
    /// [, Danach um HH:mm: Y]“. Die Endzeit steht NUR hier, sie trägt die Information, die der Balken visuell trägt; der
    /// Balken selbst ist für VoiceOver versteckt, es gibt keinen Prozentwert (er müsste ticken).
    private var accessibilityLabel: Text {
        Text(ChannelRowAnnouncement.parts(
            layout: LiveProgrammePresentation.make(for: shownNowNext, channelName: channel.name),
            isRadio: channel.isRadio, isFavorite: isFavorite, isLocked: isLocked
        ).joined(separator: ", "))
    }
}
