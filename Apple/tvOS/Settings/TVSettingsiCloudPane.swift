import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// iCloud-Pane des tvOS-Split-Views (B-729): Schalter und Auskunft.
///
/// Aufgefrischt wird an der Shell (`TVSettingsSplitView`) und nicht hier: Den Kontostatus
/// zeigt auch der Rail-Chip, und der steht neben JEDEM Pane. Hinge das Auffrischen am
/// iCloud-Pane, zeigte der Chip bis zum ersten Besuch dieses Bereichs den Stand vom App-Start.
///
/// Die Wertkarten sind fokussierbar, damit VoiceOver und die Fernbedienung sie erreichen —
/// die erklärenden Sätze bewusst nicht, wie im Darstellungs-Pane. Sie tragen keinen Wert,
/// sondern erklären die Karten darüber; VoiceOver liest sie beim Durchlaufen mit.
struct TVSettingsiCloudPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(CloudKitSyncStatusStore.self) private var syncStatus
    /// Nur zum Lesen und Beobachten; geschrieben wird über `CloudKitSyncPreference`, weil der
    /// Schlüssel in der Domain liegt, die ein laufender Reset räumt.
    @AppStorage(CloudKitSyncPreference.syncDisabledKey) private var syncDisabled = false

    /// Der wirksame Modus dieses Prozesses (B-729). Steht bis zum nächsten Start fest.
    private var activeSyncEnabled: Bool { CloudKitSyncPreference.shared.activeSyncEnabled() }

    /// Hoehe der Schalterkarte (B-753). Reicht fuer eine Zeile der Rolle `lineTitle` plus den Innenabstand
    /// der Auskunftskarten darunter (96, benannte Ausnahme). Sie hielt urspruenglich zwei Karten gleich hoch; seit der
    /// Knopf entfallen ist (B-755), haelt sie die eine unabhaengig von ihrer Uebersetzung stabil.
    private static let actionCardHeight: CGFloat = 96 // raster-ausnahme: Kartenhöhe, kein Abstand
    private static let lastSyncFormat = Date.FormatStyle(date: .abbreviated, time: .shortened)

    var body: some View {
        // Gelesen im Body, damit SwiftUI die Abhängigkeit registriert und das Pane beim
        // Umlegen wirklich neu zeichnet.
        let gewuenscht = !syncDisabled
        let umstellungSteht = gewuenscht != activeSyncEnabled

        return ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                sectionCaption
                syncActionRow(isOn: gewuenscht)
                if umstellungSteht {
                    hinweis("Die Änderung wird beim nächsten Start von LuminaTV übernommen.")
                }
                infoRow(
                    title: "Konto",
                    value: Text(CloudKitAccountStatusText.label(for: syncStatus.accountStatus)),
                    hint: "Status des iCloud-Kontos auf diesem Gerät."
                )
                // Eine stehengebliebene Uhrzeit neben ausgeschaltetem Abgleich läse sich als
                // laufender Abgleich (B-729). Der abgelegte Wert bleibt unangetastet.
                if activeSyncEnabled, let date = syncStatus.visibleLastSuccessfulSyncAt {
                    infoRow(
                        title: "Letzter Abgleich",
                        value: Text(date, format: Self.lastSyncFormat),
                        hint: "Zeitpunkt des letzten erfolgreichen Abgleichs auf diesem Gerät."
                    )
                }
                footer
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Einzige Ueberschrift der Einstellungen OHNE Versalien (Nutzerentscheid 2026-08-31):
    /// `.textCase(.uppercase)` machte aus dem Markennamen „ICLOUD". Apple schreibt „iCloud"
    /// mit kleinem i, und die Schiene links tut das auch — die Versalie widersprach beidem.
    /// Groesse, Laufweite und Farbe bleiben identisch zu den Nachbar-Panes.
    private var sectionCaption: some View {
        Text("iCloud")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    private func infoRow(title: LocalizedStringKey, value: Text, hint: LocalizedStringKey) -> some View {
        TVInfoCard(
            title: title,
            value: value,
            hint: hint,
            colorScheme: colorScheme,
            cardRadius: Radius.tv.surface
        )
    }

    /// Der Schalter als einziger Handgriff, ueber die volle Panebreite.
    ///
    /// **Bis zum 2026-09-01 stand rechts daneben „Syncen" (B-748/B-753); der Knopf ist mit B-755
    /// entfallen** — er stiess nachweislich keinen Export an. Damit faellt auch der Grund fuer die
    /// zweispaltige Reihe weg. Geblieben ist die feste Hoehe: Sie ist genau die Darstellung, die
    /// dieses Pane bisher schon zeigte, wenn der Abgleich ausgeschaltet war, und haelt die Karte
    /// unabhaengig von der Laenge ihrer Uebersetzung gleich hoch.
    private func syncActionRow(isOn: Bool) -> some View {
        syncToggleCard(isOn: isOn)
            .frame(height: Self.actionCardHeight)
    }

    /// Der Schalter bleibt ein echtes `Toggle` — nur seine Darstellung kommt aus dem Hausstil.
    /// Ein nachgebauter Knopf haette die Schalter-Semantik fuer VoiceOver verloren.
    private func syncToggleCard(isOn: Bool) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { CloudKitSyncPreference.shared.setSyncEnabled($0) })) {
            Text("iCloud")
        }
        .toggleStyle(TVSyncActionToggleStyle(colorScheme: colorScheme, cardRadius: Radius.tv.surface))
        .accessibilityHint(Text("Gilt nur für dieses Gerät und wirkt beim nächsten Start."))
    }

    /// Erklärender Satz ohne Fokus — wie die Fußzeile. VoiceOver liest ihn beim Durchlaufen mit.
    private func hinweis(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s40)
            .accessibilityElement(children: .combine)
    }

    /// Der Zugangs-Satz des iPhones fehlt hier absichtlich: Auf der Apple TV bleiben Zugänge
    /// gerätelokal, der iCloud-Schlüsselbund spielt keine Rolle (B-517).
    private var footer: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            hinweis(CloudKitAccountStatusText.footer(for: syncStatus.accountStatus, syncEnabled: activeSyncEnabled))
            hinweis("Dieser Schalter gilt nur für dieses Gerät.")
        }
    }
}

