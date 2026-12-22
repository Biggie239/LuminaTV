import SwiftUI
import IPTVModels
import IPTVPairing
import IPTVDesignSystem

extension CredentialPairingSendDraftView {
    @ViewBuilder
    var content: some View {
        switch phase {
        case .connecting:
            ProgressView("Verbinde mit \(String(info.serviceName))…")
                .tint(DesignTokens.primaryText(for: colorScheme))
                .frame(maxWidth: .infinity, minHeight: 220) // raster-ausnahme: Platz für den Ladekreisel wie die Schlüssel-Sendeseite
        case .choosing(let acceptedKinds):
            choosingForm(acceptedKinds: acceptedKinds)
        case .sending:
            ProgressView("Wird sicher übertragen…")
                .tint(DesignTokens.primaryText(for: colorScheme))
                .frame(maxWidth: .infinity, minHeight: 220) // raster-ausnahme: wie oben
        case .done:
            CredentialPairingSendOutcomeCard(
                title: Text("Übertragen."),
                detail: Text("Die Zugangsdaten liegen jetzt verschlüsselt auf deinem Apple TV."),
                image: "checkmark.circle.fill",
                tint: DesignTokens.primaryText(for: colorScheme)
            )
        case .declined:
            CredentialPairingSendOutcomeCard(
                title: Text("Übertragung abgebrochen."),
                detail: Text("Du kannst zur vorherigen Seite zurückkehren und es erneut versuchen."),
                image: "xmark.circle",
                tint: DesignTokens.secondaryText(for: colorScheme)
            )
        case .failed(let message):
            CredentialPairingSendOutcomeCard(
                title: Text("Übertragung fehlgeschlagen"),
                detail: Text(verbatim: message),
                image: "exclamationmark.triangle.fill",
                tint: DesignTokens.statusRed(for: colorScheme)
            )
        }
    }

    // MARK: - CINÉ-Formular

    @ViewBuilder
    func choosingForm(acceptedKinds: Set<PairingDraftKind>) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s20) {
            transferIntro
            sourceSection(acceptedKinds: acceptedKinds)
            VStack(spacing: Spacing.s12) {
                // E8, N2: beide Knöpfe neutral, gleich groß, untereinander in voller Breite; Reihenfolge wie bisher.
                Button {
                    submitDecision(acceptedKinds: acceptedKinds)
                } label: {
                    DialogButtonLabel(title: "An Apple TV senden")
                }
                // B-605: matte, aber lesbare Fläche statt Abblenden des GESAMTEN Knopfes — jetzt im Stil selbst.
                .dialogButtonStyle()
                .disabled(!canSubmit(acceptedKinds: acceptedKinds))

                Button(role: .cancel) {
                    pendingConfirmation?.resume(with: nil)
                } label: {
                    DialogButtonLabel(title: "Abbrechen")
                }
                .dialogButtonStyle()
            }
        }
        // Verschwindet die Quelle aus dem Query, wird die verwaiste Auswahl zurückgesetzt.
        .onChange(of: matchingSources(acceptedKinds: acceptedKinds).map(\.id)) { _, ids in
            if let selectedExistingSourceID, !ids.contains(selectedExistingSourceID) {
                self.selectedExistingSourceID = nil
            }
        }
        .onAppear {
            applyInitialSourceSelection(acceptedKinds: acceptedKinds)
        }
        .task(id: selectedExistingSourceID) {
            refreshSelectedSourceSecretAvailability(acceptedKinds: acceptedKinds)
        }
    }

    @ViewBuilder
    func sourceSection(acceptedKinds: Set<PairingDraftKind>) -> some View {
        let matching = matchingSources(acceptedKinds: acceptedKinds)
        VStack(alignment: .leading, spacing: Spacing.s20) {
            if !matching.isEmpty {
                Text("Bestandsquelle wählen")
                    .font(.headline)
                VStack(spacing: Spacing.s12) {
                    sourceChoice(
                        title: "Manuell eingeben",
                        systemImage: "square.and.pencil",
                        isSelected: selectedExistingSourceID == nil
                    ) {
                        selectedExistingSourceID = nil
                    }
                    ForEach(matching, id: \.id) { source in
                        sourceChoice(
                            title: source.displayName,
                            systemImage: Self.sourceSymbol(for: source.kind),
                            isSelected: selectedExistingSourceID == source.id
                        ) {
                            selectedExistingSourceID = source.id
                        }
                    }
                    if selectedExistingSourceID != nil, !selectedSourceSecretAvailable {
                        // Fehler: Zeichen in Statusrot, Text neutral (Statusrot als Text trägt dunkel auf Flächen nicht).
                        Label {
                            Text("Zugangsdaten auf diesem iPhone nicht verfügbar.")
                                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
                        }
                        .font(.footnote)
                    }
                }
            }
            if selectedExistingSourceID == nil {
                manualEntrySection(acceptedKinds: acceptedKinds)
            }
        }
    }

    @ViewBuilder
    func manualEntrySection(acceptedKinds: Set<PairingDraftKind>) -> some View {
        leinwandCard {
            VStack(alignment: .leading, spacing: Spacing.s12) {
                Text("Zugangsdaten eingeben")
                    .font(.headline)
                if acceptedKinds.count > 1 {
                    Picker("Quelltyp", selection: $manualKindSelection) {
                        Text("M3U-Playlist").tag(SourceKind.m3uURL)
                        Text("Xtream").tag(SourceKind.xtream)
                    }
                }
                TextField("Anzeigename", text: $manualDisplayName)
                    .textFieldStyle(.roundedBorder)
                switch effectiveManualKind(acceptedKinds: acceptedKinds) {
                case .m3uURL:
                    TextField("Playlist-URL", text: $manualPlaylistURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    TextField("XMLTV-Adresse (optional)", text: $manualEPGOverrideURL)
                        .accessibilityLabel(Text("Eigene XMLTV-Adresse"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                case .xtream:
                    TextField("Server-URL", text: $manualServerURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    TextField("Benutzername", text: $manualUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    SecureField("Passwort", text: $manualPassword)
                        .textFieldStyle(.roundedBorder)
                case .stalker:
                    EmptyView()
                }
            }
        }
    }

    var transferIntro: some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text("Quelle auswählen")
                .font(.title3.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text("Die Zugangsdaten werden verschlüsselt und nur im lokalen Netzwerk an dein Apple TV gesendet.")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func sourceChoice(
        title: String,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.s16) {
                Image(systemName: systemImage)
                    .font(.title3)
                    // E8 (A10): das vordere Zeichen bleibt sekundär; die Auswahl zeigt der Haken rechts.
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .frame(width: Spacing.s24)
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer(minLength: 12)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(
                        isSelected
                            ? DesignTokens.primaryText(for: colorScheme)
                            : DesignTokens.secondaryText(for: colorScheme)
                    )
                    .accessibilityHidden(true)
            }
            .padding(Spacing.s16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? DesignTokens.chipFill(for: colorScheme)
                    : DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text("Nicht ausgewählt"))
    }

    func leinwandCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(Spacing.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.elevatedBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: Radius.touch.surface, style: .continuous)
            )
    }

    static func sourceSymbol(for kind: SourceKind) -> String {
        switch kind {
        case .m3uURL: "list.bullet.rectangle"
        case .xtream: "rectangle.stack"
        case .stalker: "antenna.radiowaves.left.and.right"
        }
    }
}
