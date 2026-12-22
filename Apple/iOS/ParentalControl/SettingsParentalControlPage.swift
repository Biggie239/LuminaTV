import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Einstellungsseite „Jugendschutz"** (B-876 PR 4, iPhone und iPad).
///
/// - **Die Seite verlangt immer die PIN**, auch bei offener Sitzung: `isVerified` gilt nur für diesen
///   Aufenthalt auf der Seite (der `@State` stirbt mit ihr) und nur, solange die Sitzung offen bleibt
///   (der Hintergrund sperrt wieder).
/// - Ohne PIN gibt es nichts zu verlangen; die Seite bietet das Einrichten an — nur, wenn das Gerät
///   einen Gerätecode hat (sonst ließe sich die PIN über „PIN vergessen?" ohne jedes Wissen ersetzen).
/// - Beim Entfernen der PIN bleibt die Sperrliste stehen.
/// - **Seit B-906 PR D** stehen hier nur PIN, die beiden Schalter und „Sperren verwalten"; die Verwaltung
///   (erkannte und gesperrte Kategorien, gesperrte Sender) liegt auf der Seite „Inhalt".
struct SettingsParentalControlPage: View {
    @Environment(ParentalControlModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    @State private var isVerified = false
    @State private var sheetMode: ParentalPINMode?
    @State private var passcodeIsSet: Bool?
    @State private var saveFailed = false
    @State private var showsContentOverview = false

    private var isOpen: Bool {
        model.session == .noPIN || (isVerified && model.session == .unlocked)
    }

    var body: some View {
        SettingsPageScaffold(title: "Jugendschutz") {
            if !model.isLoaded {
                Section { ProgressView().frame(maxWidth: .infinity) }
                    .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            } else if model.session == .unavailable {
                unavailableSection
            } else if !isOpen {
                lockedSection
            } else {
                pinSection
                lockSwitchesSection
                manageLocksSection
            }
        }
        .sheet(item: $sheetMode) { mode in
            ParentalPINSheet(mode: mode) { completed in
                if completed { isVerified = true }
            }
        }
        .navigationDestination(isPresented: $showsContentOverview) {
            ContentOverviewPage(entry: .parentalControl)
        }
        .task {
            passcodeIsSet = await model.devicePasscodeIsSet()
            // Mit PIN öffnet sich die Eingabe von selbst; ohne sie bleibt die Seite geschlossen,
            // aber mit einem Knopf („PIN eingeben").
            if model.hasPIN, !isVerified, model.session != .unavailable { sheetMode = .unlock }
        }
        .onChange(of: model.session) { _, session in
            if session != .unlocked {
                isVerified = false
                // Die Seite „Inhalt" verbirgt Gesperrtes schon selbst; hier wird sie zusätzlich zurückgenommen,
                // damit nach einer erneuten PIN-Eingabe der Seite nichts von selbst wieder aufgeht.
                showsContentOverview = false
            }
        }
    }

    // MARK: - Zustände ohne Zugang

    private var lockedSection: some View {
        Section {
            rowButton("PIN eingeben") { sheetMode = .unlock }
        } header: {
            Text("Jugendschutz")
        } footer: {
            Text("Gib deine Jugendschutz-PIN ein, um diese Seite zu öffnen. Das gilt auch, wenn die App schon entsperrt ist.")
                .font(.footnote)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    private var unavailableSection: some View {
        Section {
            rowButton("Erneut versuchen") { Task { await model.load() } }
            rowButton("PIN vergessen?") { sheetMode = .forgot }
        } header: {
            Text("Jugendschutz")
        } footer: {
            Text("Der Schlüsselbund antwortet gerade nicht. Zur Sicherheit bleibt die Seite gesperrt.")
                .font(.footnote)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// Textzeile als Knopf: Beschriftung und Trefferfläche liegen **im** Label (`SettingsActionRowLabel`, wie bei
    /// „Lokal löschen…"), damit die ganze Zeile antwortet (Mindesthöhe 44 pt). Gesperrt: Text tertiär (E8b).
    private func rowButton(
        _ title: LocalizedStringKey, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            SettingsActionRowLabel(title: title)
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
    }

    // MARK: - PIN

    private var pinSection: some View {
        Section {
            if model.session == .noPIN {
                rowButton("PIN einrichten…") { sheetMode = .setUp }
                    .disabled(passcodeIsSet != true)
            } else {
                // Neutrales Zeichen vorn, damit die Titel der Gruppe mit „PIN entfernen…“ fluchten
                // (Nutzerentscheid 2026-12-06, R10a-4).
                Button { sheetMode = .change } label: {
                    SettingsActionRowLabel(title: "PIN ändern…", leadingSymbol: "lock.rotation")
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
                Button(role: .destructive) { sheetMode = .remove } label: {
                    SettingsActionRowLabel(title: "PIN entfernen…", leadingSymbol: "lock.slash", isDestructive: true)
                }
                .leinwandFocusableButtonStyle()
                .settingsActionRowInsets()
            }
        } header: {
            Text("PIN")
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                if model.session == .noPIN, passcodeIsSet == false {
                    Text("Zum Einrichten braucht dieses Gerät einen Gerätecode. Lege ihn in den iOS-Einstellungen unter „Face ID & Code“ fest.")
                }
                Text("Die PIN und die Sperren gelten nur auf diesem Gerät und müssen auf jedem Gerät eingerichtet werden.")
                Text("Wer den Gerätecode dieses Geräts kennt, kann die PIN zurücksetzen.")
            }
            .font(.footnote)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    // MARK: - Schalter

    private var lockSwitchesSection: some View {
        Section {
            Toggle(
                "Erkannte Erwachsenen-Kategorien sperren",
                isOn: switchBinding(model.displaysLocksRecognizedAdult) { await model.setLocksRecognizedAdult($0) }
            )
            Toggle(
                "Quellen und Zurücksetzen sperren",
                isOn: switchBinding(model.displaysLocksSettings) { await model.setLocksSettings($0) }
            )
        } header: {
            Text("Sperren")
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                if model.lockListHealth != .ok {
                    Text("Die Sperrliste lässt sich nicht lesen oder stammt von einer neueren Version der App. Zur Sicherheit bleibt alles gesperrt.")
                }
                if saveFailed {
                    Text("Die Einstellung konnte nicht gespeichert werden.")
                }
                Text("Der Jugendschutz und die Sperren brauchen immer die PIN. Dieser Schalter sperrt zusätzlich Quellen und das Zurücksetzen der App.")
                if model.session == .noPIN {
                    Text("Richte zuerst eine PIN ein, damit Sperren greifen. Mit der PIN gehen beide Schalter automatisch an.")
                } else {
                    Text("Die Sperren greifen nur, solange eine PIN eingerichtet ist.")
                }
            }
            .font(.footnote)
        }
        .disabled(!model.canEditLockSwitches)
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    private func switchBinding(
        _ current: Bool, set: @escaping (Bool) async -> Bool
    ) -> Binding<Bool> {
        Binding(
            get: { current },
            set: { newValue in
                Task { saveFailed = await !set(newValue) }
            }
        )
    }

    // MARK: - Sperren verwalten

    /// Führt zur Seite „Inhalt": dort stehen Auge und Schloss je Kategorie, die erkannten
    /// Erwachsenen-Kategorien und die gesperrten Sender.
    private var manageLocksSection: some View {
        Section {
            Button {
                showsContentOverview = true
            } label: {
                HStack(spacing: Spacing.s12) {
                    Text("Sperren verwalten")
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: Spacing.s8)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DesignTokens.tertiaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: ControlMetrics.phone.minTarget.height)
                .contentShape(.rect)
            }
            .leinwandFocusableButtonStyle()
            .accessibilityHint(Text("Öffnet die Seite Inhalt"))
        } footer: {
            Text("Kategorien und Sender sperrst und entsperrst du auf der Seite „Inhalt“.")
                .font(.footnote)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }
}
