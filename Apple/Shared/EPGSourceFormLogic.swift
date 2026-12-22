import SwiftUI
import IPTVSync

/// **Die reine Logik der Formulare „Quelle hinzufügen“ und „Details“** (B-905 PR 6c, Plan §24.2 U5/U6, §24.6): was gesichert
/// werden darf, welcher Name gilt und was ein Feld gerade zeigt. Ohne Speicher, ohne Netz, ohne Adresse im Protokoll.
enum EPGSourceFormLogic {
    /// Höchstens so viele aktive Quellen (E4); dieselbe Zahl wie die Schreibstelle.
    static let maxActive = EPGSettings.maxEffectiveSources

    /// Eine Adresse, die die Schreibstelle annimmt (dieselbe Regel wie dort: `EPGFeedAddress`).
    static func isValidAddress(_ raw: String) -> Bool { EPGFeedAddress.validated(raw) != nil }

    /// Klartext-Hinweis, sobald die Adresse mit `http://` beginnt.
    static func isPlainHTTP(_ raw: String) -> Bool { SourceFormLogic.isPlainHTTPAddress(raw) }

    /// Der Name der neuen Quelle: der eingegebene, sonst der **lokalisierte** Vorgabename „Eigene Quelle n“ — nie aus der
    /// Adresse oder dem Host (B-4).
    static func newSourceName(entered: String, position: Int) -> String {
        let trimmed = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "Eigene Quelle \(position.formatted())") : trimmed
    }

    /// Darf „Sichern“ im Formular „Hinzufügen“ angeboten werden? Bei fünf aktiven Quellen nie.
    static func canSaveNew(address: String, activeCount: Int, isBusy: Bool) -> Bool {
        !isBusy && activeCount < maxActive && isValidAddress(address)
    }

    /// Darf eine Adresse für eine bestehende Quelle gesichert werden?
    static func canSaveAddress(address: String, isBusy: Bool) -> Bool { !isBusy && isValidAddress(address) }

    /// **Während des Sicherns sind die Eingabefelder gesperrt** (Nutzerentscheid 2026-12-06, R-5): Hinzufügen Name und Adresse,
    /// Umbenennen der Name, Adresswechsel die Adresse. Dadurch quittiert der Erfolg genau den eingereichten Entwurf; ein
    /// Offenlassen-Modus gibt es nicht. Die eine Entscheidung für alle vier Felder.
    static func fieldsAreLocked(isBusy: Bool) -> Bool { isBusy }

    /// Der Name, den ein Feld zeigt: die Eingabe, solange der Nutzer das Feld bearbeitet hat, sonst der Stand (U5).
    static func shownName(edited: String?, stored: String) -> String { edited ?? stored }

    /// Eine Namensänderung, die gesichert werden darf: bearbeitet, nicht leer und vom Stand verschieden.
    static func nameToSave(edited: String?, stored: String) -> String? {
        guard let edited else { return nil }
        let trimmed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == stored ? nil : trimmed
    }

    /// Was ein offenes Detail-Formular tut, wenn seine Zeile verschwindet (F-13): Es schließt immer; **gemeldet** wird nur,
    /// wenn dieses Formular nicht selbst gelöscht hat. Eine Zeile, die es nie gab, schließt nichts.
    enum DetailClosure: Equatable { case stay, close, closeAndReport }

    static func closure(isGone: Bool, hasSeenRow: Bool, deletedHere: Bool) -> DetailClosure {
        guard isGone, hasSeenRow else { return .stay }
        return deletedHere ? .close : .closeAndReport
    }

    /// Das Intervall, das die Auswahl zeigt: der gespeicherte Wert, ohne Zeile die Vorgabe von 12 Stunden (F-15).
    static func shownInterval(of row: EPGSourceRow) -> Int { row.intervalHours ?? 12 }

    /// Zählt die aktiven Quellen für die Sperre bei fünf (nur eingeschaltete, wirksame Zeilen unter „Eigene Quellen“).
    static func activeCount(_ state: EPGSourceListState) -> Int { state.effectiveOwnCount }
}

// MARK: - Adress-Entwurf und Probe

