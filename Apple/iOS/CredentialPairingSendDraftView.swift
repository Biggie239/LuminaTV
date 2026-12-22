import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVPairing
import IPTVDesignSystem

/// iPhone-Sendeseite für Draft-Sitzungen (B-525 Task 6, Pairing v2 — additiv zum v1-Weg in
/// `CredentialPairingScanView`). Bestandsquelle wählen (Secret via `AddSourceService.loadSecret`)
/// oder Felder direkt eingeben (`SourceFormLogic`). Den TMDB-Schlüssel überträgt diese Fassung nicht mehr (B-822, PR 5b).
/// **M7**: Secrets bleiben nie länger als nötig in `@State` — `buildPayload`/`refreshSelectedSourceSecretAvailability` laden nur transient; nur secret-freie `Bool`s überleben.
struct CredentialPairingSendDraftView: View {
    let info: QRHandshakeInfo
    /// B-571: Wird nach einer ERFOLGREICHEN Übertragung statt des eigenen `dismiss()` aufgerufen —
    /// der Aufrufer beendet damit die gesamte Übertragungsstrecke (siehe `.task(id: phase)` unten).
    /// `nil` behält das bisherige Verhalten bei (nur diesen Screen schließen).
    var onFinished: (() -> Void)?

    enum Phase: Equatable {
        case connecting
        case choosing(acceptedKinds: Set<PairingDraftKind>)
        case sending
        case done
        case declined
        case failed(String)
    }

    @Environment(\.modelContext) var modelContext
    /// B-953: Sendestelle prüft das Tor „Quellen“ (`PairingSendPermission`).
    @Environment(ParentalControlModel.self) var parentalControl
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    @Query(sort: [SortDescriptor(\Source.createdAt)]) var sources: [Source]

    @State var phase: Phase = .connecting
    @State var pendingConfirmation: DraftConfirmationCancellation? // s. `DraftConfirmationCancellation` unten

    // Auswahl-/Eingabe-Zustand des schlichten Formulars (s. Typ-Doku oben).
    @State var selectedExistingSourceID: UUID?
    @State var hasAppliedInitialSourceSelection = false
    @State var manualKindSelection: SourceKind = .m3uURL // nur relevant bei BEIDEN Kinds (3a)
    @State var manualDisplayName = ""
    @State var manualPlaylistURL = ""
    @State var manualEPGOverrideURL = ""
    @State var manualServerURL = ""
    @State var manualUsername = ""
    @State var manualPassword = ""
    @State var selectedSourceSecretAvailable = false // Secret-frei (M7) — Secret lokal ladbar?

    var body: some View {
        // Rahmen, Titel und Lesemaß: `CredentialPairingSendPage` (E8b, V4).
        CredentialPairingSendPage { content }
        .task {
            await send()
        }
        // B-571 (iPhone-/iPad-Geräteabnahme 2026-07-23): Nach Erfolg poppte hier ein `dismiss()`
        // NUR diesen Sendescreen — zurück blieb der weiterhin montierte Scanner, dessen
        // `navigationDestination`-Rückweg `phase` auf `.scanning` zurücksetzt und damit die Kamera
        // wieder aufnimmt. Die Nutzerin landete also nach erfolgreicher Übertragung erneut im
        // aktiven Sucher statt in den Einstellungen.
        //
        // `onFinished` gibt den Abschluss deshalb an den Aufrufer weiter: Der Scanner schließt
        // SICH SELBST, wodurch dieser Screen mit gepoppt wird und die gesamte Übertragungsstrecke
        // auf einen Schlag endet. Ohne Closure (anderer Aufrufer) bleibt das bisherige
        // `dismiss()`-Verhalten unverändert.
        .task(id: phase) {
            guard case .done = phase else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if let onFinished {
                onFinished()
            } else {
                dismiss()
            }
        }
    }
}

