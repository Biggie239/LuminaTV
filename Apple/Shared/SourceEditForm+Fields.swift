import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Formular-Feld-Sektionen für `SourceEditView` (M3U/Xtream-Eingaben + Verbindungstest-UI,
/// B-112) — ausgelagert aus `SourceEditView.swift`, damit weder Datei noch Struct-Body zu groß
/// werden (T-006). Rein strukturelle Aufteilung, keine Verhaltensänderung.
extension SourceEditView {
    var m3uSection: some View {
        Section("Playlist") {
            TextField("URL (https://…)", text: $playlistURL)
                .accessibilityLabel(Text("Playlist-URL"))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()

            if SourceFormLogic.isPlainHTTPAddress(playlistURL) {
                plainHTTPWarning
            }

            // B-905 PR 6d: Altfeld, Probe, Herkunftszeile und Hinweis nur, solange die Liste eigener
            // EPG-Quellen nicht angeboten wird (`SourceFormLogic.showsLegacyEPGField`).
            if SourceFormLogic.showsLegacyEPGField(epgSourcesOffered: epgSourcesOffered) {
                TextField("XMLTV-Adresse (optional)", text: $epgOverrideURL)
                    .accessibilityLabel(Text("Eigene XMLTV-Adresse"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .autocorrectionDisabled()

                if let epgProbeOutcome, epgProbeOutcome != .skipped {
                    Text(epgProbeText(epgProbeOutcome))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text(epgProbeText(epgProbeOutcome)))
                }

                // Herkunft NUR im Bearbeiten-Modus zeichnen. Beim Anlegen gibt es
                // noch keine Quelle, also weder Marker noch gespeicherte Herkunft — die Zeile sagte
                // dort dauerhaft „Kein Programm verfügbar", obwohl B-733 nach dem ersten Import sehr
                // wohl Kopfadresse oder Ableitung nutzen kann. Dieselbe Klasse Falschaussage wie der
                // Lade-Flash, den die Runden davor auf beiden Plattformen ausgeräumt haben: lieber
                // nichts sagen als etwas Unwahres.
                if isEditingExistingSource {
                    LabeledContent("Programmführer") {
                        Text(LocalizedStringKey(epgOriginStatus.statusWord))
                    }
                    .accessibilityElement(children: .combine)
                }

                if isEditingExistingSource, epgOriginStatus == .customAddressMissingOnDevice {
                    Text(epgMissingOnDeviceHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text(epgMissingOnDeviceHint))
                }
            }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    var xtreamSection: some View {
        Section("Xtream-Zugangsdaten") {
            TextField("Server-URL (https://host:port)", text: $serverURL)
                .accessibilityLabel(Text("Server-URL"))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()

            if SourceFormLogic.isPlainHTTPAddress(serverURL) {
                plainHTTPWarning
            }

            TextField("Benutzername", text: $username)
                .accessibilityLabel(Text("Benutzername"))
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()

            SecureField("Passwort", text: $password)
                .accessibilityLabel(Text("Passwort"))
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// Prüft Xtream-Login bzw. Playlist-Abruf, bevor gespeichert wird. Das Ergebnis ist rein
    /// informativ — „Sichern" bleibt unabhängig.
    var connectionTestSection: some View {
        Section {
            switch testState {
            case .idle:
                EmptyView()
            case .testing:
                HStack(spacing: Spacing.s8) {
                    ProgressView()
                    Text("Verbindung wird geprüft…")
                        #if os(tvOS)
                        .foregroundStyle(.secondary)
                        #else
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        #endif
                }
                .accessibilityElement(children: .combine)
            case .done(let outcome):
                testResultRow(outcome)
            }

            Button(action: testConnection) {
                SettingsActionRowLabel(title: "Verbindung testen", leadingSymbol: "network")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .disabled(!isFormValid || isSaving || testState == .testing)
            .accessibilityLabel(Text("Verbindung zur Quelle testen"))
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    @ViewBuilder
    func testResultRow(_ outcome: ConnectionTestOutcome) -> some View {
        switch outcome {
        case .success(let channelCount):
            Label {
                Text(successText(channelCount: channelCount))
                    #if !os(tvOS)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    #endif
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(connectionSuccessIconColor)
            }
            .accessibilityLabel(Text("Verbindungstest erfolgreich"))
        case .rejected, .expired, .loginNotAccepted, .unreachable, .badResponse, .invalidInput:
            Label {
                Text(failureText(outcome))
                    #if !os(tvOS)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    #endif
            } icon: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(connectionFailureIconColor)
            }
            .accessibilityLabel(Text("Verbindungstest fehlgeschlagen: \(String(failureText(outcome)))"))
        }
    }

    private var connectionSuccessIconColor: Color {
        #if os(tvOS)
        .green
        #else
        DesignTokens.secondaryText(for: colorScheme)
        #endif
    }

    private var connectionFailureIconColor: Color {
        #if os(tvOS)
        .red
        #else
        DesignTokens.statusRed(for: colorScheme)
        #endif
    }

    func successText(channelCount: Int?) -> String {
        guard let channelCount else { return String(localized: "Verbindung erfolgreich.") }
        return CountedText.connectionSucceeded(channelCount)
    }

    var epgMissingOnDeviceHint: String {
        #if os(tvOS)
        String(localized: String.LocalizationValue(EPGMissingOnDeviceHint.tvOS))
        #else
        String(localized: String.LocalizationValue(EPGMissingOnDeviceHint.iOS))
        #endif
    }

    /// B-767: Hinweis unter dem URL-Feld, sobald die eingegebene Adresse mit `http://` beginnt —
    /// Muster identisch zur `epgProbeText`-Fußnote darüber. `lock.open` trägt den Zustand
    /// zusätzlich zum Text, damit er nicht ausschließlich über Farbe vermittelt wird.
    var plainHTTPWarning: some View {
        Label {
            Text(plainHTTPWarningText)
        } icon: {
            Image(systemName: "lock.open")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text(plainHTTPWarningText))
    }

    var plainHTTPWarningText: String {
        String(localized: "Unverschlüsselte Verbindung. Zugangsdaten werden im Klartext übertragen.")
    }

    func epgProbeText(_ outcome: EPGAddressProbeOutcome) -> String {
        switch outcome {
        case .skipped:
            return ""
        case .reachable:
            return String(localized: "Die eigene XMLTV-Adresse ist erreichbar.")
        case .unreachable:
            return String(localized: "Die eigene XMLTV-Adresse ist derzeit nicht erreichbar. Die Quelle wird trotzdem gespeichert.")
        case .invalidInput:
            return String(localized: "Die eigene XMLTV-Adresse ist ungültig.")
        case .insecureRedirect:
            // Nur die Probe der Quellen-Liste (B-905 PR 6c) liefert das; `live` dieses Formulars nie.
            return String(localized: "Die Adresse leitet auf eine unverschlüsselte Verbindung um und wird nicht geladen.")
        }
    }

    func failureText(_ outcome: ConnectionTestOutcome) -> String {
        switch outcome {
        case .success:
            return ""
        case .rejected:
            return String(localized: "Der Anbieter hat die Zugangsdaten abgelehnt.")
        case .expired:
            return String(localized: "Der Zugang ist laut Anbieter abgelaufen.")
        case .loginNotAccepted:
            return String(localized: """
                Der Anbieter hat die Anmeldung nicht angenommen. Prüfe Benutzername, Passwort und Adresse \
                oder frage beim Anbieter nach, ob dein Zugang aktiv ist.
                """)
        case .unreachable:
            return String(localized: "Quelle nicht erreichbar.")
        case .badResponse:
            return String(localized: "Die Antwort der Quelle konnte nicht gelesen werden.")
        case .invalidInput:
            return String(localized: "Ungültige Eingaben.")
        }
    }
}
