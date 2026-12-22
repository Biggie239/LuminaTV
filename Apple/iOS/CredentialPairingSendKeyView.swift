import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVPairing
import IPTVSync

/// iPhone-Sendeseite der **Schlüssel-Sitzung** (B-909 PR 4, QR-Fassung 3, Art `.mdblistKey`) — Gegenstück zu
/// `CredentialPairingSendDraftView` für Quellen. Der Apple TV fordert genau eine Art an: den MDBList-Schlüssel.
///
/// - **Das iPhone ist verbunden:** Es sendet den gespeicherten Schlüssel nach einer Bestätigung („An Apple TV
///   senden“). Ein Schlüssel, den MDBList nicht mehr annimmt, wird nicht weitergereicht
///   (`MDBListService.storedKeyForTransfer`).
/// - **Sonst:** Der Schlüssel wird hier eingetippt; das iPhone speichert ihn nicht (der Apple TV prüft und
///   speichert ihn selbst).
///
/// **M7:** Der Schlüssel bleibt nie länger als nötig in einem Zustand. Für den gespeicherten Schlüssel hält die
///   Ansicht nur ein `Bool`; das Eingabefeld wird beim Senden und beim Verlassen geleert. Verschlüsselung,
///   Sitzungsbindung und Bestätigung am iPhone sind die der Quellen-Sitzung (`SenderCoordinator.runDraft`).
struct CredentialPairingSendKeyView: View {
    let info: QRHandshakeInfo
    /// Wird nach erfolgreicher Übertragung statt des eigenen `dismiss()` aufgerufen (B-571): Der Scanner schließt
    /// sich selbst und mit ihm die ganze Strecke.
    var onFinished: (() -> Void)?

    enum Phase: Equatable {
        case connecting
        /// - Parameter offer: Kontoname und opaker Nachweis des gespeicherten Schlüssels aus **einer** Lesung
        ///   (`MDBListService.transferOffer`); `nil`, wenn kein sendbarer Schlüssel gespeichert ist.
        case choosing(offer: MDBListService.TransferOffer?)
        case sending
        case done
        case declined
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mdblistService) private var service
    /// B-953: Sendestelle prüft das Tor „Quellen“ (`PairingSendPermission`).
    @Environment(ParentalControlModel.self) private var parentalControl

    @State private var phase: Phase = .connecting
    @State private var pendingConfirmation: DraftConfirmationCancellation?
    @State private var typedKey = ""
    /// Kennung des laufenden Bestätigungsvorgangs: Anzeige, Absenden und Fehlerstatus schreiben nur,
    /// solange ihre Kennung die aktuelle ist; Verlassen und neue Bestätigung setzen sie neu.
    @State private var confirmationID: UUID?

    var body: some View {
        // Rahmen, Titel und Lesemaß: `CredentialPairingSendPage` (E8b, V4).
        CredentialPairingSendPage { content }
        .task { await send() }
        .task(id: phase) {
            guard case .done = phase else { return }
            await DelayedFinish.run(
                after: .seconds(1.5), isCurrent: { phase == .done },
                action: { if let onFinished { onFinished() } else { dismiss() } }
            )
        }
        .onDisappear {
            typedKey = ""
            confirmationID = nil
        }
    }

    // MARK: - Darstellung

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .connecting:
            ProgressView("Verbinde mit \(String(info.serviceName))…")
                .tint(DesignTokens.primaryText(for: colorScheme))
                .frame(maxWidth: .infinity, minHeight: 220) // raster-ausnahme: Platz für den Ladekreisel wie die Quellen-Sendeseite
        case .choosing(let offer):
            choosingForm(offer: offer)
        case .sending:
            ProgressView("Wird sicher übertragen…")
                .tint(DesignTokens.primaryText(for: colorScheme))
                .frame(maxWidth: .infinity, minHeight: 220) // raster-ausnahme: wie oben
        case .done:
            CredentialPairingSendOutcomeCard(
                title: Text("Übertragen."),
                detail: Text("Das Apple TV prüft den Schlüssel jetzt bei MDBList."),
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

    private func choosingForm(offer: MDBListService.TransferOffer?) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s20) {
            introText(offer: offer)
            if offer == nil {
                SecureField("MDBList-Schlüssel", text: $typedKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { submit(usesStoredKey: false) }
            }
            VStack(spacing: Spacing.s12) {
                let canSend = offer != nil || MDBListKeyConfiguration.normalizedKey(typedKey) != nil
                // E8, N2: beide Knöpfe neutral, gleich groß, untereinander in voller Breite; Reihenfolge wie bisher.
                Button {
                    submit(usesStoredKey: offer != nil)
                } label: {
                    DialogButtonLabel(title: "An Apple TV senden")
                }
                .dialogButtonStyle()
                .disabled(!canSend)

                Button(role: .cancel) {
                    pendingConfirmation?.resume(with: nil)
                } label: {
                    DialogButtonLabel(title: "Abbrechen")
                }
                .dialogButtonStyle()
            }
        }
    }

