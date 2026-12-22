import Foundation

/// Beweis, dass eine Quelle für GENAU einen Eigentümer reserviert ist — der App-Code sieht nie die
/// `ImportActivityRegistry` selbst, nur dieses Wertobjekt (Plan 2026-09-03 „Import-Reservierung"
/// §3.1, Muster `AutoRefreshTicket`).
public struct SourceImportReservation: Sendable {
    let sourceID: UUID
    let token: ImportReservationToken

    // Kein eigener Init: wie bei `AutoRefreshTicket` ist der synthetisierte memberwise Init bereits
    // `internal` (die geringste Sichtbarkeit seiner Felder) — genau die Grenze, die den App-Code
    // draußen hält. `SourceImportReservations.reserve(sourceID:owner:)` ist der einzige Weg dorthin.
}

/// Öffentliche Fassade auf die Reservierung „höchstens ein Import je Quelle" (Plan 2026-09-03,
/// §3.1). Sitzt neben `AutoRefreshArbiter` auf derselben `ImportActivityRegistry`, beantwortet aber
/// eine andere Frage: Der Arbiter prüft, ob eine VOR dem Lesen eines Zeitstempels getroffene
/// Entscheidung noch gilt; diese Fassade entscheidet, ob JETZT — synchron, ohne vorheriges Lesen —
/// ein Import für eine Quelle entstehen darf. `ImportFlowController` ist die einzige App-seitige
/// Stelle, die Importe erzeugt (`SourceImporter.import` liegt nur dort), eine Reservierung dort
/// deckt also alle App-Wege ab, ohne `SourceImporter` selbst anzufassen.
public final class SourceImportReservations: Sendable {
    public static let shared = SourceImportReservations()

    private let registry: ImportActivityRegistry

    /// Injizierbare Registry, damit Tests ohne den prozessweiten Singleton auskommen (Muster
    /// `AutoRefreshArbiter.swift:44`, dessen Registry-Konstruktor bereits testbar ist).
    init(registry: ImportActivityRegistry = .shared) {
        self.registry = registry
    }

    /// Reserviert `sourceID` für `owner`. Frei oder vom selben Eigentümer gehalten → ein Token;
    /// fremder Eigentümer hält sie schon → `nil`. Der Eigentümer ist bewusst eine `UUID` je
    /// Controller-**Instanz**, nicht `ObjectIdentifier`: Eine freigegebene Adresse kann an eine
    /// neue Instanz gehen, die dann fälschlich als derselbe Eigentümer durchkäme.
    public func reserve(sourceID: UUID, owner: UUID) -> SourceImportReservation? {
        guard let token = registry.reserve(sourceID: sourceID, owner: owner) else { return nil }
        return SourceImportReservation(sourceID: sourceID, token: token)
    }

    /// Gibt frei — nur wenn Eigentümer UND Generation noch zum aktuellen Zustand passen, sonst
    /// No-op (siehe `ImportActivityRegistry.release(_:)`).
    public func release(_ reservation: SourceImportReservation) {
        registry.release(reservation.token)
    }

    /// Hält gerade irgendjemand eine Reservierung dieser Quelle? Nur für Tests und Diagnose —
    /// trägt keinen Ausschluss im Produktivpfad, der stützt sich allein auf `reserve`.
    public func isReserved(sourceID: UUID) -> Bool {
        registry.isReserved(sourceID: sourceID)
    }
}
