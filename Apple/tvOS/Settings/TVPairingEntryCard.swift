import SwiftUI
import CoreImage.CIFilterBuiltins
import IPTVDesignSystem
import IPTVModels
import IPTVPairing

/// Eingebettete iPhone-Empfangs-Karte (B-525 Task 6, Handoff 3b/4b: „Lieber am iPhone eingeben?").
/// Rendert QR + abgeleiteten Kurz-Code und verwaltet EINE Draft-Sitzung (Pairing v2) — 1:1-Muster
/// `CredentialPairingReceiveView.runSession` (Session-Lebenszyklus `.task(id: generation)` mit
/// Generation-Guards, „Neu anzeigen" nach Ablehnung/Timeout/Verbindungsfehler), aber im Draft-Modus
/// und OHNE Vollbild-Präsentation — diese View ist ein einbettbares Kärtchen, das `TVAddSourceForm
/// Screen` (3b/4b, permanent sichtbar) und `TVDraftReceiveScreen` (3a-Fullscreen/5e) direkt in ihr
/// Layout einhängen.

/// Wird von `onReceive`-Implementierungen geworfen, wenn die Übernahme des bereits
/// entschlüsselten Drafts (Quelle anlegen, Secret schreiben, Quelle speichern) fehlschlägt.
/// `message` ist bereits sanitiert (z. B. via `SourceFormLogic.errorDescription(for:)`) — NIE das
/// Secret selbst, das zu diesem Zeitpunkt ohnehin schon verworfen ist (M7-Regel).
struct PairingApplyFailure: Error {
    let message: String
}

/// **M7-Regel** (`CredentialPairingReceiveView`): das empfangene `PairingDraftPayload.secret` bleibt
/// NIE in `@State` dieser View — `onReceive` bekommt die Payload als lokale Variable aus
/// `runSession`, verarbeitet/übernimmt sie SOFORT (der Aufrufer entscheidet, was „übernehmen" heißt:
/// Formularfelder befüllen ODER direkt in die Keychain schreiben) und diese View hält danach nur
/// noch ein payload-freies Enum-Ergebnis (`.received`/`.failed(message)`) fest.
///
/// B-525, „stiller Erfolgs-Fehlschluss": `onReceive` ist
/// `async throws` — schlägt die Übernahme fehl (Keychain-Schreibfehler etc.),
/// wirft der Aufrufer eine `PairingApplyFailure` mit bereits sanitierter Meldung. `runSession`
/// zeigt NUR bei tatsächlichem Erfolg `.received`, sonst `.failed(message)` — nie mehr
/// unbedingt „Übertragen", egal ob die Übernahme durchlief.
struct TVPairingEntryCard: View {
    /// Bestimmt, welche `PairingDraftKind`s diese Sitzung akzeptiert.
    enum Mode: Equatable {
        /// 3a-Fullscreen „Vom iPhone übertragen": iPhone entscheidet zwischen M3U/Xtream, die TV
        /// legt sich vor dem Empfang noch nicht auf einen Typ fest.
        case newSource
        /// 3b/4b eingebettete Karte: NUR dieser eine Typ — das Formular kennt seinen `SourceKind`
        /// bereits (kind-gebundene Sitzung, Handoff „permanent sichtbar").
        case sourceKind(SourceKind)
        /// B-909 PR 4: „Vom iPhone übertragen“ für den MDBList-Schlüssel (Metadaten › MDBList). Eigene
        /// QR-Fassung (`PairingProtocol.keyVersion`): Ein iPhone mit der Vorgängerfassung zeigt damit den
        /// Hinweis „LuminaTV auf beiden Geräten aktualisieren“ statt eines nie heilenden Fehlers.
        case mdblistKey

