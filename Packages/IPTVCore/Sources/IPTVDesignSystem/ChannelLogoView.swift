import IPTVModels
import SwiftUI

/// Logo einer Senderfläche (B-900), frei stehend im Logofeld (B-898 R8a-1, Plan 5.1).
///
/// Was sie macht, und warum (Messung 2026-11-18):
/// - **Eigener Ladeweg** über `ChannelLogoStore`: Bildspeicher und Platte, Frist 8 s, tote
///   Adressen 5 Minuten gemerkt. `AsyncImage` versuchte eine tote Adresse bei jedem Erscheinen
///   der Zeile neu und zeigte bis dahin dasselbe TV-Symbol wie beim Laden.
/// - **Ein Aufbau, nur die Füllung wechselt:** Die Form des Felds bleibt im Baum. Sie ist
///   durchsichtig für jedes Logo, das der Boden trägt, ein Plättchen im Gegenton für Logos, die
///   auf dem Boden verschwänden (`ChannelLogoTone.plate`), und Fläche 2 für den Ersatz.
/// - **Initialen statt TV-Symbol**, wenn kein Logo zu haben ist (`ChannelInitials`). Während des
///   Ladens bleibt das Feld leer, damit beim Scrollen keine Buchstaben aufblitzen.
/// - **Hochrechnungs-Deckel** (`ChannelLogoLayout`): kleine Logos werden nicht beliebig
///   aufgeblasen. Deckende Logos werden mit Radius klein beschnitten.
///
/// **Kosten je Zeile** (B-410/B-732): kein `GeometryReader`, kein Zeitgeber, genau ein
/// `.task(id:)` — wie zuvor beim `AsyncImage`. Der `body` liest Bild und Ton synchron aus zwei
/// Tabellen. `Equatable` über Adresse, Name und Feld; mit `.equatable()` eingesetzt überspringt
/// SwiftUI das Logo beim Neuaufbau der Zeile.
///
/// **EPG-Icon (B-904):** Mit `epgIcon` wählt der Baustein zwischen Anbieterlogo und dem Icon aus
/// der Programmdatei (`ChannelLogoStore+Icon`). Ohne Schlüssel läuft der bisherige Weg unverändert.
/// Jeder Lauf des `.task` trägt eine Laufnummer; geschrieben wird nur, solange er der aktuelle ist
/// und nicht abgebrochen — beides im selben synchronen Abschnitt wie das Schreiben
/// (`ChannelLogoViewState`).
///
/// Das Logo ist dekorativ und für VoiceOver versteckt — der Sendername steht im Label der Zeile.
public struct ChannelLogoView: View, Equatable {
    let url: URL?
    let name: String
    let slot: ChannelLogoSlot
    let epgIcon: EPGIconKey?

    @State private var state = ChannelLogoViewState()
    /// Laufnummer als Klasse: Ihr Hochzählen beim Start eines Laufs baut die Zeile nicht neu.
    @State private var runs = ChannelLogoRuns()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(urlString: String?, name: String, slot: ChannelLogoSlot, epgIcon: EPGIconKey? = nil) {
        url = urlString.flatMap { URL(string: $0) }
        self.name = name
        self.slot = slot
        self.epgIcon = epgIcon
    }

    /// `nonisolated`, weil die Ansicht auf dem Hauptaktor liegt; verglichen werden nur Werte
    /// (Muster `ChannelNowNextSubrow`).
    public nonisolated static func == (lhs: ChannelLogoView, rhs: ChannelLogoView) -> Bool {
        lhs.url == rhs.url && lhs.name == rhs.name && lhs.slot == rhs.slot && lhs.epgIcon == rhs.epgIcon
    }

    public var body: some View {
        let display = resolvedDisplay
        let logo = display.logo
        let plate = logo?.tone.plate(for: colorScheme)
        RoundedRectangle(cornerRadius: slot.plateRadius, style: .continuous)
            .fill(fill(logo: logo, plate: plate, showsFallback: display.showsFallback))
            .frame(width: slot.width, height: slot.height)
            .overlay(alignment: slot.alignment.frameAlignment) {
                content(logo, origin: display.origin, onPlate: plate != nil, showsFallback: display.showsFallback)
            }
            .accessibilityHidden(true)
            .task(id: loadKey) {
                await load()
            }
    }

    /// Füllung des Felds: Plättchen, Ersatzfläche oder durchsichtig (Laden, freies Logo).
    private func fill(logo: ChannelLogoStore.Logo?, plate: Color?, showsFallback: Bool) -> Color {
        if let plate { return plate }
        if logo == nil, showsFallback { return DesignTokens.surface2(for: colorScheme) }
        return .clear
    }

    /// Ohne Schlüssel hängt der Lauf wie bisher nur an Adresse und Pixelgröße. Mit Schlüssel auch
    /// an ihm (A3) und an der Feldgröße, weil das Urteil je Fläche fällt.
    private struct LoadKey: Equatable {
        let url: URL?
        let requiredPixelSize: Int
        let epgIcon: EPGIconKey?
        let field: ChannelLogoStore.LogoFieldPixels?
    }