/// Eine reine Wertkarte mit EIGENEM Fokusrahmen.
///
/// Kein `Button`: Hier gibt es nichts zu drücken, und ein Knopf, der auf einen Druck nicht
/// reagiert, verspricht eine Aktion, die es nicht gibt (Nutzerentscheid 2026-08-18). Ein
/// nacktes `.focusable()` reichte aber auch nicht — tvOS zeichnet dafür kein verlässliches
/// Chrome, und im Projekt trägt jedes fokussierbare Element sein Aussehen selbst
/// (`IPTVTvFocusButtonStyle`, B-516/B-575). Ohne sichtbare Anzeige wäre der Fokus auf dem
/// Fernseher schlicht nicht auffindbar.
///
/// Übernommen sind Randbreite und Radius des Hausstils, damit der Rahmen auf dem Kartenrand
/// sitzt (B-576) und nicht daneben. Bewusst OHNE Vergrößerung und Helligkeit: Das sind die
/// Signale für „das hier lässt sich auslösen".
private struct TVInfoCard: View {
    let title: LocalizedStringKey
    let value: Text
    let hint: LocalizedStringKey
    let colorScheme: ColorScheme
    let cardRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var istFokussiert: Bool

    private var umriss: RoundedRectangle { RoundedRectangle(cornerRadius: cardRadius) }

    var body: some View {
        HStack {
            Text(title)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Spacer(minLength: Spacing.s12)
            value
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: umriss)
        // Hausring der Leinwand: Akzent mit weißer Innenlinie (R10b-5a, vorher ein reiner Weißring).
        .iptvTvFocusRing(umriss, isFocused: istFokussiert, scheme: colorScheme)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: istFokussiert)
        .focusable()
        .focused($istFokussiert)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(hint))
    }
}

