import SwiftUI
import IPTVDesignSystem
import IPTVKeyVending
import IPTVMetadata

/// **Was die Metadaten-Einstellungen zeigen** (B-902 PR 7) — als reine Funktion aus der einen Eingabe
/// `notice` (Auskunft des Abholwegs) und der Plattform, damit die Regel ohne Oberfläche testbar ist.
/// Geteilt zwischen iOS/iPadOS (`SettingsTMDBSection`) und tvOS (`TVSettingsTMDBPane`): **Beide Ansichten
/// zeichnen genau die Zeilen aus `rows(for:)`**, ein Test der Zeilen ist also ein Test dessen, was auf dem
/// Bildschirm steht.
///
/// **Es gibt keinen Schalter** (ADR 0013): TMDB ist ab Werk an. Logo, Pflichtsatz und Weg zu TMDB stehen
/// deshalb **immer**; nur der Hinweis des Abholwegs (gesperrt, nicht vertrauenswürdig, nicht unterstützt)
/// erscheint ausschließlich im Störfall. Einen Ausweg über einen eigenen Schlüssel gibt es nicht (F3).
struct TMDBSettingsPresentation: Equatable {
    /// Die Auskunft des Abholwegs; `nil`, solange alles in Ordnung ist oder der Ausfall den Nutzer nichts
    /// angeht (`KeyVendingNoticeRule`).
    let notice: MetadataKeyVendingNotice?

    /// Die Plattformen unterscheiden sich nur im Weg nach draußen: Das iPhone öffnet den Link, die
    /// Apple TV (kein Browser) zeigt Adresse und QR-Code.
    enum Platform: Equatable {
        case phone
        case tv
    }

    enum Row: Hashable {
        /// TMDB-Logo und vorgeschriebener Satz (gehören zusammen: TMDB verlangt beides).
        case attribution
        /// Linkzeile „TMDB im Web“ (iPhone/iPad).
        case webLink
        /// Adresse und QR-Code (Apple TV).
        case addressAndQR
        /// Einer der drei Hinweise des Abholwegs — nur im Störfall.
        case notice(MetadataKeyVendingNotice)
    }

    func rows(for platform: Platform) -> [Row] {
        var rows: [Row] = [.attribution, platform == .phone ? .webLink : .addressAndQR]
        if let notice { rows.append(.notice(notice)) }
        return rows
    }
}

/// **„Metadaten“** — Abschnitt der iOS-/iPadOS-Einstellungen (B-902 PR 7): TMDB-Logo, der
/// vorgeschriebene Quellenhinweis, der Link auf themoviedb.org und — nur im Störfall — einer der drei
/// Hinweise des Abholwegs. **Kein Schalter**, kein eigener Schlüssel.
///
/// Der Schlüsselabruf läuft ab Werk über den App-Einstieg (`vendsTMDBKeyInBackground`), nicht hier.
struct SettingsTMDBSection: View {
    @Environment(\.colorScheme) private var colorScheme
    /// Ein neuer Schlüssel ändert die Auskunft — der Hinweis folgt ihm.
    @AppStorage(TMDBKeyConfiguration.keyGenerationKey) private var tokenGeneration = 0
    /// Ein später gescheiterter Abruf ändert **kein** Token, wohl aber die Auskunft: Der Vendor zählt
    /// dafür beim Wechsel seines Haltegrunds hoch, damit auch eine schon offene Seite neu liest.
    @AppStorage(TMDBKeyConfiguration.noticeGenerationKey) private var noticeGeneration = 0
    @State private var notice: MetadataKeyVendingNotice?

    private var presentation: TMDBSettingsPresentation {
        TMDBSettingsPresentation(notice: notice)
    }

    var body: some View {
        Section {
            ForEach(presentation.rows(for: .phone), id: \.self) { row in
                switch row {
                case .attribution:
                    VStack(alignment: .leading) {
                        TMDBLogoView(baseHeight: Spacing.s20)
                        Text(LegalNoticesText.tmdbAttribution)
                    }
                case .webLink, .addressAndQR:
                    webLink
                case .notice(let notice):
                    KeyVendingNoticeRow(notice: notice)
                }
            }
        } header: {
            Text("Metadaten")
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .task(id: [tokenGeneration, noticeGeneration]) {
            notice = await TMDBKeyVendingBootstrap.currentNotice()
        }
    }

    /// Link auf themoviedb.org. Mindestens 44 pt hoch.
    private var webLink: some View {
        Link(destination: TMDBAttribution.url) {
            SettingsActionRowLabel(title: LegalNoticesText.tmdbRowTitle, trailingSymbol: "arrow.up.right")
        }
        .settingsActionRowInsets()
    }
}

/// **Das TMDB-Logo** (kurze Wortmarke, 1.1-Asset `TMDBLogo`) mit VoiceOver-Beschriftung. TMDB verlangt das
/// Logo zur Kennzeichnung der Nutzung, weniger auffällig als das eigene App-Logo (API-Bedingungen, Abschnitt
/// „Attribution“). Die Höhe wächst mit Dynamic Type, damit das Logo neben dem Text nicht schrumpft.
struct TMDBLogoView: View {
    @ScaledMetric private var height: CGFloat

    init(baseHeight: CGFloat) {
        _height = ScaledMetric(wrappedValue: baseHeight, relativeTo: .body)
    }

    var body: some View {
        Image("TMDBLogo")
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(Text(LegalNoticesText.tmdbLogoLabel))
    }
}

// MARK: - Hinweis, wenn der Token-Abruf aufgibt
//
// Bewusst KEINE eigene Datei: Das pbxproj ist eingecheckt und XcodeGen darf hier
// nur nach einer project.yml-Änderung laufen — es würde sonst die eingecheckte
// CocoaPods-Integration entfernen. Eine neue Datei wäre in keinem Target gelandet.

/// **Die eine Stelle, an der die App sagt, dass sie keinen TMDB-Schlüssel bekommt** (B-794, B-822, B-902).
///
/// Geteilt zwischen iOS und tvOS, damit dasselbe Problem auf beiden Geräten dieselben Wörter hat.
/// Die Texte stehen unter `MetadataKeyVendingNotice.localizationKey` in beiden Tabellen (Wortlaut
/// freigegeben 2026-10-15, für 2.0 erneut freigegeben 2026-11-21, B-902 PR 7) und bieten **keinen**
/// Ausweg an: Es gibt keinen eigenen Schlüssel (F3).
///
/// **Nicht nur Farbe:** Der Zustand steht im Symbol und im Text, nicht in einem Farbton.
struct KeyVendingNoticeRow: View {
    let notice: MetadataKeyVendingNotice

    var body: some View {
        Label {
            Text(LocalizedStringKey(notice.localizationKey))
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .accessibilityElement(children: .combine)
    }
}
