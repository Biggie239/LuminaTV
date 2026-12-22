import Foundation
import Synchronization

/// Der aktuelle Sperrstand als **von jedem Akteur lesbarer** Wert (B-876). Das Modell
/// (`ParentalControlModel`, Hauptakteur) schreibt ihn bei jeder Änderung; Verbraucher außerhalb des
/// Hauptakteurs — etwa der Zapp-Kern, dessen Sichtbarkeitsprüfung in einem eigenen Akteur läuft —
/// lesen ihn, ohne den Hauptakteur zu fragen. Kein Zwischenspeicher mit eigener Wahrheit: Es gibt
/// genau einen Schreiber.
///
/// **Ordnung von Sperrwechsel und Schreiben (B-908 P5b-1, Plan §29.17.2 Option b).** Wer unter einem
/// Sperrurteil schreibt, liest `reading` (Wert **und** Zähler aus einer Lesung) und meldet sich mit
/// diesem Zähler in `performOrderedMutation(at:_:)` an. `store` veröffentlicht einen **neuen** Wert
/// erst, wenn kein Abschnitt mehr angemeldet ist; solange der Wechsel ansteht, nimmt die Kiste keinen
/// neuen Abschnitt an. Wer danach kommt, ist mit dem alten Zähler abgelehnt. So kann zwischen dem
/// letzten Urteil und dem Ende des Speicherns kein Sperrwechsel sichtbar werden.
///
/// **Regeln für Schreiber (Durchstich SO6, Phase A):**
/// - **Lesung, Anmeldung und Speichern liegen hinter dem Tor-`await`, nie davor.** Ein `@ModelActor`-Repository,
///   das auf dem Hauptakteur erzeugt wurde, führt alles bis zu seinem ersten `await` auf dem Hauptfaden aus
///   (gemessen). Dort darf kein Abschnitt stehen: `store` blockiert genau diesen Faden.
/// - **Kein langer synchroner Teil im Abschnitt — nur Ändern und das eine Speichern.** Ein Abschnitt, der auf
///   etwas anderes wartet, hält seinen Faden und mit ihm das Tor (ein Aktor): Andere Quellen kämen nicht mehr durch
///   `acquire` (im Prüfstand belegt). Der Abschnitt wartet nie auf den Hauptakteur und nie auf eine Quittung.
/// - **`store` hat genau einen Veröffentlicher: den Hauptakteur** (`@MainActor`; der einzige Produktionsaufrufer ist
///   `ParentalControlModel.publishChange` samt `init`, beide auf dem Hauptakteur). Zwei gleichzeitige `store` könnten
///   sonst beide „steht an“ setzen und beide null Anmeldungen sehen.
/// - **`store` aus einem angemeldeten Rumpf heraus wartete auf sich selbst.** Die Kiste erkennt das am Faden (der
///   Rumpf läuft synchron auf dem Faden des Aufrufers). In **allen** Builds beendet `fatalError` die
///   App (fail-closed, K3): Weder Selbstverklemmung noch eine Veröffentlichung an einem laufenden Abschnitt vorbei.
/// - Der Mutex wird **nie** über den Rumpf eines Abschnitts gehalten; Leser der Kiste warten nie.
/// - Es gibt keine Frist im Warten (Vorbild `ActivityQuiesce.engage`): Ein Abschnitt ist synchron und
///   kann nicht suspendieren. Bedingung: `store` wird nie aus einem Abschnitt gerufen — es gehört dem
///   Hauptakteur (`ParentalControlModel.publishChange`).
public final class ContentLockSnapshotBox: Sendable {
    /// Wert und Zähler aus einer einzigen Lesung.
    public struct Reading: Sendable, Equatable {
        public let snapshot: ContentLockSnapshot
        /// Zählt nur echte Wertwechsel (`A → B → A` zählt zweimal, ein gleicher Wert nie).
        public let revision: UInt64
    }

    #if DEBUG
    /// Prüfnaht für die Reihenfolge-Tests (nur DEBUG): meldet die Schritte der Ordnung **innerhalb**
    /// der Sperre der Kiste, damit das Protokoll die tatsächliche Reihenfolge trägt. Die Rückrufe
    /// dürfen die Kiste nicht berühren.
    enum Step: Sendable, Equatable {
        case registered
        case changePending
        /// Nur wenn `store` mindestens einen aktiven Abschnitt antrifft und die Warteschleife betritt.
        case waitEntered
        case unregistered
        case published
    }
    #endif

    private struct State {
        var snapshot: ContentLockSnapshot
        var revision: UInt64 = 0
        /// Ein Wechsel steht an: `store` wartet auf das Ende der angemeldeten Abschnitte.
        var changePending = false
        /// Angemeldete Abschnitte (`performOrderedMutation`).
        var sections = 0
        /// Die Fäden der angemeldeten Rümpfe (je Anmeldung ein Eintrag), um `store` aus einem Rumpf zu erkennen.
        var sectionThreads: [UInt] = []
        #if DEBUG
        var trace: (@Sendable (Step) -> Void)?
        /// Prüfnaht für den verbotenen Aufruf: Ist sie gesetzt, ersetzt sie `fatalError`; veröffentlicht wird nichts.
        var nestedStoreHandler: (@Sendable () -> Void)?
        #endif
    }

