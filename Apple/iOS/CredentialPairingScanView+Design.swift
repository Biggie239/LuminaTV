import SwiftUI
import IPTVDesignSystem

// CINÉ-Gestaltung des QR-Scanner-Screens (B-570, Geräteabnahme 2026-07-23). Der Screen wirkte wie
// ein ungestalteter System-Zwischenbildschirm: System-Hintergrund, nackte `ProgressView`s und
// SF-Symbole in `.secondary`. Diese Datei bündelt die gemeinsamen Bausteine — der Screen selbst
// (`CredentialPairingScanView`) bleibt für Ablauf und Zustandslogik zuständig.
//
// WICHTIG: Das Live-Kamerabild bleibt farblich UNVERFÄLSCHT — kein Tint, kein Overlay über dem
// Sucher selbst. Nur der Rahmen darum herum ist gestaltet, damit die QR-Erkennung zuverlässig
// bleibt (ausdrückliche Vorgabe des Befunds).

/// Sucher-Rahmen: vier Eckwinkel (in Weiß, wie beim System-Scanner; B-898 R10a-10, Nutzerentscheid N8a) über einem
/// transparenten Fenster. Rein dekorativ, liegt NICHT über dem Bildbereich, den die Erkennung auswertet (nur Kanten).
struct ScannerFrameOverlay: View {
    let cornerLength: CGFloat
    let lineWidth: CGFloat
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            ZStack {
                corner(at: .topLeading, width: width, height: height)
                corner(at: .topTrailing, width: width, height: height)
                corner(at: .bottomLeading, width: width, height: height)
                corner(at: .bottomTrailing, width: width, height: height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func corner(at alignment: Alignment, width: CGFloat, height: CGFloat) -> some View {
        let isTop = alignment == .topLeading || alignment == .topTrailing
        let isLeading = alignment == .topLeading || alignment == .bottomLeading
        return Path { path in
            let x = isLeading ? lineWidth / 2 : width - lineWidth / 2
            let y = isTop ? lineWidth / 2 : height - lineWidth / 2
            path.move(to: CGPoint(x: isLeading ? x + cornerLength : x - cornerLength, y: y))
            path.addLine(to: CGPoint(x: x, y: y))
            path.addLine(to: CGPoint(x: x, y: isTop ? y + cornerLength : y - cornerLength))
        }
        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
    }
}

/// Gemeinsame Zustands-Karte für alle NICHT-scannenden Phasen (verbinden, warten, senden, Erfolg,
/// Abbruch, Fehler, fehlende Berechtigung). Ersetzt die vorherigen nackten `ProgressView`/`Text`-
/// Stapel durch eine Leinwand-Fläche mit einheitlichem Rhythmus (B-898 R10a-10): Maße der Zustandsflächen aus
/// `StatePanelMetrics` (Schablone R10a-6), Schrift aus `TextRole`, Karte auf Fläche mit `Radius.touch.surface`.
/// Zeichen neutral in Text primär; nur ein Fehler trägt Statusrot (`symbolColor`).
struct ScannerStatusCard<Content: View>: View {
    let symbol: String
    var symbolColor: Color?
    var showsSpinner = false
    let title: LocalizedStringKey
    var message: String?
    @ViewBuilder var actions: () -> Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: StatePanelMetrics.stackSpacing) {
            ZStack {
                Circle()
                    .fill(DesignTokens.chipFill(for: scheme))
                    .frame(width: Spacing.s80, height: Spacing.s80)
                if showsSpinner {
                    ProgressView()
                        .controlSize(.large)
                        .tint(DesignTokens.primaryText(for: scheme))
                } else {
                    Image(systemName: symbol)
                        .font(TextRole.pageTitle.font)
                        // Das Zeichen wächst mit der Schrift, bleibt aber innerhalb seines Kreises.
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .foregroundStyle(symbolColor ?? DesignTokens.primaryText(for: scheme))
                }
            }
            .accessibilityHidden(true)

            VStack(spacing: Spacing.s8) {
                Text(title)
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: scheme))
                    .multilineTextAlignment(.center)
                if let message {
                    // `Text(message)` mit `String`-Laufzeitwert bindet an die
                    // `StringProtocol`-Überladung → verbatim, kein Lookup (Muster
                    // `TVAddSourceResultScreen.failureContent`).
                    Text(message)
                        .font(TextRole.description.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                        .multilineTextAlignment(.center)
                }
            }

            actions()
        }
        .padding(Spacing.s32)
        .frame(maxWidth: StatePanelMetrics.readingWidth)
        .background(
            DesignTokens.elevatedBackground(for: scheme),
            in: RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
        )
        .padding(.horizontal, StatePanelMetrics.pageInset)
    }
}
