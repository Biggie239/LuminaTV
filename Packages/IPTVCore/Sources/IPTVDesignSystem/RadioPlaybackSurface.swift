import SwiftUI

/// **Was die Radio-Fläche zeigt** (B-893 Teil 3) — die Entscheidung als reine Funktion, damit ein
/// Test sie ohne Oberfläche prüfen kann. Ein Logo zählt nur mit brauchbarer Adresse
/// (`http`/`https`, nicht leer); sonst steht das große Radio-Symbol.
public enum RadioSurfaceContent: Equatable, Sendable {
    case logo(URL)
    case symbol

    public static func make(logoURL: String?) -> RadioSurfaceContent {
        guard let raw = logoURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return .symbol }
        return .logo(url)
    }
}

/// **Wiedergabefläche für Radiosender** (B-893 Teil 3, Einkleidung B-898 R9-5, N8): Radiosender liefern kein Bild, der
/// Player würde schwarz zeigen. Diese Fläche legt sich zwischen Videoebene und Bedienung: das Senderlogo **frei
/// stehend ohne Kachel** mittig auf Schwarz, darunter der Sendername in der Rolle „Reihentitel“ (höchstens drei Zeilen);
/// ohne Logo ein großes Radio-Symbol. **Kein Jetzt/Gleich** — das zeigt die Bedienebene.
///
/// **Logo wie in der Senderliste:** Nur ein Logo, das auf Schwarz verschwände (dunkel auf durchsichtigem Grund),
/// bekommt ein Plättchen (`ChannelLogoTone.plate`); helle und deckende Logos stehen frei. Kleine Logos (rund 100 Pixel)
/// bleiben wegen des Schärfe-Deckels (`ChannelLogoLayout.maxUpscale`) klein, statt matschig aufgeblasen zu werden.
///
/// **Dunkle Umgebung an der Fläche selbst:** Der AVKit-Weg setzt sie in einen eigenen Hosting-Controller
/// (`RadioSurfaceHostingController`), der das dunkle Farbschema der Player-Wurzel nicht erbt. Das Urteil „Plättchen oder
/// frei“ hängt am Farbschema; deshalb gilt es hier ausdrücklich, auf beiden Engines gleich.
///
/// **Rein dekorativ:** für VoiceOver versteckt (Name und Zustand sagt die Bedienebene an) und
/// `allowsHitTesting(false)`, damit Gesten und Bedienung darüber wie bisher greifen. Das Bild läuft über
/// `CachedPosterImage`, das Bild-Atom des Design-Systems.
public struct RadioPlaybackSurface: View {
    /// Lesbar, damit Prüfungen den tatsächlich gezeigten Sender feststellen können (B-893).
    public let title: String
    private let content: RadioSurfaceContent

    public init(title: String, logoURL: String?) {
        self.title = title
        self.content = RadioSurfaceContent.make(logoURL: logoURL)
    }

    #if os(tvOS)
    private let chrome = PlayerChromeMetrics(windowWidth: 0, isTV: true)
    #else
    private let chrome = PlayerChromeMetrics(windowWidth: 0)
    #endif

    public var body: some View {
        ZStack {
            PlayerChromePalette.ground
            VStack(spacing: chrome.stateSpacing) {
                logo
                Text(title)
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, chrome.stateSideInset)
            }
        }
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var field: CGSize { CGSize(width: chrome.radioLogoField, height: chrome.radioLogoField) }

    @ViewBuilder
    private var logo: some View {
        switch content {
        case .logo(let url):
            CachedPosterImage(url: url, targetSize: field) { image, bitmap in
                RadioLogoFigure(image: image, bitmap: bitmap, field: field)
            } placeholder: {
                symbol
            }
            .id(url)
        case .symbol:
            symbol
        }
    }

    private var symbol: some View {
        Image(systemName: "radio")
            .resizable()
            .scaledToFit()
            .frame(width: chrome.radioLogoField * RadioLogoFigure.symbolShare, height: chrome.radioLogoField * RadioLogoFigure.symbolShare)
            .foregroundStyle(PlayerChromePalette.textSecondary)
            .frame(width: field.width, height: field.height)
    }
}

/// Das Logo der Radio-Fläche: frei stehend, mit Plättchen nur für ein Logo, das auf Schwarz verschwände. Größe aus
/// `ChannelLogoLayout.displaySize` (Feld und Schärfe-Deckel), Plättchen eng um das Logo.
struct RadioLogoFigure: View {
    let image: Image
    let bitmap: CGImage
    let field: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    /// Anteil des Radio-Symbols am Feld (nur der Rückfall ohne Logo).
    static let symbolShare: CGFloat = 0.4 // raster-ausnahme: Anteil des Symbols am Feld, kein Maß in pt

    /// Das Logofeld als Slot: Plättchen-Einzug 16, Radius „Karte“ des Plättchens, Beschnitt „klein“ deckender Logos.
    static func slot(field: CGSize, radius: RadiusScale) -> ChannelLogoSlot {
        ChannelLogoSlot(
            width: field.width, height: field.height, plateInset: Spacing.s16,
            plateRadius: radius.card, clipRadius: radius.small
        )
    }

    var body: some View {
        let tone = ChannelLogoTone.classify(bitmap)
        let plate = tone.plate(for: colorScheme)
        let slot = Self.slot(field: field, radius: Radius.current)
        let size = ChannelLogoLayout.displaySize(
            pixelSize: CGSize(width: bitmap.width, height: bitmap.height),
            slot: slot, onPlate: plate != nil, displayScale: displayScale
        )
        image
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: slot.clipRadius, style: .continuous))
            .padding(plate != nil ? slot.plateInset : 0)
            .background {
                if let plate {
                    RoundedRectangle(cornerRadius: slot.plateRadius, style: .continuous).fill(plate)
                }
            }
            // Das Feld ist die Obergrenze, kein fester Rahmen: Ein kleines Logo lässt den Namen nah heranrücken.
            .frame(maxWidth: field.width, maxHeight: field.height)
    }
}