    private let state: Mutex<State>

    public init(_ initial: ContentLockSnapshot = .off) {
        state = Mutex(State(snapshot: initial))
    }

    public var snapshot: ContentLockSnapshot { state.withLock { $0.snapshot } }

    /// Wert und Zähler aus **einer** Lesung — nie zwei getrennte Lesungen vergleichen.
    public var reading: Reading {
        state.withLock { Reading(snapshot: $0.snapshot, revision: $0.revision) }
    }

    /// Setzt den Sperrstand. Ein gleicher Wert ist sofort fertig (kein Zähler, kein Warten). Sonst
    /// steht der Wechsel an, und die Funktion **wartet, bis kein Abschnitt mehr angemeldet ist**;
    /// erst danach werden Wert und Zähler veröffentlicht. Nur der Hauptakteur ruft sie (siehe Typkopf).
    @MainActor
    func store(_ snapshot: ContentLockSnapshot) {
        let thread = Self.currentThreadID
        let action = state.withLock { state -> StoreAction in
            guard state.snapshot != snapshot else { return .unchanged }
            // Aus einem angemeldeten Rumpf dieses Fadens: Warten hieße auf sich selbst warten.
            if state.sectionThreads.contains(thread) { return .nested }
            state.changePending = true
            #if DEBUG
            state.trace?(.changePending)
            #endif
            return .wait
        }
        switch action {
        case .unchanged:
            return
        case .nested:
            // Fail-closed in allen Builds (Nutzerentscheid 2026-12-05): Lieber beenden als einen
            // Sperrwechsel an einem noch laufenden Abschnitt vorbei veröffentlichen (K3). Kein Produktionsweg erreicht das.
            #if DEBUG
            if let handler = state.withLock({ $0.nestedStoreHandler }) {
                handler()
                return
            }
            #endif
            fatalError("ContentLockSnapshotBox.store aus einem angemeldeten Abschnitt")
        case .wait:
            // Bewusst ohne Frist, wie `ActivityQuiesce.engage`: Ein Abschnitt kann nicht an einem `await`
            // aussetzen. Eine Frist hätte genau das Fenster wieder geöffnet, gegen das das Warten schützt.
            #if DEBUG
            var reportedWait = false
            #endif
            while state.withLock({ state -> Bool in
                guard state.sections > 0 else { return false }
                #if DEBUG
                if !reportedWait {
                    reportedWait = true
                    state.trace?(.waitEntered)
                }
                #endif
                return true
            }) {
                usleep(200)
            }
            publish(snapshot)
        }
    }

    private enum StoreAction { case unchanged, nested, wait }

    private func publish(_ snapshot: ContentLockSnapshot) {
        state.withLock { state in
            state.snapshot = snapshot
            state.revision &+= 1
            state.changePending = false
            #if DEBUG
            state.trace?(.published)
            #endif
        }
    }

    private static var currentThreadID: UInt { UInt(bitPattern: pthread_self()) }

    /// Führt `body` nur aus, wenn kein Wechsel ansteht und der Zähler noch `revision` ist, und meldet
    /// ihn als angemeldeten Abschnitt: Ein gleichzeitiges `store` veröffentlicht erst nach seinem Ende.
    /// `body` ist synchron und läuft **ohne** gehaltene Sperre; er ruft nie `store`. `false`: nicht
    /// ausgeführt (veraltetes Urteil oder anstehender Wechsel).
    @discardableResult
    public func performOrderedMutation(at revision: UInt64, _ body: () throws -> Void) rethrows -> Bool {
        let thread = Self.currentThreadID
        let admitted = state.withLock { state -> Bool in
            guard !state.changePending, state.revision == revision else { return false }
            state.sections += 1
            state.sectionThreads.append(thread)
            #if DEBUG
            state.trace?(.registered)
            #endif
            return true
        }
        guard admitted else { return false }
        defer {
            state.withLock { state in
                state.sections -= 1
                if let index = state.sectionThreads.lastIndex(of: thread) { state.sectionThreads.remove(at: index) }
                #if DEBUG
                state.trace?(.unregistered)
                #endif
            }
        }
        try body()
        return true
    }

    #if DEBUG
    /// Nur Tests: setzt die Prüfnaht (nur DEBUG).
    func installTrace(_ trace: (@Sendable (Step) -> Void)?) {
        state.withLock { $0.trace = trace }
    }

    /// Nur Tests: ersetzt `fatalError` beim verbotenen `store` aus einem Abschnitt (nur DEBUG); dann wird nichts veröffentlicht.
    func installNestedStoreHandler(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.nestedStoreHandler = handler }
    }
    #endif
}