    private func introText(offer: MDBListService.TransferOffer?) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
                Text("MDBList-Schlüssel senden")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                if let offer {
                    Text("Dein gespeicherter MDBList-Schlüssel wird verschlüsselt und nur im lokalen Netzwerk an dein Apple TV gesendet.")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                    if let account = offer.username, !account.isEmpty {
                        Label("Verbunden als \(String(account))", systemImage: "checkmark.circle")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    }
                } else {
                    Text(
                        """
                        Gib deinen MDBList-Schlüssel ein. Er wird verschlüsselt und nur im lokalen Netzwerk an dein \
                        Apple TV gesendet. Dieses iPhone speichert ihn nicht.
                        """
                    )
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
    }

    // MARK: - Ablauf

    /// Wartet auf die Entscheidung am iPhone, reagiert aber auch auf eine Cancellation (Ansicht verlassen).
    /// Das Angebot (Kontoname + Nachweis) kommt aus **einer** Lesung; die Anzeige wird nur gesetzt, solange dieser
    /// Vorgang noch der aktuelle und nicht abgebrochen ist. Ein Abbruch löst den Halter mit `CancellationError`,
    /// und `resume` greift höchstens einmal (`DraftConfirmationCancellation`).
    private func waitForDecision() async throws -> PairingDraftPayload? {
        let id = UUID()
        confirmationID = id
        let offer = await service?.transferOffer()
        try Task.checkCancellation()
        guard confirmationID == id else { throw CancellationError() }
        let cancellation = DraftConfirmationCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PairingDraftPayload?, Error>) in
                phase = .choosing(offer: offer)
                pendingConfirmation = cancellation
                cancellation.register(continuation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Bestätigen: Der gespeicherte Schlüssel geht nur hinaus, wenn er der **angezeigte** ist (Nachweis, im Dienst
    /// verglichen). Wechsel oder Entfernen zwischen Anzeige und Bestätigung → keine Nutzlast, neue Bestätigung mit
    /// dem neuen Angebot. Der Rücklauf schreibt nur, solange sein Bestätigungsvorgang noch der aktuelle ist.
    private func submit(usesStoredKey: Bool) {
        guard case .choosing(let offer) = phase, let id = confirmationID else { return }
        let typed = typedKey
        phase = .sending
        typedKey = ""
        let service = service
        Task {
            // M7: Die Nutzlast entsteht hier, wird sofort weitergereicht und danach fallen gelassen.
            let decision = await MDBListKeyTransfer.decide(
                usesStoredKey: usesStoredKey, proof: offer?.proof, typedKey: typed,
                storedKey: { await service?.storedKeyForTransfer(matching: $0) },
                currentOffer: { await service?.transferOffer() }
            )
            guard confirmationID == id, case .sending = phase else { return }
            switch decision {
            case .send(let payload):
                // B-953: Sperrte das Tor während der Prüfung, geht der Schlüssel nicht hinaus.
                guard PairingSendPermission.permitsSend(parentalControl.gate(for: .sourceManagement)) else {
                    phase = .declined
                    pendingConfirmation?.resume(with: nil)
                    return
                }
                pendingConfirmation?.resume(with: payload)
            case .reconfirm(let newOffer):
                phase = .choosing(offer: newOffer)
            case .failed:
                phase = .failed(String(localized: "Zugangsdaten konnten nicht geladen werden. Bitte erneut versuchen."))
                pendingConfirmation?.resume(with: nil)
            }
        }
    }

    private func send() async {
        do {
            let channel = try await PairingTimeout.run(seconds: 20) {
                try await NetworkPairingTransport().connect(to: info)
            }
            let outcome = try await SenderCoordinator.runDraft(
                info: info, channel: channel, handoffGate: PairingSendPermission.handoffGate(parentalControl)
            ) { _ in
                try await waitForDecision()
            }
            guard !Task.isCancelled else { return }
            switch outcome {
            case .sent:
                phase = .done
            case .declined:
                // Eine bereits gesetzte Fehlermeldung nicht überschreiben.
                if case .failed = phase {} else { phase = .declined }
            case .expired:
                phase = .failed(String(localized: "Code abgelaufen — auf der Apple TV neu anzeigen und erneut scannen."))
            case .unsupportedRequest:
                phase = .failed(String(localized: "LuminaTV auf beiden Geräten aktualisieren."))
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(CredentialPairingScanView.failureMessage(for: error)
                ?? String(localized: "Übertragung fehlgeschlagen. Bitte erneut versuchen."))
        }
    }
}
