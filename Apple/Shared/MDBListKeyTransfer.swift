import Foundation
import IPTVMetadata
import IPTVPairing
import SwiftData

/// **Der Empfang des MDBList-Schlüssels per Kopplung** (B-909 PR 4, Plan 8.2) — die Vertrauensgrenze zwischen
/// der entschlüsselten Nutzlast und `MDBListService.connect`. Reine Logik, ohne Oberfläche und ohne Netz im
/// Test (der Kontoabruf kommt als Closure).
///
/// Reihenfolge: **Art prüfen, Schlüssel prüfen (Länge, Zeichen), Kontoabruf, erst danach speichert der Dienst.**
/// Ein Schlüssel, der die Prüfung nicht besteht, erreicht weder das Netz noch den Schlüsselbund. Das
/// Ergebnis trägt nie den Schlüssel.
enum MDBListKeyTransfer {
    enum Result: Equatable {
        /// Geprüft, bei MDBList angenommen und gespeichert.
        case connected
        /// Abgelehnt — mit der Meldung, die auch die Einstellungen für diesen Fall zeigen.
        case refused(MDBListSettingsMessage)
        /// Ein neuerer Vorgang (Trennen, anderes Verbinden) oder ein Abbruch kam dazwischen; es wurde nichts
        /// übernommen und nichts zu zeigen.
        case superseded
    }

    /// - Parameter connect: der Kontoabruf samt Speichern (`MDBListService.connect`); wird **nur** mit einem
    ///   geprüften Schlüssel aufgerufen.
    static func receive(
        _ payload: PairingDraftPayload, connect: @Sendable (String) async -> MDBListConnectOutcome
    ) async -> Result {
        guard payload.kind == .mdblistKey,
              let key = MDBListKeyConfiguration.receivedKey(from: payload.secret)
        else { return .refused(.invalidKey) }
        let outcome = await connect(key)
        if case .connected = outcome { return .connected }
        if case .superseded = outcome { return .superseded }
        return MDBListSettingsMessage(outcome).map(Result.refused) ?? .superseded
    }

    /// Die Nutzlast, die das iPhone für den gespeicherten Schlüssel schickt; `nil` ohne verwertbaren Schlüssel.
    static func payload(forStoredKey data: Data?) -> PairingDraftPayload? {
        guard let data, MDBListKeyConfiguration.receivedKey(from: data) != nil else { return nil }
        return PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: data)
    }

    /// Die Nutzlast für einen am iPhone eingetippten Schlüssel (nach `MDBListKeyConfiguration.normalizedKey`).
    static func payload(forTypedKey input: String) -> PairingDraftPayload? {
        guard let key = MDBListKeyConfiguration.normalizedKey(input),
              let data = MDBListKeyConfiguration.transferData(for: key)
        else { return nil }
        return PairingDraftPayload(kind: .mdblistKey, displayName: "", secret: data)
    }
}

/// **Verzögerter Abschluss, gebunden an den aktuellen Vorgang**: Wartet `delay` und ruft `action`
/// nur, wenn die umgebende Aufgabe nicht abgebrochen wurde **und** `isCurrent` direkt vor dem Aufruf noch gilt.
/// So schließt der Erfolg einer ersetzten Kopplung (Erfolg A, „Code neu anzeigen“ B) nie die neue Sitzung.
enum DelayedFinish {
    /// - Returns: `true`, wenn `action` lief.
    @MainActor @discardableResult
    static func run(
        after delay: Duration, isCurrent: @MainActor () -> Bool, action: @MainActor () -> Void
    ) async -> Bool {
        do {
            try await Task.sleep(for: delay)
        } catch {
            return false
        }
        guard !Task.isCancelled, isCurrent() else { return false }
        action()
        return true
    }
}

extension MDBListKeyTransfer {
    /// Ausgang der Bestätigung am iPhone.
    enum SendDecision: Equatable {
        case send(PairingDraftPayload)
        /// Der angezeigte Schlüssel ist nicht mehr der gespeicherte (gewechselt oder entfernt): Es wird nichts
        /// gesendet, die Bestätigung beginnt mit dem neuen Angebot (`nil`: Eingabe) von vorn.
        case reconfirm(MDBListService.TransferOffer?)
        case failed
    }

    /// Entscheidet beim Bestätigen, was gesendet wird. Der gespeicherte Schlüssel geht nur hinaus, wenn er zum
    /// angezeigten Nachweis passt (`storedKey` vergleicht ihn im Dienst); ein getippter Schlüssel wird wie in
    /// den Einstellungen bereinigt. Kein Zustand, kein Schlüssel im Ergebnis außer der Nutzlast selbst.
    static func decide(
        usesStoredKey: Bool, proof: String?, typedKey: String,
        storedKey: @Sendable (String) async -> Data?, currentOffer: @Sendable () async -> MDBListService.TransferOffer?
    ) async -> SendDecision {
        guard usesStoredKey else {
            return payload(forTypedKey: typedKey).map(SendDecision.send) ?? .failed
        }
        guard let proof else { return .reconfirm(await currentOffer()) }
        guard let data = await storedKey(proof) else { return .reconfirm(await currentOffer()) }
        return payload(forStoredKey: data).map(SendDecision.send) ?? .failed
    }
}

/// **Eine Aktionskennung**: Jede neue Aktion (und jedes Verlassen) entwertet alle
/// älteren; jede Schreibstelle fragt direkt vor dem Schreiben `accepts`. Ersetzt getrennte Zähler je Aktionsart —
/// Verbinden, Trennen, Statuslesung und der Neustart der QR-Sitzung teilen sich diese eine Regel:
/// „Ein Rücklauf wird nur übernommen, wenn er zum aktuellen Vorgang gehört.“
struct MDBListActionGate: Equatable {
    private(set) var current = 0

    /// Beginnt eine neue Aktion und entwertet jede ältere.
    @discardableResult
    mutating func begin() -> Int {
        current += 1
        return current
    }

    /// Entwertet alles Laufende, ohne eine neue Aktion zu beginnen (Verlassen, Neustart).
    mutating func invalidate() {
        current += 1
    }

    func accepts(_ id: Int) -> Bool { id == current }
}

/// Wo der MDBList-Dienst der App herkommt. Im Testmodus (`-MDBListPreviewTransport`, nur DEBUG) **nie** der echte
/// Dienst, auch nicht bei einem Fehler: Der Testmodus startet oder MDBList ist „nicht verfügbar“ (`nil`).
enum MDBListServiceFactory {
    #if DEBUG
    static let previewArgument = "-MDBListPreviewTransport"

    static func make(
        modelContainer: ModelContainer, arguments: [String] = ProcessInfo.processInfo.arguments,
        preview: () throws -> MDBListService = { try MDBListService.preview() }
    ) -> MDBListService? {
        if arguments.contains(previewArgument) { return try? preview() }
        return MDBListService.live(modelContainer: modelContainer)
    }
    #else
    static func make(modelContainer: ModelContainer) -> MDBListService? {
        MDBListService.live(modelContainer: modelContainer)
    }
    #endif
}
