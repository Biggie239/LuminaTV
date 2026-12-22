import Foundation
import Synchronization

/// Warum neue Arbeit gerade nicht laufen darf.
public enum ActivityQuiesceReason: Sendable, Equatable {
    /// Ein Reset läuft gerade.
    case resetInProgress
    /// Ein Reset ist unvollständig stehengeblieben. `run()` erneut aufrufen, nicht
    /// still weitermachen als wäre nichts.
    case resetIncomplete
}

/// Prozessweite Sperre gegen Schreibvorgänge in Reset-Bestände (B-728).
///
/// **Die Zusage und wo sie getragen wird.** Nach `engage` darf niemand mehr in eine
/// Tabelle, ein Verzeichnis oder einen Schlüsselbund schreiben, den der Reset räumt.
/// Getragen wird diese Zusage an den **Schreib-Trichtern** — den aktor-isolierten
/// Repositories, die jeweils ihr eigenes `save()` besitzen. Nicht an den Startstellen:
/// Eine Aufzählung von Auslösern ist nur so vollständig wie der Tag, an dem sie
/// geschrieben wurde, und sie ist grundsätzlich nicht beweisbar — `DownloadAttempt`
/// etwa entsteht nicht über `insert`, sondern über einen Beziehungs-Anhang
/// (`DownloadRegistry+UnifiedSupport`). Ein Suchmuster über Einfüge-Aufrufe sähe das nie.
///
/// **Die Startstellen bleiben trotzdem** — aber als Bequemlichkeit, nicht als Beweis:
/// Ein Import, der gar nicht erst anläuft, ist besser als einer, der nach 50 MB
/// Netzverkehr an seinem ersten Speichern stirbt.
///
/// **Das Restfenster schließt eine Nachbedingung, kein Zustand.** Zwischen der Prüfung
/// eines Trichters und seinem `save()` kann die Sperre zufallen. Deshalb wiederholt
/// `AppResetEngine` als letzten Schritt beide Löschläufe (`AppResetStep.sweep`): Was
/// währenddessen doch noch landete, ist weg, bevor der Marker fällt.
///
/// Die Sperre lebt nur im Prozess. `AppResetEngine.run()` setzt sie bei jedem Eintritt
/// erneut. **Folge (B-897):** Ein frischer Prozess mit liegendem Reset-Zettel ist durch sie
/// nicht gesperrt, solange die Engine dort nicht lief. Wege ohne Oberfläche, die den Container
/// laden (Download-Dienst nach einem System-Weckruf), fragen deshalb vorher `AppResetLoadGate`. Scheitert ein Schritt, bleibt sie auf `.resetIncomplete` — absichtlich, damit
/// niemand in den halben Bestand schreibt. Der Fehler steht am persistierten Marker;
/// PR 3 zeigt ihn und bietet Wiederholen und Aufgeben.
///
/// Sie liegt in `IPTVModels`, weil sie ein Vertrag über genau die Typen ist, die dort
/// definiert sind — und weil sonst `IPTVDesignSystem` (Poster-Cache) sie nicht lesen
/// könnte, ohne die Abhängigkeitsrichtung umzudrehen.
public final class ActivityQuiesce: Sendable {
    public static let shared = ActivityQuiesce()

    /// Die eine Stelle, die jeder Schreibweg fragt. Vorgabe ist `shared`.
    ///
    /// **Tests:** `ActivityQuiesce.$current.withValue(gate)` setzen. Wer die Bindung
    /// vergisst, schaltet `.shared` und kann nachfolgende Tests im selben Prozess
    /// still blockieren — die Fehlermeldung zeigt dann nicht auf diesen Test.
    @TaskLocal public static var current: ActivityQuiesce = .shared

    private struct State {
        var reason: ActivityQuiesceReason?
        /// Zählt jedes `engage` (B-902). Wer eine lange Arbeit beginnt, merkt sich den
        /// Wert und schreibt am Ende nur, wenn er unverändert ist — so trägt auch eine nach der
        /// Freigabe eintreffende Antwort von vor dem Reset nichts mehr nach.
        var epoch: UInt64 = 0
        /// Laufende, zugelassene Schreibblöcke (`performGuardedWrite`).
        var writers = 0
    }

    private let box = Mutex(State())

    public init() {}

    /// Sperrt. **Wartet danach, bis bereits zugelassene Schreibblöcke fertig sind**:
    /// Prüfung und Schreiben eines Blocks sind damit gegenüber dem Reset atomar — kein Schreibvorgang,
    /// der vor der Sperre zugelassen wurde, landet nach dem Löschen.
    ///
    /// **Bewusst ohne Frist.** Ein Block ist eine synchrone Closure (`performGuardedWrite` nimmt keine
    /// `async`-Arbeit an): Er kann nicht an einem `await` aussetzen, nur vom System kurz verdrängt
    /// werden. Eine Frist hätte genau den Fall wieder geöffnet, gegen den das Warten schützt.
    /// Bedingung dafür: `engage` wird nie aus einem Schreibblock heraus gerufen.
    public func engage(_ reason: ActivityQuiesceReason = .resetInProgress) {
        box.withLock {
            $0.epoch &+= 1
            $0.reason = reason
        }
        while box.withLock({ $0.writers }) > 0 {
            usleep(500)
        }
    }

