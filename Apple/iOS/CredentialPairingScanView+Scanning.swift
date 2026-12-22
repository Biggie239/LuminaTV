import SwiftUI
import UIKit
import IPTVDesignSystem

// B-570: Sucher und die beiden Kamera-Fehlzustände — ausgelagert aus `CredentialPairingScanView`
// (SwiftLint `file_length`/`type_body_length`), keine Verhaltensänderung. Die zugehörigen Member
// des Screens sind deshalb modul-intern statt `private` (SE-0169: `private` ist datei-scoped) —
// dasselbe Muster wie bei `TVAddSourceFormScreen`/`ImportProgressScreen`.
extension CredentialPairingScanView {
    @ViewBuilder
    var scanningContent: some View {
        switch cameraAvailability {
        case nil:
            ScannerStatusCard(symbol: "camera", showsSpinner: true, title: "Kamera wird vorbereitet") {
                EmptyView()
            }
        case .ready:
            viewfinder
        case .unsupportedHardware:
            // O4: kein AVFoundation-Fallback — klarer Verweis auf den B-517-Weg.
            unsupportedScannerView
        case .permissionDenied:
            permissionDeniedView
        }
    }

    /// B-570: Sucher als gerahmtes Fenster mit Eckwinkeln, darüber der Titel, darunter die
    /// Anleitung — statt eines randlos eingehängten System-Suchers ohne jede Erklärung.
    /// Das Kamerabild selbst bleibt UNVERFÄLSCHT (kein Tint/Overlay darüber), damit die
    /// QR-Erkennung zuverlässig bleibt.
    var viewfinder: some View {
        VStack(spacing: Spacing.s24) {
            Text("Code auf dem Apple TV scannen")
                .font(TextRole.rowTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .multilineTextAlignment(.center)

            QRScannerRepresentable(onScan: handleScan) { _ in
                // M6: `startScanning()` ist fehlgeschlagen (z. B. Kamera durch eine andere App
                // belegt) — vorher wurde das still verworfen (`try?`).
                phase = .failed(String(localized: "Kamera konnte nicht gestartet werden. Bitte erneut versuchen."))
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous))
            .overlay {
                ScannerFrameOverlay(
                    cornerLength: 34,
                    lineWidth: 5,
                    color: .white
                )
                .padding(Spacing.s12)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
                    .strokeBorder(DesignTokens.primaryText(for: colorScheme).opacity(0.12))
            }
            .frame(maxWidth: StatePanelMetrics.readingWidth)
            .accessibilityLabel(Text("Kamerasucher"))
            .accessibilityHint(Text("Richte die Kamera auf den QR-Code auf dem Fernseher."))

            Text(
                """
                Öffne auf dem Apple TV „Quelle hinzufügen“ → „Vom iPhone übertragen“ oder in „Metadaten“ die \
                Karte „MDBList“ und richte die Kamera auf den Code.
                """
            )
                .font(TextRole.description.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .frame(maxWidth: StatePanelMetrics.readingWidth)
        }
        .padding(.horizontal, Spacing.s24)
        .padding(.vertical, Spacing.s20)
    }

    var unsupportedScannerView: some View {
        ScannerStatusCard(
            symbol: "qrcode.viewfinder",
            symbolColor: DesignTokens.secondaryText(for: colorScheme),
            title: "Scannen wird nicht unterstützt",
            message: String(localized: "Bitte die Zugangsdaten stattdessen direkt auf der Apple TV eingeben.")
        ) { EmptyView() }
    }

    /// W1: eigener Hinweis für eine VERWEIGERTE Kamera-Berechtigung — vorher nicht von „Hardware
    /// nicht unterstützt" unterscheidbar. `UIApplication.openSettingsURLString` ist die einzig
    /// dokumentierte Konstante für den Sprung in die App-Einstellungen; der Sprung selbst läuft
    /// über SwiftUIs `openURL`-Environment-Action statt `UIApplication.shared.open(...)`.
    var permissionDeniedView: some View {
        ScannerStatusCard(
            symbol: "camera.fill",
            title: "Kamerazugriff nicht erlaubt",
            message: String(localized: "Bitte den Kamerazugriff für LuminaTV in den Einstellungen erlauben.")
        ) {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                DialogButtonLabel(title: "Einstellungen öffnen")
            }
            .dialogButtonStyle(onCard: true)
        }
    }
}
