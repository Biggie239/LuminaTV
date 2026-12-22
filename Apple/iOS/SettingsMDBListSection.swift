import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// **„Wertungen“** — Abschnitt in der „Mediathek“ direkt unter „Metadaten“ (B-909 PR 2, Plan 8.1):
/// eine Zeile „MDBList“ mit dem Zustand rechts. Sie öffnet `MDBListSettingsPage`; das Ziel hängt wie bei den
/// anderen Seiten am `Form` der umgebenden Seite (B-412), diese Zeile trägt nur das Binding.
///
/// Der Zustand kommt aus dem einen `MDBListService` der App (Umgebung) und wird beim Erscheinen gelesen —
/// ohne Netzkontakt. Ohne Dienst (Container noch nicht geladen) zeigt die Zeile „Nicht verbunden“.
struct SettingsMDBListSection: View {
    @Binding var isShowingPage: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mdblistService) private var service
    /// Ein anderer Schlüssel (auch über iCloud eingetroffen) ändert den Zustand — die Zeile folgt ihm.
    @AppStorage(MDBListKeyConfiguration.keyGenerationKey) private var keyGeneration = 0
    @State private var status = MDBListConnectionStatus.notConnected

    var body: some View {
        Section {
            Button {
                isShowingPage = true
            } label: {
                HStack(spacing: Spacing.s12) {
                    Text("MDBList")
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    Spacer(minLength: 12)
                    valueText
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: ControlMetrics.phone.minTarget.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("MDBList"))
            .accessibilityValue(valueText)
        } header: {
            Text("Wertungen")
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .task(id: keyGeneration) {
            guard let service else {
                status = .unavailable // Testmodus ohne Vorschau-Dienst (nur DEBUG): nicht verfügbar
                return
            }
            await service.reconcile()
            status = await service.status()
        }
    }

    private var valueText: Text {
        switch MDBListSettingsPresentation.overviewValue(for: status) {
        case .notConnected: Text("Nicht verbunden")
        case .account(let name): Text(verbatim: name)
        case .connected: Text("Verbunden")
        case .rejected: Text("Schlüssel abgelehnt")
        case .unavailable: Text("Nicht verfügbar")
        }
    }
}
