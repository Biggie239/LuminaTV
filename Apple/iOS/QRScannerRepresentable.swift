import SwiftUI
import VisionKit
import AVFoundation

/// Dünne `UIViewControllerRepresentable`-Hülle um VisionKits `DataScannerViewController` (B-520,
/// Task 8) — dokumentierte, technisch notwendige UIKit-/Kamera-Ausnahme. Liefert nur
/// den rohen QR-Payload-String an `onScan`; Dekodierung/Fehlerbehandlung liegt beim Aufrufer
/// (`CredentialPairingScanView`).
struct QRScannerRepresentable: UIViewControllerRepresentable {
    /// W1-Fix: vorher faltete `isSupported` HARDWARE und BERECHTIGUNG in ein einziges Flag
    /// (`DataScannerViewController.isSupported && .isAvailable`) — `.isAvailable` wird laut Apple
    /// aber bereits NICHT verfügbar, solange die Kamera-Berechtigung noch nicht erteilt ist. Damit
    /// meldete eine VERWEIGERTE Kamera „Gerät nicht unterstützt" (sachlich falsch). Die drei Fälle
    /// sind jetzt getrennt: `.ready` baut den Scanner auf, `.unsupportedHardware` verweist auf die
    /// manuelle Eingabe (B-517, O4, unverändert kein AVFoundation-Fallback, YAGNI), und
    /// `.permissionDenied` zeigt einen eigenen Hinweis mit Verweis auf die Einstellungen.
    enum Availability: Equatable {
        case ready
        case unsupportedHardware
        case permissionDenied
    }

    let onScan: (String) -> Void
    /// M6-Fix: `try? controller.startScanning()` verwarf einen Scan-Start-Fehler bisher still
    /// (leerer Fehlerpfad, Projektregel). Der Aufrufer bekommt ihn jetzt gemeldet.
    let onError: (Error) -> Void

    /// W1-a-Fix: der vorherige (synchrone) `currentAvailability`-Getter behandelte
    /// `.notDetermined` wie `.ready` — mit der Annahme, `DataScannerViewController.startScanning()`
    /// löse den System-Berechtigungs-Prompt selbst aus. Das stimmt NICHT: `startScanning()` wirft
    /// bei `.notDetermined`, statt zu prompten — die Nutzerin landete beim allerersten Aufruf in
    /// einer Sackgasse, OHNE je den Dialog zu sehen. Dieser `async`-Ersatz fragt bei
    /// `.notDetermined` explizit über `AVCaptureDevice.requestAccess(for:)` an und wartet auf die
    /// Antwort, bevor er `.ready`/`.permissionDenied` liefert. Der Aufrufer legt das Ergebnis in
    /// `@State` ab (statt es wie vorher synchron im `body` zu lesen) — sonst rendert eine Antwort
    /// auf den Prompt („Nicht erlauben") nichts neu nach (schwarzer Sucher, kein Hinweis).
    static func resolveAvailability() async -> Availability {
        guard DataScannerViewController.isSupported else { return .unsupportedHardware }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted ? .ready : .permissionDenied
        case .denied, .restricted:
            return .permissionDenied
        case .authorized:
            return .ready
        @unknown default:
            return .ready
        }
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: false,
            isGuidanceEnabled: true,
            isHighlightingEnabled: false
        )
        controller.delegate = context.coordinator
        do {
            try controller.startScanning()
        } catch {
            // M6: nicht mehr `try?` — der Fehler geht an den Aufrufer. `Task { @MainActor in }`
            // statt eines direkten Aufrufs, da `makeUIViewController` mitten in einem SwiftUI-
            // Update-Zyklus läuft; State-Mutationen des Aufrufers sollen erst danach greifen.
            let onError = onError
            Task { @MainActor in onError(error) }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    /// B-571: Kamerasitzung EXPLIZIT beenden, sobald die View verschwindet. Ohne dieses
    /// `dismantle` lief die Erkennung bis zur Deallokation des Controllers weiter — nach einer
    /// erfolgreichen Übertragung blieb so eine aktive Kamera zurück, statt den Flow sauber zu
    /// schließen. `stopScanning()` ist idempotent.
    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        uiViewController.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(
            _ dataScanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]
        ) {
            guard case .barcode(let barcode) = items.first, let payload = barcode.payloadStringValue else { return }
            onScan(payload)
        }
    }
}
