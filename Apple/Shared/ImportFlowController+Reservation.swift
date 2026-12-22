import Foundation
import OSLog
import IPTVSync

/// Reservierung „höchstens ein Import je Quelle" (Plan 2026-09-03 „Import-Reservierung") —
/// ausgelagert nach dem T-007-Muster (`ImportFlowController+Progress.swift`), analog zur
/// SwiftLint-Dateilängengrenze auch der Grund für `ImportFlowController+Types.swift`.
///
/// **Warum das überhaupt gebaut wird, obwohl das Szenario heute unerreichbar ist.** Die gebaute
/// App enthält keinen `UIApplicationSceneManifest`-Eintrag — geprüft in der `Info.plist` des
/// gebauten `.app`, nicht nur im Quelltext. Ohne diesen Schlüssel öffnet iPadOS keine zweite Szene,
/// `ImportFlowController` entsteht also faktisch nur einmal je Prozess (Mehrfenster ist bewusst
/// aus und bleibt aus, `Design.md:21`). Die Reservierung ist trotzdem Absicherung: Sie schließt die
/// Fehlerklasse „zwei gleichzeitige Importe derselben Quelle" strukturell, damit sie nicht
/// erneut auftaucht, falls Mehrfenster je aktiviert wird oder ein künftiger
/// Aufrufer die bestehenden Türen umgeht.
///
/// **Kein Konflikt-Hinweis in der Oberfläche (Entscheid im Zuge der Umsetzung).** Ohne ein zweites
/// Fenster gäbe es niemanden, dem eine Meldung „wird bereits aktualisiert" angezeigt werden könnte
/// — sie wäre unerreichbarer Code samt zwei Lokalisierungsschlüsseln auf Vorrat. Ein abgelehnter
/// Start wird stattdessen protokolliert.
extension ImportFlowController {
    /// Reserviert `sourceID` für diese Instanz oder protokolliert den abgelehnten Start. `context`
    /// benennt nur die aufrufende Tür (`start`, `start(sources:)`, `retry`, `advanceOrFinish`) für
    /// die Log-Zeile.
    func reserveOrLog(sourceID: UUID, context: String) -> SourceImportReservation? {
        guard let reservation = SourceImportReservations.shared.reserve(sourceID: sourceID, owner: reservationOwner) else {
            Log.importReservation.info("Start abgelehnt (\(context, privacy: .public)): Quelle \(sourceID, privacy: .public) wird bereits von einer anderen Instanz importiert")
            return nil
        }
        return reservation
    }
}
