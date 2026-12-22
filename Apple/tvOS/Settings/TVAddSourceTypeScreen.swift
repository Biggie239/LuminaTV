import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Typ-Wahl 3a (B-525 Task 5/6, Handoff „Quelle hinzufügen (3a → 3b/4b → 5c/5d)"): Fullscreen mit
/// drei Karten (Xtream vorfokussiert, M3U, „Vom iPhone übertragen"). Wird von `TVSettingsSplitView`
/// für `TVSettingsRoute.addSource` direkt an ihrer `.navigationDestination(for:
/// TVSettingsRoute.self)`-Registrierung eingehängt (B-412-konform, KEINE zweite konkurrierende
/// Registrierung hier) — die flow-interne Navigation läuft über lokale, zustandsgebundene Ziele:
/// die beiden Typ-Karten über `.navigationDestination(item:)`, die dritte Karte über
/// `.navigationDestination(isPresented:)`.
///
/// **Warum kein `NavigationLink(value:)` mehr:** Öffnet der Knopf „Quelle hinzufügen" der leeren
/// Startseite diesen Screen, setzt die Shell ihren Pfad beim Tab-Wechsel programmatisch
/// (`NavigationPath([.addSource])`, B-737). Auf diesem Weg löste SwiftUI die hier registrierte
/// `.navigationDestination(for: SourceKind.self)` nie auf — Auswählen der Karten blieb wirkungslos,
/// während die `isPresented`-Karte navigierte (UI-Test-Befund 2026-11-16, schon vor B-876).
/// Zustandsgebundene Ziele hängen nicht an der Wert-Auflösung des Pfads und funktionieren auf
/// beiden Wegen.
///
/// `onFinish` kommt von der Shell (`navigationPath = NavigationPath()`) und wird bis zum Erfolgs-/Fehler-Screen
/// (5c/5d) durchgereicht — „Fertig"/„Als aktive Quelle verwenden" dort poppen damit den KOMPLETTEN
/// Flow (3a + Formular + Ergebnis) auf einen Schlag zurück ins Quellen-Pane, statt Ebene für Ebene.
/// Dieselbe `onFinish`-Kette gilt für den iPhone-Weg (`TVDraftReceiveScreen`, Task 6): 5c/5d dort
/// poppen ebenso den kompletten Flow zurück.
struct TVAddSourceTypeScreen: View {
    /// B-905 PR 7c: Schalter von der Shell bis ins Formular und den iPhone-Empfang durchreichen.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var focusedKind: SourceKind?
    /// Dritte Karte „Vom iPhone übertragen" (Task 6) — kein `SourceKind`-Wert, deshalb ein eigener,
    /// lokaler `isPresented`-Push statt eines dritten `NavigationLink(value:)` auf `SourceKind`.
    @State private var isPresentingDraftReceive = false
    /// Gewählter Typ der beiden Typ-Karten — treibt den Push ins Formular.
    @State private var selectedKind: SourceKind?

    var body: some View {
        VStack(spacing: Spacing.s64) {
            Text("Quelle hinzufügen")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: Spacing.s40) {
                AddSourceTypeCard(
                    title: "Xtream-Zugang",
                    subtitle: "Server-URL, Benutzername und Passwort",
                    systemImage: "server.rack",
                    colorScheme: colorScheme,
                    action: { selectedKind = .xtream }
                )
                .focused($focusedKind, equals: .xtream)

                AddSourceTypeCard(
                    title: "M3U-Playlist",
                    subtitle: "Direkter Link zu deiner Playlist",
                    systemImage: "list.bullet.rectangle",
                    colorScheme: colorScheme,
                    action: { selectedKind = .m3uURL }
                )
                .focused($focusedKind, equals: .m3uURL)

                AddSourceTypeCard(
                    title: "Vom iPhone übertragen",
                    subtitle: "QR-Code scannen, Zugangsdaten am iPhone senden",
                    systemImage: "iphone",
                    colorScheme: colorScheme,
                    action: { isPresentingDraftReceive = true }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
        // Handoff: „Xtream-Zugang (vorfokussiert)".
        .defaultFocus($focusedKind, .xtream)
        .navigationDestination(item: $selectedKind) { kind in
            TVAddSourceFormScreen(kind: kind, epgSourcesOffered: epgSourcesOffered, onFinish: onFinish)
        }
        .navigationDestination(isPresented: $isPresentingDraftReceive) {
            TVDraftReceiveScreen(mode: .newSource, epgSourcesOffered: epgSourcesOffered, onFinish: onFinish)
        }
    }
}

/// Kartenmaße der Typ-Wahl (R10b-7b): Maße der Karte und des Symbolfelds, bewusst lokal benannt.
private enum AddSourceCardMetrics {
    static let width: CGFloat = 460 // raster-ausnahme: Kartenbreite der Typ-Wahl, drei Karten nebeneinander
    static let height: CGFloat = 340 // raster-ausnahme: Kartenhöhe der Typ-Wahl, gleich hoch für alle drei Karten
    static let iconField: CGFloat = 72 // raster-ausnahme: Symbolfeld der Karte, größer als `ControlMetrics.iconField`
}

/// Einzelne Typ-Karte (Handoff 3a): 460×340, Radius `Radius.tv.surface`, Icon-Chip 72×72, Titel `TextRole.lineTitle`. Ein
/// `Button`, der den Typ an `TVAddSourceTypeScreen` meldet; der Push hängt dort an
/// `.navigationDestination(item:)` (Begründung im Kopf von `TVAddSourceTypeScreen`).
/// Auch die Karte „Vom iPhone übertragen“ nutzt sie: Ihr Ziel hängt an einem eigenen `isPresented`-Push statt an
/// einem `SourceKind`-Wert, das ist allein Sache der `action`.
private struct AddSourceTypeCard: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemImage: String
    let colorScheme: ColorScheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Spacing.s24) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.tv.surface)
                        .fill(DesignTokens.surface2(for: colorScheme))
                    Image(systemName: systemImage)
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                }
                .frame(width: AddSourceCardMetrics.iconField, height: AddSourceCardMetrics.iconField)
                .accessibilityHidden(true)

                VStack(spacing: Spacing.s12) {
                    Text(title)
                        .font(TextRole.lineTitle.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                    Text(subtitle)
                        .font(TextRole.description.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(Spacing.s32)
            // Inhalt oben ausgerichtet (E8, S5): Karten mit ein- und zweizeiligem Titel beginnen auf einer Linie.
            .frame(width: AddSourceCardMetrics.width, height: AddSourceCardMetrics.height, alignment: .top)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        // Fokus über den Hausstil statt über System-Chrome (B-516; Begründung korrigiert in
        // B-754 — die alte Fassung berief sich darauf, `.plain` unterdrücke den Fokusschein,
        // was auf tvOS 27 nicht mehr zutrifft).
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(subtitle))
    }
}