        var acceptedKinds: Set<PairingDraftKind> {
            switch self {
            case .newSource: [.m3u, .xtream]
            case .sourceKind(.m3uURL): [.m3u]
            case .sourceKind(.xtream): [.xtream]
            case .sourceKind(.stalker): [] // Unerreichbar — kein Formular bietet `.stalker` an.
            case .mdblistKey: [.mdblistKey]
            }
        }

        /// Die QR-Fassung der Sitzung: Quellen bleiben bei Fassung 2, nur der Schlüssel nutzt Fassung 3.
        var sessionVersion: UInt8 {
            switch self {
            case .newSource, .sourceKind: PairingProtocol.draftVersion
            case .mdblistKey: PairingProtocol.keyVersion
            }
        }
    }

    private enum CardOutcome: Equatable {
        case declined
        case timedOut
        case connectionFailed
        case received
        /// Übernahme fehlgeschlagen (`onReceive` hat geworfen) — `message` ist bereits sanitiert
        /// (`PairingApplyFailure.message`), nie das Secret selbst.
        case failed(String)
    }

    /// Seitenlänge des QR-Codes in der Karte.
    private static let qrSide: CGFloat = 200 // raster-ausnahme: QR-Seitenlänge, die Ruhezone ist Teil des Bildes

    let mode: Mode
    /// B-569: steuert, ob die Karte in ihren Endzuständen (abgelehnt/abgelaufen/Fehler) ihren
    /// EIGENEN „Neu anzeigen"-Button zeigt. Standard `true` für die eingebettete 3b/4b-Karte
    /// (`TVAddSourceFormScreen`), die keine eigene Seiten-Chrome hat. Der Vollbild-Draft-Screen
    /// (`TVDraftReceiveScreen`) setzt `false`: er stellt „Code neu anzeigen" + „Abbrechen" selbst als
    /// permanent sichtbare, fokussierbare Fußzeile bereit (auch der nötige Fokus-Anker, siehe dortige
    /// Doku), damit die Reload-Aktion nicht doppelt erscheint.
    var showsInlineReload = true
    /// B-909 PR 4: Abschluss nach erfolgreicher Übernahme (z. B. den Bildschirm schließen). Läuft
    /// **in der Karten-Aufgabe** nach kurzer Anzeige von „Übertragen“ und nur, solange diese Sitzung noch die
    /// aktuelle ist — „Code neu anzeigen“ und Verlassen brechen sie ab. Der Quellenpfad setzt ihn nicht.
    var onReceived: (@MainActor () -> Void)?
    /// M7: `payload` ist in `runSession` eine LOKALE Variable — dieser Closure verarbeitet sie
    /// synchron/asynchron und lässt sie danach fallen, sie wandert nie in `@State`. `async throws`:
    /// schlägt die Übernahme fehl, wirft der Aufrufer eine
    /// `PairingApplyFailure` — nur ein normales Rückkehren gilt als Erfolg.
    let onReceive: (PairingDraftPayload) async throws -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var generation = 0
    @State private var qrImage: Image?
    @State private var shortCode = ""
    @State private var outcome: CardOutcome?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Text("Lieber am iPhone eingeben?")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text("Scanne den Code mit LuminaTV auf deinem iPhone.")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))

            statusContent
                .frame(maxWidth: .infinity)
        }
        .padding(Spacing.s32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .task(id: generation) { await runSession(generation: generation) }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch outcome {
        case nil:
            if let qrImage {
                VStack(spacing: Spacing.s12) {
                    qrImage
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.qrSide, height: Self.qrSide)
                        .accessibilityLabel(Text("QR-Code zum Koppeln"))
                    // Handoff: „Pairing-Code (Monospace, auf background-Fläche)"; Text primär (E8, A6).
                    Text(shortCode)
                        .font(TextRole.lineTitle.font.monospaced())
                        .tracking(4)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .padding(.horizontal, Spacing.s20)
                        .padding(.vertical, Spacing.s12)
                        .background(
                            DesignTokens.background(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: Radius.tv.card)
                        )
                        .accessibilityLabel(Text("Pairing-Code \(String(shortCode))"))
                }
            } else {
                ProgressView()
            }
        case .received:
            endStateContent(text: Text("Übertragen"), symbol: "checkmark.circle")
        case .declined:
            // W5-Äquivalent (Draft): sauberes Ende statt Timeout-Warten nach Ablehnung am iPhone.
            endStateContent(text: Text("Am iPhone abgebrochen"), symbol: "xmark.circle")
        case .timedOut:
            endStateContent(text: Text("Code abgelaufen"), symbol: "clock")
        case .connectionFailed:
            endStateContent(text: Text("Verbindung fehlgeschlagen"), symbol: "wifi.exclamationmark", isError: true)
        case .failed(let message):
            // `Text(message)` mit `message: String` (Laufzeitwert, kein Literal) bindet an die
            // `StringProtocol`-Überladung → verbatim, KEIN Lookup im String Catalog. Identisches
            // Muster zu `TVAddSourceResultScreen.failureContent(message:)`. „Neu anzeigen" (via
            // `endStateContent`) ist hier der sinnvolle Retry-Hinweis: startet eine komplett neue
            // Draft-Sitzung.
            endStateContent(text: Text(message), symbol: "exclamationmark.triangle", isError: true)
        }
    }

    /// Endzustand mit Zeichen und Text: neutral, nur ein echter Fehler trägt das Zeichen in Statusrot.
    private func endStateContent(text: Text, symbol: String, isError: Bool = false) -> some View {
        VStack(spacing: Spacing.s12) {
            TVStatusLabel(text: text, symbol: symbol, isError: isError)
                .font(TextRole.small.font) // Schriftquelle: 25 pt halbfett, ohne Versalien
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            // B-569: der eigene Reload-Button entfällt, wenn der einbettende Vollbild-Screen die
            // Aktion selbst als Fußzeile bereitstellt (`showsInlineReload == false`) — sonst stünden
            // zwei „neu anzeigen"-Buttons nebeneinander.
            if showsInlineReload {
                DialogButtonStack {
                    Button(action: regenerate) {
                        DialogButtonLabel(title: "Neu anzeigen")
                    }
                    .dialogButtonStyle(onCard: true)
                }
            }
        }
    }

    /// „Neu anzeigen"-Muster (`CredentialPairingReceiveView.regenerate`): erhöht `generation`, das
    /// laufende `.task(id:)` bricht ab (Advertiser/Session bauen strukturiert ab), ein frischer
    /// Code/Schlüssel/Session-Name entsteht. Diese Karte bleibt danach weiterhin PERMANENT sichtbar
    /// (Handoff 3b/4b) — anders als die Vollbild-Variante gibt es hier kein `dismiss()`.
    private func regenerate() {
        outcome = nil
        qrImage = nil
        shortCode = ""
        generation += 1
    }

    /// K3-Fix-Muster (`CredentialPairingReceiveView.runSession`): `generation` wandert als Parameter
    /// mit, jeder State-Write prüft `generation == self.generation` UND `!Task.isCancelled`, bevor
    /// er greift — ein verspäteter Schreibzugriff einer bereits verlassenen (via „Neu anzeigen"
    /// abgelösten) Sitzung darf nie den frischen Zustand überschreiben.
    private func runSession(generation: Int) async {
        guard !mode.acceptedKinds.isEmpty else { return } // Defensiv: `.sourceKind(.stalker)` unerreichbar.
        let keyPair = PairingCrypto.makeKeyPair()
        let sessionID = UUID()
        let serviceName = "LuminaTV-\(UUID().uuidString.prefix(8))"
        let info = QRHandshakeInfo(
            version: mode.sessionVersion, receiverPublicKey: keyPair.publicKeyRaw,
            serviceName: serviceName, sessionID: sessionID
        )
        qrImage = Self.renderQRCode(for: info)
        shortCode = QRHandshakeInfo.shortCode(for: sessionID)

        do {
            let channels = try await NetworkPairingAdvertiser().advertise(serviceName: serviceName)
            let result = try await ReceiverCoordinator.runDraft(
                acceptedKinds: mode.acceptedKinds, receiver: keyPair, sessionID: sessionID,
                channels: channels,
                deadline: Date().addingTimeInterval(PairingProtocol.sessionDuration), // W3-Muster, s. dort
                version: mode.sessionVersion
            )
            switch result {
            case .succeeded(let payload):
                // M7: `payload` bleibt lokal — an `handleSucceeded` durchgereicht und danach
                // verworfen, nie in `@State` abgelegt.
                await handleSucceeded(payload, generation: generation)
            case .declined:
                guard generation == self.generation, !Task.isCancelled else { return }
                outcome = .declined
            case .timedOut:
                guard generation == self.generation, !Task.isCancelled else { return }
                outcome = .timedOut
            }
        } catch is CancellationError {
            // „Neu anzeigen"/View verlassen brechen den `.task` absichtlich ab.
            return
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            outcome = .connectionFailed
        }
    }

    /// Ausgelagert aus `runSession` (SwiftLint `cyclomatic_complexity`, keine Verhaltensänderung).
    /// `.received` gilt NUR, wenn `onReceive` tatsächlich ohne Fehler
    /// zurückkehrt — vorher wurde `.received` unbedingt gesetzt, selbst wenn die Übernahme (Quelle
    /// anlegen/Secret schreiben) im Aufrufer fehlgeschlagen war (stiller
    /// Erfolgs-Fehlschluss).
    private func handleSucceeded(_ payload: PairingDraftPayload, generation: Int) async {
        do {
            try await onReceive(payload)
        } catch is CancellationError {
            // „Neu anzeigen"/View verlassen brechen die Übernahme absichtlich ab — kein Fehlertext
            // für eine selbst ausgelöste Cancellation.
            return
        } catch {
            guard generation == self.generation, !Task.isCancelled else { return }
            outcome = .failed(Self.applyErrorMessage(for: error))
            return
        }
        guard generation == self.generation, !Task.isCancelled else { return }
        outcome = .received
        if let onReceived {
            await DelayedFinish.run(
                after: .seconds(1.5), isCurrent: { generation == self.generation && outcome == .received },
                action: onReceived
            )
        }
    }

    /// Übersetzt einen von `onReceive` geworfenen Fehler in eine anzeigbare Meldung. Der erwartete
    /// Fall ist `PairingApplyFailure` (Aufrufer liefert bereits eine sanitierte Meldung, z. B. via
    /// `SourceFormLogic.errorDescription(for:)`); der generische Zweig ist ein defensives Netz,
    /// falls eine `onReceive`-Implementierung künftig einen rohen Fehler durchreicht — Keychain-/
    /// Decode-Fehler tragen das Secret ohnehin nicht im Text, nur ihre eigene Fehlerbeschreibung.
    ///
    /// B-667: „ohnehin nicht" war eine Annahme über fremden Text und keine Zusage, die dieser Code
    /// halten konnte. Der generische Zweig kommt jetzt aus der gemeinsamen Positivliste.
    private static func applyErrorMessage(for error: Error) -> String {
        if let failure = error as? PairingApplyFailure { return failure.message }
        return UserFacingErrorText.message(
            for: error,
            fallback: String(localized: "Zugangsdaten konnten nicht übernommen werden.")
        )
    }

    /// CoreImage-QR mit Fehlerkorrektur-Level „M" — identisches Muster zu
    /// `CredentialPairingReceiveView.renderQRCode`, hier kleiner skaliert (Karten- statt
    /// Vollbild-Format).
    private static func renderQRCode(for info: QRHandshakeInfo) -> Image? {
        guard let text = try? info.encodedString(), let payload = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = payload
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
}