    private var loadKey: LoadKey {
        LoadKey(
            url: url, requiredPixelSize: request.requiredPixelSize, epgIcon: epgIcon,
            field: epgIcon == nil ? nil : ChannelLogoStore.LogoFieldPixels(slot: slot, displayScale: displayScale)
        )
    }

    private var identity: ChannelLogoViewState.Identity {
        ChannelLogoViewState.Identity(url: url, epgIcon: epgIcon)
    }

    private var request: ChannelLogoStore.LogoRequest {
        ChannelLogoStore.LogoRequest(url: url, epgIcon: epgIcon, slot: slot, displayScale: displayScale)
    }

    private struct Display {
        let logo: ChannelLogoStore.Logo?
        let origin: ChannelLogoStore.LogoOrigin
        let showsFallback: Bool
    }

    /// Was die Ansicht zeigt: das, was ihr Lauf gesetzt hat; sonst der synchrone Stand des
    /// Speichers. Ersatz ohne Adresse, nach einem Fehlschlag oder bei als tot gemerkter Adresse.
    private var resolvedDisplay: Display {
        if let shown = state.shown(for: identity) {
            return Display(logo: shown.logo, origin: shown.origin, showsFallback: false)
        }
        switch ChannelLogoStore.shared.snapshot(for: request) {
        case let .logo(logo, origin):
            return Display(logo: logo, origin: origin, showsFallback: false)
        case let .provisional(logo):
            return Display(logo: logo, origin: .provider, showsFallback: false)
        case .fallback:
            return Display(logo: nil, origin: .provider, showsFallback: true)
        case .pending:
            return Display(logo: nil, origin: .provider, showsFallback: state.hasFailed(identity))
        }
    }

    @ViewBuilder
    private func content(
        _ logo: ChannelLogoStore.Logo?, origin: ChannelLogoStore.LogoOrigin, onPlate: Bool, showsFallback: Bool
    ) -> some View {
        if let logo {
            let size = ChannelLogoLayout.displaySize(
                pixelSize: CGSize(width: logo.image.width, height: logo.image.height),
                slot: slot,
                onPlate: onPlate,
                displayScale: displayScale
            )
            Image(decorative: logo.image, scale: displayScale)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: slot.clipRadius, style: .continuous))
                .padding(onPlate ? slot.plateInset : 0)
                // Der Aufwärtswechsel blendet über, statt die Rahmengröße zu animieren. Ohne
                // Schlüssel ist die Herkunft immer `.provider`, die Kennung also fest.
                .id(origin)
                .transition(.opacity)
        } else if showsFallback {
            fallback
        }
    }

    /// Ersatz in der Schriftrolle Meta (halbfett), nicht in freier Größe.
    @ViewBuilder
    private var fallback: some View {
        if let initials = ChannelInitials.make(from: name) {
            Text(verbatim: initials)
                .font(TextRole.meta.font.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        } else {
            Image(systemName: "tv")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }

    private func load() async {
        let store = ChannelLogoStore.shared
        let identity = identity
        let request = request
        let run = runs.begin()
        // Stand vor dem Lauf: Stand schon ein Logo, wird ohne Einblendung gesetzt (wie bisher beim
        // Speichertreffer).
        let before = resolvedDisplay
        let hadLogo = before.logo != nil
        await store.runDisplay(request, runs: runs, run: run) { write in
            commit(write, identity: identity, before: before, hadLogo: hadLogo)
        }
    }

    /// **Die eine Schreibfunktion der Ansicht** (B-905 PR 5d): `show`, `upgrade` und `fail` laufen nur hier durch; die
    /// Annahme (Laufnummer, Abbruch, Nachweis) hat `ChannelLogoStore.runDisplay` unmittelbar davor getroffen.
    private func commit(
        _ write: ChannelLogoStore.DisplayWrite, identity: ChannelLogoViewState.Identity, before: Display, hadLogo: Bool
    ) {
        switch write {
        case let .show(logo, origin):
            // Eingeblendet wird ein erstes Bild und der Wechsel vom vorläufigen Anbieterlogo zum Icon;
            // stand dasselbe schon da, ohne Animation. „Bewegung reduzieren“: nie.
            let changes = !hadLogo || before.origin != origin
            withAnimation(!changes || reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                _ = state.show(logo, origin: origin, for: identity)
            }
        case let .upgrade(logo):
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                _ = state.upgrade(to: logo, for: identity)
            }
        case .fail:
            state.fail(for: identity)
        }
    }
}

public extension ChannelLogoView {
    /// Einsetz-Form für jede Aufrufstelle (B-913): `.equatable()` hält das Logo aus dem
    /// Neuaufbau der umgebenden Fläche heraus, `.id(url)` setzt seinen Zustand bei geänderter
    /// Adresse zurück. Ohne `.id` zeigte das Logo nach einem Senderwechsel weiter das Bild des
    /// vorigen Senders — auch wenn das neue Logo nicht ladbar ist.
    func keyed() -> some View {
        equatable().id(url)
    }
}

extension ChannelLogoAlignment {
    var frameAlignment: Alignment {
        switch self {
        case .center: .center
        case .leading: .leading
        }
    }
}
