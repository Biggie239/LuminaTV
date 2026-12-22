import Foundation
import Synchronization

/// **Widerrufbare Sendefreigabe** für einen Abruf beim Abschnittsdienst (B-907, Plan 11, A2).
///
/// Die Sitzung gibt dem Dienst die Freigabe mit; der Dienst fragt sie vor der Zulassung, **startet den
/// Transport atomar unter ihr** (`performIfValid`) und fragt sie erneut vor dem Schreiben der Antwort. Ist sie
/// widerrufen, geht nichts ins Netz und nichts in die Tabelle, und das Ergebnis ist `nil` — auch wenn Versuch
/// und Item der Sitzung noch gültig scheinen (etwa unter der Jugendschutz-Abdeckung, die innerhalb desselben
/// Versuchs pausiert).
///
/// **Atomar:** Bei einer Freigabe aus `EpisodeSegmentPermitSource` laufen Prüfung und Start
/// des Transportauftrags unter **derselben** Sperre wie `revoke()`. Ist `revoke()` zurückgekehrt, kann danach
/// kein Auftrag mehr starten. Ein Auftrag, der vor dem Widerruf gestartet ist, ist schon unterwegs; seine Antwort
/// wird nicht geschrieben.
///
/// Das Objekt ist nur eine Prüfung „noch gültig?“. *Wer* widerruft (Abdeckung, Sperre, Verdrängung, Schalter
/// aus, Versuchswechsel), entscheidet die Sitzung (PR 3).
public struct EpisodeSegmentFetchPermit: Sendable {
    private let gate: @Sendable (() -> Void) -> Bool

    /// Freigabe aus einer einfachen Prüfung. **Nicht atomar** gegenüber einem Widerruf — für Tests und Aufrufer
    /// ohne Widerruf; die Sitzung nutzt `EpisodeSegmentPermitSource`.
    public init(isValid: @escaping @Sendable () -> Bool) {
        self.gate = { body in
            guard isValid() else { return false }
            body()
            return true
        }
    }

    /// Für `EpisodeSegmentPermitSource` (gleiche Datei); `internal`, damit kein Fremdmodul Freigaben ohne Quelle baut.
    init(gate: @escaping @Sendable (() -> Void) -> Bool) {
        self.gate = gate
    }

    public var isValid: Bool { gate {} }

    /// Führt `body` aus, **solange** die Freigabe gilt, und meldet, ob es lief. Bei einer Freigabe aus
    /// `EpisodeSegmentPermitSource` hält der Aufruf dafür die Sperre des Widerrufs: `body` muss kurz, synchron
    /// und ohne Rückruf in die Quelle sein.
    @discardableResult
    public func performIfValid(_ body: () -> Void) -> Bool {
        gate(body)
    }
}

/// Die widerrufbare Marke hinter den Freigaben: Eine Freigabe gilt, solange die Generation, bei der sie
/// ausgestellt wurde, noch die aktuelle ist. `revoke()` entwertet **alle** bis dahin ausgestellten Freigaben
/// auf einmal; danach ausgestellte gelten wieder.
public final class EpisodeSegmentPermitSource: Sendable {
    private let generation = Mutex<UInt64>(0)

    public init() {}

    /// Eine Freigabe für die aktuelle Generation.
    public func permit() -> EpisodeSegmentFetchPermit {
        let issued = generation.withLock { $0 }
        return EpisodeSegmentFetchPermit(gate: { [self] body in
            generation.withLock { current in
                guard current == issued else { return false }
                body()
                return true
            }
        })
    }

    /// Entwertet alle bisher ausgestellten Freigaben. Wartet dafür auf einen gerade unter der Sperre laufenden
    /// Transportstart.
    public func revoke() {
        generation.withLock { $0 &+= 1 }
    }
}

/// **Versiegelte Ausgabe** des Abschnittsdienstes (B-907, Plan-Nachtrag 2026-11-26): Zwischen der Rückkehr des
/// Dienstes und der Verwendung beim Aufrufer kann ein Widerruf oder Reset liegen. Die Marken sind deshalb nur
/// über `apply` entnehmbar — unter Reset-Schutz und der Widerrufssperre derselben Freigabe.
///
/// **Vertrag für den Aufrufer (PR 3):** Marken nur in `apply` übernehmen; der Körper ist kurz, synchron und ruft
/// weder `revoke()` noch einen Reset auf. Beim Widerruf räumt der Aufrufer übernommene Marken selbst.
public struct EpisodeSegmentDelivery: Sendable {
    let segments: EpisodeSegments?
    let permit: EpisodeSegmentFetchPermit
    let quiesce: ActivityQuiesce
    let epoch: UInt64

    /// Öffentlich, weil der Dienst (`IPTVMetadata`) in einem anderen Modul als der Typ liegt (B-907 PR 3).
    public init(segments: EpisodeSegments?, permit: EpisodeSegmentFetchPermit, quiesce: ActivityQuiesce, epoch: UInt64) {
        self.segments = segments
        self.permit = permit
        self.quiesce = quiesce
        self.epoch = epoch
    }

    /// `true`, wenn Marken vorlagen und `body` sie bekommen hat.
    @discardableResult
    public func apply(_ body: (EpisodeSegments) -> Void) -> Bool {
        guard let segments else { return false }
        var ran = false
        quiesce.performGuardedWrite(sinceEpoch: epoch) {
            ran = permit.performIfValid { body(segments) }
        }
        return ran
    }
}
