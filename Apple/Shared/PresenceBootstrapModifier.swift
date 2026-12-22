import SwiftData
import SwiftUI
import IPTVSync

/// Startet und beendet den Geräteabgleich (B-860, PR 2b) im Baum von `AppBootstrapView`.
///
/// - **Der Baum existiert erst nach der Reset-Freigabe** und entsteht nach einem Reset neu: Der Dienst
///   startet damit automatisch mit frischer Keychain-Lage und nie während eines Resets.
/// - **Start nur mit nutzbarem iCloud-Konto** (`.available` und bekannte Kennung). Wechselt das Konto,
///   ändert sich der Schlüssel von `task(id:)`; der Dienst beendet die alte Sitzung selbst (Tabelle
///   und Token gehören zum Konto, die Gerätekennung bleibt).
/// - **Ob iCloud-Abgleich gewünscht ist,** prüft der Dienst bei jedem Anlass selbst
///   (`CloudKitSyncPreference`) — dieser Schalter wirkt sofort, anders als beim SwiftData-Spiegel.
/// - **Vordergrund/Hintergrund** steuert die Schleifen; im Hintergrund laufen sie nicht.
/// - Der Besitzer-Schlüssel verhindert, dass der Abbau eines alten Baums die Sitzung des neuen beendet.
struct PresenceBootstrapModifier: ViewModifier {
    let container: ModelContainer
    let status: CloudKitSyncStatusStore

    @Environment(\.scenePhase) private var scenePhase
    @State private var ownerID = UUID()

    /// Anzeigename des Geräts in der Meldung an die anderen („iPhone“, „iPad“, „Apple TV“).
    private static var deviceName: String { UIDevice.current.model }

    /// `nil`, solange iCloud nicht nutzbar oder die Kennung des Kontos noch unbekannt ist.
    private var accountID: String? {
        status.accountStatus.allowsICloudSync ? status.currentAccountID : nil
    }

    func body(content: Content) -> some View {
        content
            .localNetworkConsentAlert(host: .root)
            .task(id: accountID) {
                guard let accountID else {
                    await PresenceService.shared.stop(owner: ownerID)
                    return
                }
                await PresenceService.shared.start(
                    owner: ownerID, container: container, accountID: accountID, deviceName: Self.deviceName
                )
                if scenePhase == .active { await PresenceService.shared.appBecameActive() }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: Task { await PresenceService.shared.appBecameActive() }
                case .background: Task { await PresenceService.shared.appWentBackground() }
                default: break
                }
            }
            .onDisappear {
                let owner = ownerID
                Task { await PresenceService.shared.stop(owner: owner) }
            }
    }
}

extension View {
    /// Siehe `PresenceBootstrapModifier`.
    func presenceBootstrap(container: ModelContainer, status: CloudKitSyncStatusStore) -> some View {
        modifier(PresenceBootstrapModifier(container: container, status: status))
    }
}