extension CredentialPairingSendDraftView {
    /// Secret-frei, entkoppelt von `buildPayload`. Existierende Quelle: s. `selectedSourceSecretAvailable`.
    func canSubmit(acceptedKinds: Set<PairingDraftKind>) -> Bool {
        if let selectedExistingSourceID {
            guard matchingSources(acceptedKinds: acceptedKinds).contains(where: { $0.id == selectedExistingSourceID })
            else { return false }
            return selectedSourceSecretAvailable
        }
        let kind = effectiveManualKind(acceptedKinds: acceptedKinds)
        return SourceFormLogic.isFormValid(
            kind: kind, displayName: manualDisplayName, playlistURL: manualPlaylistURL,
            serverURL: manualServerURL, username: manualUsername, password: manualPassword,
            epgOverrideURL: manualEPGOverrideURL
        )
    }

    /// Gemeinsames Filter-Prädikat für `sourceSection`, `canSubmit` und die Auswahl-Bereinigung.
    func matchingSources(acceptedKinds: Set<PairingDraftKind>) -> [Source] {
        sources.filter { Self.draftKind(for: $0.kind).map(acceptedKinds.contains) ?? false }
    }

    /// Bestandsquellen, deren Zugangsdaten auf DIESEM iPhone tatsächlich lesbar sind. Das Secret
    /// bleibt nur für die Prüfung im Keychain-Aufruf und wandert nie in View-State (M7).
    func transferableMatchingSources(acceptedKinds: Set<PairingDraftKind>) -> [Source] {
        let store = SourceCredentialStore.live()
        return matchingSources(acceptedKinds: acceptedKinds).filter { source in
            guard let credentialRef = source.credentialRef else { return false }
            return (try? store.load(credentialRef: credentialRef)) != nil
        }
    }

    /// Macht den häufigsten Fall direkt versandbereit, ohne die manuelle Eingabe als Alternative
    /// zu entfernen. Die Vorauswahl erfolgt nur beim ersten Erscheinen des Formulars, damit eine
    /// bewusst gewählte manuelle Quelle nicht bei späteren Query-Updates überschrieben wird.
    func applyInitialSourceSelection(acceptedKinds: Set<PairingDraftKind>) {
        guard !hasAppliedInitialSourceSelection else { return }
        hasAppliedInitialSourceSelection = true
        let matching = transferableMatchingSources(acceptedKinds: acceptedKinds)
        guard matching.count == 1 else { return }
        selectedExistingSourceID = matching[0].id
    }

    /// Secret-frei (M7) — lädt das Secret nur transient zum Prüfen, hält NUR den Bool.
    func refreshSelectedSourceSecretAvailability(acceptedKinds: Set<PairingDraftKind>) {
        let source = matchingSources(acceptedKinds: acceptedKinds).first { $0.id == selectedExistingSourceID }
        guard let credentialRef = source?.credentialRef else {
            selectedSourceSecretAvailable = false
            return
        }
        selectedSourceSecretAvailable = (try? SourceCredentialStore.live().load(credentialRef: credentialRef)) != nil
    }

    func submitDecision(acceptedKinds: Set<PairingDraftKind>) {
        // B-953: Gesperrt → keine Zugangsdaten laden, die Gegenseite bekommt eine Ablehnung.
        guard PairingSendPermission.permitsSend(parentalControl.gate(for: .sourceManagement)) else {
            phase = .declined
            pendingConfirmation?.resume(with: nil)
            return
        }
        // M7: `payload` entsteht HIER, wird sofort weitergereicht und danach fallengelassen.
        guard let payload = buildPayload(acceptedKinds: acceptedKinds) else {
            // Nie stumm zurückkehren (TV hinge sonst bis zum Timeout) — Ablehnen-Weg wie „Abbrechen", mit Meldung.
            phase = .failed(String(localized: "Zugangsdaten konnten nicht geladen werden. Bitte erneut versuchen."))
            pendingConfirmation?.resume(with: nil)
            return
        }
        phase = .sending
        pendingConfirmation?.resume(with: payload)
    }