/// **Der Entwurf einer Adresse mit ihrer Probe** (U5, U6). Die Adresse lebt nur im Speicher dieses Objekts: Sie geht nie in ein
/// Protokoll, nie in `UserDefaults`, und `clear()` leert sie, sobald das Formular fertig ist (F-20).
///
/// **Die Probe gilt nur für dieselbe Laufkennung und denselben Feldinhalt (U6).** Jede Änderung des Feldes macht die
/// laufende Probe und ihr Ergebnis ungültig; ein spät eintreffendes Ergebnis wird verworfen. Ein Abbruch ist **kein
/// Befund** (`nil`); die Probe sperrt „Sichern“ nie und „Sichern“ wartet nie auf sie (F-10).
@MainActor @Observable
final class EPGAddressDraft {
    enum ProbeState: Equatable {
        case idle
        case running
        case done(EPGAddressProbeOutcome)
    }

    /// Alles, was der Entwurf von außen braucht — austauschbar für Tests.
    struct Ports: Sendable {
        var probe: @Sendable (String) async -> EPGAddressProbeOutcome?

        /// Die Probe mit der Weiterleitungsregel der Quelle (A-8).
        static let live = Ports(probe: { await EPGAddressProbe.followingRedirectRule.probe($0) })
    }

    private(set) var text = ""
    private(set) var probeState: ProbeState = .idle

    private let ports: Ports
    private var run: UUID?
    private var task: Task<Void, Never>?

    init(ports: Ports = .live) { self.ports = ports }

    /// Das Feld wurde bearbeitet: Probe und Ergebnis gelten nicht mehr.
    func edit(_ newText: String) {
        guard newText != text else { return }
        text = newText
        invalidateProbe()
    }

    /// „Adresse prüfen“ — nur auf Knopfdruck (U6). Läuft schon eine Probe für diesen Inhalt, geschieht nichts.
    func startProbe() {
        guard probeState != .running else { return }
        let probed = text
        let id = UUID()
        run = id
        probeState = .running
        let ports = ports
        task = Task { [weak self] in
            let outcome = await ports.probe(probed)
            self?.probeReturned(outcome, run: id, text: probed)
        }
    }

    /// Jede Probe kehrt hierher zurück. Zugewiesen wird nur, wenn Laufkennung **und** Feldinhalt noch dieselben sind; ein
    /// Abbruch (`nil`) lässt keinen Befund zurück.
    private func probeReturned(_ outcome: EPGAddressProbeOutcome?, run id: UUID, text probed: String) {
        guard run == id, probed == text else { return }
        probeState = outcome.map(ProbeState.done) ?? .idle
        task = nil
    }

    private func invalidateProbe() {
        task?.cancel()
        task = nil
        run = nil
        probeState = .idle
    }

    /// Das Formular ist fertig oder verschwindet: Probe abbrechen (kein Befund).
    func stopProbe() { invalidateProbe() }

    /// Die Entwurfsadresse verlässt den Speicher (F-20).
    func clear() {
        invalidateProbe()
        text = ""
    }
}

// MARK: - Namens-Entwurf des Details

/// **Der Entwurf des Detail-Formulars** (U5): nur das Merkmal, das der Nutzer bearbeitet hat, je Merkmal einzeln. Ein
/// unberührtes Feld folgt dem Stand (`shownName`); ein bearbeitetes behält die Eingabe, auch wenn der Name anderswo
/// geändert wurde (F-11, F-12).
@MainActor @Observable
final class EPGSourceDetailDraft {
    private(set) var editedName: String?

    func editName(_ text: String) { editedName = text }

    /// Der Auftrag mit dem **eingereichten** Namen ist zurückgekehrt: Nur ein Entwurf, der ihm noch gleicht, wird geleert.
    /// (Die Felder sind während des Sicherns gesperrt; diese Gleichheit hält die Zusage auch dann, wenn sich der Entwurf doch
    /// änderte.)
    func nameSaved(submitted: String) {
        guard let editedName, editedName.trimmingCharacters(in: .whitespacesAndNewlines) == submitted else { return }
        self.editedName = nil
    }
}