    /// Wie oft bisher gesperrt wurde. Unverändert heißt: Seit dem Merken lag kein Reset dazwischen.
    public var epoch: UInt64 {
        box.withLock { $0.epoch }
    }

    public func release() {
        box.withLock { $0.reason = nil }
    }

    public var blockReason: ActivityQuiesceReason? {
        box.withLock { $0.reason }
    }

    /// Führt `body` nur aus, wenn nicht gesperrt ist und seit `epoch` kein Reset begann — und meldet
    /// den Block als laufend, sodass ein gleichzeitiges `engage` auf sein Ende wartet. `body` läuft
    /// **ohne** gehaltene Sperre (er darf selbst `blockReason` lesen). `false`: nicht ausgeführt.
    @discardableResult
    public func performGuardedWrite(sinceEpoch epoch: UInt64, _ body: () throws -> Void) rethrows -> Bool {
        let admitted = box.withLock { state -> Bool in
            guard state.reason == nil, state.epoch == epoch else { return false }
            state.writers += 1
            return true
        }
        guard admitted else { return false }
        defer { box.withLock { $0.writers -= 1 } }
        try body()
        return true
    }

    /// Wie `performGuardedWrite(sinceEpoch:_:)`, wirft bei Ablehnung aber `ActivityQuiesced` mit dem
    /// tatsächlichen Grund aus derselben Sperre (`.resetInProgress` oder `.resetIncomplete`, B-933).
    public func performGuardedWriteOrThrow(sinceEpoch epoch: UInt64, _ body: () throws -> Void) throws {
        let failure: ActivityQuiesceReason? = box.withLock { state in
            if let reason = state.reason { return reason }
            if state.epoch != epoch { return .resetInProgress }
            state.writers += 1
            return nil
        }
        if let failure { throw ActivityQuiesced(reason: failure) }
        defer { box.withLock { $0.writers -= 1 } }
        try body()
    }

    public var isEngaged: Bool { blockReason != nil }

    /// Ob geschrieben oder gestartet werden darf. Das ist die prüfbare Aussage — nicht
    /// der Merker selbst.
    public func mayStart() -> Bool {
        blockReason == nil
    }
}

/// Ein Schreibvorgang oder Start wurde abgelehnt, weil ein Reset läuft oder unvollständig ist.
public struct ActivityQuiesced: Error, Equatable {
    public let reason: ActivityQuiesceReason

    public init(reason: ActivityQuiesceReason = .resetInProgress) {
        self.reason = reason
    }
}

/// Zwei Formen, eine Sperre — die Form folgt der Vertragsart, nicht dem Ort.
///
/// **Werfend** (`allowOrThrow`): alles, was ohnehin `throws` ist. Das sind die
/// SwiftData-Trichter unmittelbar vor ihrem `save()` und die Aufträge mit Ergebnis
/// (`SourceImporter.import`, `DownloadCoordinator.requestDownload`). Ein Schreibvorgang,
/// der nicht stattfand, muss ein sichtbarer Fehler sein; stiller Erfolg wäre eine Lüge.
///
/// **`refuse()`:** Startwege ohne `throws` — `ImportFlowController`,
/// `SourceSwitchCoordinator`. Sie legen die Ablehnung sichtbar ab (`lastStartRefusal`).
///
/// **Reine Datei-Caches verzichten still.** `PosterDiskStore` ist best-effort und meldet
/// heute schon nur `Bool`; ein werfender Bild-Cache wäre eine Vertragsänderung ohne Nutzen.
///
/// **Der Vertrag am Aufrufer:** Zwischen `allowOrThrow()` und dem `save()` darf kein
/// `await` liegen. Sonst prüft man einen Zustand und schreibt in einen anderen.
public enum ResetGate {
    public static func refuse() -> ActivityQuiesced? {
        guard let reason = ActivityQuiesce.current.blockReason else { return nil }
        return ActivityQuiesced(reason: reason)
    }

    public static func allowOrThrow() throws {
        if let refusal = refuse() { throw refusal }
    }

    /// Startwege ohne `throws` — Import und Quellenwechsel. Speichert die Ablehnung
    /// sichtbar; ein stiller No-op ohne dieses Feld wäre für PR 3 unsichtbar.
    @discardableResult
    public static func recordRefusal(_ slot: inout ActivityQuiesced?) -> Bool {
        if let refusal = refuse() {
            slot = refusal
            return true
        }
        slot = nil
        return false
    }

    /// Einstellungen, die der Reset als Domain löscht. Ein Schreiben danach wäre
    /// genau der Nachzügler, den das Nachfegen nicht kennt.
    public static func writeUnlessResetting(
        _ value: Any?,
        forKey key: String,
        defaults: UserDefaults = .standard
    ) {
        guard refuse() == nil else { return }
        defaults.set(value, forKey: key)
    }
}