    // MARK: - Verbindung/Versand

    /// Wartet auf die Formular-Entscheidung, reagiert aber auch auf eine Cancellation (View verlassen).
    private func waitForDecision(acceptedKinds: Set<PairingDraftKind>) async throws -> PairingDraftPayload? {
        let cancellation = DraftConfirmationCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PairingDraftPayload?, Error>) in
                phase = .choosing(acceptedKinds: acceptedKinds)
                pendingConfirmation = cancellation
                cancellation.register(continuation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private func send() async {
        do {
            // `SenderCoordinator.runDraft` bringt sein eigenes `handshakeTimeout` für `.needDraft` mit.
            let channel = try await PairingTimeout.run(seconds: 20) {
                try await NetworkPairingTransport().connect(to: info)
            }
            let outcome = try await SenderCoordinator.runDraft(
                info: info, channel: channel, handoffGate: PairingSendPermission.handoffGate(parentalControl)
            ) { acceptedKinds in
                try await waitForDecision(acceptedKinds: acceptedKinds)
            }
            switch outcome {
            case .sent:
                phase = .done
            case .declined:
                // Eine bereits durch `submitDecision` gesetzte `.failed`-Meldung nicht überschreiben.
                if case .failed = phase {} else { phase = .declined }
            case .expired:
                phase = .failed(String(localized: "Code abgelaufen — auf der Apple TV neu anzeigen und erneut scannen."))
            case .unsupportedRequest:
                // B-822 (PR 5b): Ein Apple TV mit LuminaTV 1.1 verlangt den TMDB-Schlüssel, den es
                // nicht mehr gibt. Dem Nutzer sagen, was zu tun ist, statt „abgebrochen" zu zeigen.
                phase = .failed(String(
                    localized: "Dieses Apple TV verlangt einen TMDB-Schlüssel, den LuminaTV nicht mehr überträgt. Aktualisiere LuminaTV auf dem Apple TV."
                ))
            }
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(Self.failureMessage(for: error))
        }
    }

    private static func failureMessage(for error: Error) -> String {
        switch error {
        case PairingTransportError.timedOut:
            return String(localized: "Zeitüberschreitung — Apple TV nicht gefunden. Stelle sicher, dass beide Geräte im selben WLAN sind.")
        case PairingTransportError.localNetworkDenied:
            return String(localized: "Bitte den lokalen Netzwerkzugriff für LuminaTV in Einstellungen › Datenschutz & Sicherheit › Lokales Netzwerk erlauben.")
        case PairingTransportError.notFound:
            return String(localized: "Apple TV nicht gefunden. Sind beide Geräte im selben WLAN?")
        case PairingSessionError.sessionMismatch:
            return String(localized: "Falscher Code oder abgelaufene Sitzung — auf der Apple TV neu anzeigen.")
        case PairingSessionError.handshakeTimedOut:
            return String(localized: "Apple TV hat nicht geantwortet. Bitte erneut versuchen.")
        default:
            return String(localized: "Übertragung fehlgeschlagen. Bitte erneut versuchen.")
        }
    }
}

// MARK: - Payload-Konstruktion (eigene Extension: SwiftLint zählt `type_body_length` je Extension)
extension CredentialPairingSendDraftView {
    /// Reine, synchrone Konstruktion — `nil` bei fehlender/ungültiger Auswahl (CTA bleibt deaktiviert).
    func buildPayload(acceptedKinds: Set<PairingDraftKind>) -> PairingDraftPayload? {
        if let selectedExistingSourceID {
            return buildExistingSourcePayload(sourceID: selectedExistingSourceID, acceptedKinds: acceptedKinds)
        }
        return buildManualSourcePayload(acceptedKinds: acceptedKinds)
    }

