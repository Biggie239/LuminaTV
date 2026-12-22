import Foundation
import Testing
@testable import IPTVSync

/// Reservierung „höchstens ein Import je Quelle" (Plan 2026-09-03 „Import-Reservierung", §3.1) —
/// eine Absicherung: `ImportFlowController` entsteht je Fenster (`@State` in `AppRootView`), und
/// Mehrfenster ist bewusst aus (kein `UIApplicationSceneManifest`, `Design.md:21`). Das
/// Szenario paralleler Importe ist auf dem ausgelieferten Stand deshalb
/// nicht erreichbar; die Reservierung schließt die Fehlerklasse trotzdem strukturell, damit sie
/// nicht wiederkehrt.
///
/// Jeder Test baut sich eine eigene `ImportActivityRegistry`-Instanz statt des prozessweiten
/// Singletons (Muster `ImportActivityGateTests.swift:49`, `AutoRefreshArbiterTests.swift`).
@Suite struct SourceImportReservationTests {
    @Test func reservingAFreeSourceReturnsAToken() {
        let reservations = SourceImportReservations(registry: ImportActivityRegistry())
        #expect(reservations.reserve(sourceID: UUID(), owner: UUID()) != nil)
    }

    @Test func aForeignOwnerCannotReserveAnAlreadyHeldSource() {
        let reservations = SourceImportReservations(registry: ImportActivityRegistry())
        let sourceID = UUID()
        _ = reservations.reserve(sourceID: sourceID, owner: UUID())

        #expect(reservations.reserve(sourceID: sourceID, owner: UUID()) == nil)
    }

    @Test func afterReleaseTheSourceIsFreeAgain() throws {
        let reservations = SourceImportReservations(registry: ImportActivityRegistry())
        let sourceID = UUID()
        let first = try #require(reservations.reserve(sourceID: sourceID, owner: UUID()))

        reservations.release(first)

        #expect(reservations.reserve(sourceID: sourceID, owner: UUID()) != nil)
    }

    /// Wiedereintritt (§3.3 des Plans): „Abbrechen, sofort erneut Aktualisieren" hält die alte
    /// Reservierung noch — der abgebrochene Task läuft kooperativ nach. Derselbe Eigentümer darf
    /// trotzdem erneut reservieren, sonst würde der zweite Tipp einen Import ablehnen, den der
    /// Nutzer gerade selbst beendet hat. Die neue Reservierung trägt eine höhere Generation; die
    /// Freigabe der alten (der nachlaufende Task) ist danach ein No-op.
    @Test func theSameOwnerMayReenterWithAnIncrementedGeneration() throws {
        let reservations = SourceImportReservations(registry: ImportActivityRegistry())
        let sourceID = UUID()
        let owner = UUID()
        let first = try #require(reservations.reserve(sourceID: sourceID, owner: owner))
        let second = try #require(reservations.reserve(sourceID: sourceID, owner: owner))

        reservations.release(first)
        #expect(reservations.isReserved(sourceID: sourceID) == true, "die Freigabe der alten Generation darf die neue nicht mit räumen")

        reservations.release(second)
        #expect(reservations.isReserved(sourceID: sourceID) == false)
    }

    /// „Fremder oder veralteter Token gibt nie frei" — beide Fälle im selben Test, weil sie
    /// dieselbe Prüfung im Registry-Code treffen (`release(_:)`: Eigentümer UND Generation müssen
    /// passen). Über `@testable` konstruiert, weil der öffentliche Weg gar keinen falschen Token
    /// hergeben kann — genau das ist die Zusicherung, die hier belegt wird.
    @Test func releaseNeverSucceedsWithAForeignOwnerOrAStaleGeneration() throws {
        let registry = ImportActivityRegistry()
        let sourceID = UUID()
        let owner = UUID()
        let stranger = UUID()

        let real = try #require(registry.reserve(sourceID: sourceID, owner: owner))

        let foreignToken = ImportReservationToken(sourceID: sourceID, owner: stranger, generation: real.generation)
        registry.release(foreignToken)
        #expect(registry.isReserved(sourceID: sourceID) == true, "ein fremder Token darf die echte Reservierung nicht aufheben")

        let staleToken = ImportReservationToken(sourceID: sourceID, owner: owner, generation: real.generation - 1)
        registry.release(staleToken)
        #expect(registry.isReserved(sourceID: sourceID) == true, "eine veraltete Generation darf die aktuelle nicht aufheben")

        registry.release(real)
        #expect(registry.isReserved(sourceID: sourceID) == false)
    }

    /// `isImporting` bleibt an `activeImports` gebunden — eine bloße Reservierung ohne
    /// `SourceImporter.import` (der die Registry erst über `begin` bespielt) ist noch kein
    /// laufender Import; die Heil-Pfade dürfen dadurch nicht blockiert werden.
    @Test func isImportingStaysFalseDuringAMereReservation() {
        let registry = ImportActivityRegistry()
        let sourceID = UUID()

        _ = registry.reserve(sourceID: sourceID, owner: UUID())

        #expect(registry.isImporting(sourceID: sourceID) == false)
    }

    @Test func reservationsAreIndependentPerSource() {
        let reservations = SourceImportReservations(registry: ImportActivityRegistry())
        let first = UUID()
        let second = UUID()
        _ = reservations.reserve(sourceID: first, owner: UUID())

        #expect(reservations.reserve(sourceID: second, owner: UUID()) != nil)
    }

    /// Eine erfolgreiche Reservierung erhöht die Epoche — ein vorher gezogenes `AutoRefreshTicket`
    /// muss den Wechsel sehen, auch wenn daraus (noch) kein echter Import wurde.
    @Test func reservingASourceInvalidatesAPreviouslyDrawnAutoRefreshTicket() {
        let registry = ImportActivityRegistry()
        let arbiter = AutoRefreshArbiter(registry: registry, rearmInterval: 3_600)
        let sourceID = UUID()

        let ticket = arbiter.beginEvaluation(sourceID: sourceID)
        _ = registry.reserve(sourceID: sourceID, owner: UUID())

        #expect(arbiter.claim(ticket, now: Date(timeIntervalSince1970: 0)) == false)
    }

    /// Dasselbe für einen Heil-Scan-Token: Reservieren UND Freigeben müssen beide die Epoche
    /// bewegen, sonst könnte ein Heal zwischen beiden Schritten unbemerkt hindurchschreiben.
    @Test func reservingAndReleasingASourceInvalidatesAPreviouslyDrawnScanToken() throws {
        let registry = ImportActivityRegistry()
        let reservations = SourceImportReservations(registry: registry)
        let sourceID = UUID()

        let scanToken = registry.beginScan(sourceID: sourceID)
        let reservation = try #require(reservations.reserve(sourceID: sourceID, owner: UUID()))
        reservations.release(reservation)

        #expect(registry.mayCommit(scanToken) == false)
    }
}