/// Die iCloud-Schalterkarte — Aussehen und Fokusring des einzigen Handgriffs in diesem Pane.
///
/// Bewusst ein `ToggleStyle` und kein nachgebauter Knopf: So bleibt es fuer VoiceOver ein
/// Schalter mit Zustand statt einer Taste.
///
/// **Der Kartenrumpf steht seit B-755 hier drin und nicht mehr daneben.** Bis dahin trug das Pane
/// zwei Karten — den Schalter und den Knopf „Syncen" —, die sich einen generischen Rumpf teilten,
/// damit „gleich gross" eine Eigenschaft des Codes war und kein Zufall zweier Zahlenpaare
/// (B-753). Mit dem Knopf ist der zweite Nutzer weggefallen; die Generik haette danach nur noch
/// eine hypothetische Zukunft beschrieben statt des tatsaechlichen Zustands. Darstellung, Rahmen
/// und Fokusverhalten sind unveraendert — sie stehen jetzt nur an einer Stelle statt an zwei.
///
/// **Fokus als Ring, nicht als Fuellung (Nutzerentscheid 2026-08-31):** Der native tvOS-Schalter
/// faerbte die ganze Karte im Fokus dunkel ein. Auf dem cremefarbenen Hellmodus-Boden las sich
/// das als „ausgewaehlt/aktiv" und damit als Zustand, nicht als Fokus — der Schalter stand aber
/// unveraendert auf „Ein". Der Ring sagt nur, wo die Fernbedienung steht, und laesst die Karte
/// ihre eigene Farbe behalten. Er nimmt den Amber-Akzent statt des sonst ueblichen Weiss: Ein
/// weisser Ring waere auf `#fff7e6` praktisch unsichtbar.
private struct TVSyncActionToggleStyle: ToggleStyle {
    let colorScheme: ColorScheme
    let cardRadius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Rumpf(configuration: configuration, colorScheme: colorScheme, cardRadius: cardRadius)
    }

    /// Eigener View-Typ, weil ein `ToggleStyle` selbst kein View ist und deshalb kein
    /// `@FocusState` halten kann.
    private struct Rumpf: View {
        let configuration: ToggleStyleConfiguration
        let colorScheme: ColorScheme
        let cardRadius: CGFloat

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @FocusState private var istFokussiert: Bool

        private var umriss: RoundedRectangle { RoundedRectangle(cornerRadius: cardRadius) }

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(spacing: Spacing.s16) {
                    // Die Beschriftung kommt weiterhin aus dem `Toggle` selbst und wird nicht
                    // hier hartkodiert: Sonst verloere der Schalter den Label, den VoiceOver
                    // ansagt, und die Aufrufstelle koennte ihren eigenen Text nicht mehr setzen.
                    configuration.label
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        // Einzeilig ist Vorgabe, nicht Wunsch: Die Karte bekommt ihre Hoehe
                        // von aussen fest gesetzt (`actionCardHeight`) und kann deshalb nicht
                        // mitwachsen. Laengere Uebersetzungen skalieren lieber etwas herunter,
                        // als eine zweite Zeile anzufangen, die dort keinen Platz mehr hat.
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Spacer(minLength: Spacing.s12)
                    // Der Zustand steht als Wort da, nicht nur als Farbe — dieselbe Stelle und
                    // dieselbe Schrift wie der Wert der Auskunftskarten darunter.
                    Text(configuration.isOn ? "Ein" : "Aus")
                        .font(TextRole.body.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                .padding(.horizontal, Spacing.s40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(DesignTokens.elevatedBackground(for: colorScheme), in: umriss)
                .iptvTvFocusRing(umriss, isFocused: istFokussiert, scheme: colorScheme)
                .contentShape(umriss)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: istFokussiert)
            }
            .buttonStyle(.tvChromeless)
            .focused($istFokussiert)
            .accessibilityAddTraits(.isToggle)
        }
    }
}

/// Knopf-Stil ganz ohne eigenes Chrome — das Aussehen traegt allein die Karte im Label.
///
/// **Simulatorbefund tvOS 27.0, 2026-08-31 (B-754).** Bis hierher stand im Projekt (B-516), dass
/// `.buttonStyle(.plain)` den tvOS-Fokusschein vollstaendig unterdrueckt. Auf tvOS 27 stimmt das
/// nicht mehr: `.plain` legt hinter den fokussierten Knopf eine kuehl-weisse Platte samt Schatten,
/// die deutlich ueber die Karte hinausragt. Auf dem cremefarbenen Hellmodus-Boden faellt sie sofort
/// auf — der Amber-Ring sass darin wie in einem Passepartout.
///
/// `.focusEffectDisabled()` half NICHT (im Simulator gegengeprueft); die Platte gehoert also nicht
/// zum abschaltbaren Fokuseffekt, sondern zum Stil selbst. Ein eigener `ButtonStyle`, der sein
/// Label unveraendert durchreicht, bringt gar kein Chrome erst mit — nachgewiesen an den damals
/// zwei Karten dieses Panes, von denen seit B-755 noch der Schalter uebrig ist. Die
/// Auskunftskarten daneben sind aus demselben Grund seit jeher kein `Button`, sondern nur
/// `.focusable()`.
///
/// **Die Durchsicht ist inzwischen gelaufen (B-754, 2026-08-31) — und sie fiel anders aus als
/// erwartet.** `.buttonStyle(.plain)` steht zwar an 39 Stellen im Baum, aber KEINE davon erreicht
/// auf tvOS eine sichtbare Oberflaeche: Alle liegen entweder hinter `#if os(iOS)`/`#if !os(tvOS)`,
/// in Views, deren tvOS-Zweig ein eigenes Layout nimmt (`DetailStageView`, `SeriesEpisodeRow`,
/// `MoreHubView`, `PhoneImportProgressScreen`), oder in totem Code ohne Aufrufer (seither entfernt,
/// B-764). Auf tvOS ist dieses Pane damit die einzige Stelle, an der die Platte
/// je auftrat. Was in den anderen Panes wie „dieselbe Platte" aussieht, stammt aus dem Hausstil
/// `IPTVTvFocusButtonStyle`, der sie absichtlich selbst zeichnet.
private struct TVChromelessButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

extension ButtonStyle where Self == TVChromelessButtonStyle {
    fileprivate static var tvChromeless: Self { TVChromelessButtonStyle() }
}