    func buildExistingSourcePayload(sourceID: UUID, acceptedKinds: Set<PairingDraftKind>) -> PairingDraftPayload? {
        guard let source = sources.first(where: { $0.id == sourceID }),
              let draftKind = Self.draftKind(for: source.kind), acceptedKinds.contains(draftKind),
              let credentialRef = source.credentialRef
        else { return nil }
        let service = AddSourceService(
            repository: SourceRepository.make(modelContainer: modelContext.container), store: SourceCredentialStore.live()
        )
        guard let secret = try? service.loadSecret(credentialRef: credentialRef) else { return nil }
        return PairingDraftPayload(kind: draftKind, displayName: source.displayName, secret: secret)
    }

    func buildManualSourcePayload(acceptedKinds: Set<PairingDraftKind>) -> PairingDraftPayload? {
        let kind = effectiveManualKind(acceptedKinds: acceptedKinds)
        guard let draftKind = Self.draftKind(for: kind), acceptedKinds.contains(draftKind) else { return nil }
        guard SourceFormLogic.isFormValid(
            kind: kind, displayName: manualDisplayName, playlistURL: manualPlaylistURL,
            serverURL: manualServerURL, username: manualUsername, password: manualPassword,
            epgOverrideURL: manualEPGOverrideURL
        ) else { return nil }
        let trimmedName = manualDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let acceptedSourceKinds = Set(acceptedKinds.compactMap(Self.sourceKind(for:)))
        guard let resolution = SourceFormLogic.resolveForPairingSend(
            kind: kind, playlistURL: manualPlaylistURL, serverURL: manualServerURL,
            username: manualUsername, password: manualPassword,
            epgOverrideURL: manualEPGOverrideURL,
            acceptedKinds: acceptedSourceKinds
        ), let resolutionDraftKind = Self.draftKind(for: resolution.kind) else { return nil }
        return PairingDraftPayload(
            kind: resolutionDraftKind, displayName: trimmedName, secret: resolution.secret
        )
    }

    /// Bei einer kind-gebundenen Sitzung (3b/4b) ist der Typ durch die TV-Anfrage fest vorgegeben.
    func effectiveManualKind(acceptedKinds: Set<PairingDraftKind>) -> SourceKind {
        if acceptedKinds == [.xtream] { return .xtream }
        if acceptedKinds == [.m3u] { return .m3uURL }
        return manualKindSelection
    }

    /// `SourceKind` → `PairingDraftKind` (Modul-Grenze). `.stalker` liefert `nil` (in keinem Formular wählbar).
    static func draftKind(for sourceKind: SourceKind) -> PairingDraftKind? {
        switch sourceKind {
        case .m3uURL: .m3u
        case .xtream: .xtream
        case .stalker: nil
        }
    }

    /// `PairingDraftKind` → `SourceKind` (Gegenrichtung für `resolveForPairingSend`).
    /// `.tmdbKey` ist kein Quelltyp → `nil` (wie `draftKind` kein Stalker liefert).
    static func sourceKind(for draftKind: PairingDraftKind) -> SourceKind? {
        switch draftKind {
        case .m3u: .m3uURL
        case .xtream: .xtream
        case .tmdbKey, .mdblistKey: nil
        }
    }
}

/// App-lokales Gegenstück zu `ConfirmationCancellation` (Package) für `PairingDraftPayload?` (`nil` == Ablehnung).
final class DraftConfirmationCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PairingDraftPayload?, Error>?
    private var resolved = false
    private var cancelledBeforeRegistration = false

    func register(_ continuation: CheckedContinuation<PairingDraftPayload?, Error>) {
        lock.lock()
        guard !cancelledBeforeRegistration else {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    @discardableResult
    func resume(with payload: PairingDraftPayload?) -> Bool {
        lock.lock()
        guard !resolved, let continuation else {
            lock.unlock()
            return false
        }
        resolved = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: payload)
        return true
    }

    func cancel() {
        lock.lock()
        guard !resolved else {
            lock.unlock()
            return
        }
        resolved = true
        let pending = continuation
        continuation = nil
        cancelledBeforeRegistration = (pending == nil)
        lock.unlock()
        pending?.resume(throwing: CancellationError())
    }
}
