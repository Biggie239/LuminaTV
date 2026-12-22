import Foundation
import SwiftData

/// Die Nachricht „auf einem anderen Gerät wurde zurückgesetzt" (B-743).
///
/// **Sie ist eine Erklärung, kein Befehl.** Der Reset löscht die synchronisierten Zeilen, und
/// CloudKit trägt diese Löschung schon heute auf jedes Gerät. Das Zweitgerät verliert dadurch
/// seine Quellen, behält aber den vollständigen lokalen Katalog, die Poster, die quellenbezogenen
/// Einstellungen, die verwaisten Zugänge und die Downloads. Es sagt nach außen „leer" und trägt
/// innen den halben Anbieter mit sich. Diese Zeile sagt dem Zweitgerät, warum seine Quellen weg
/// sind, damit es den Rest ebenfalls aufräumen kann.
///
/// **Warum dieser Typ bewusst NICHT in der Löschabdeckung steht** (`AppResetSyncedCoverage`):
/// Er ist der einzige synchronisierte Typ, den der Reset stehen lassen muss — sonst löschte er
/// seine eigene Nachricht, bevor sie ein anderes Gerät erreicht. Dass das eine Entscheidung ist
/// und kein Vergessen, belegt die ausdrückliche Einordnung in `ResetWriteCoverage`.
///
/// **Kein Gerätename** (Entscheid 2 der Grill-Session 2026-08-24) und keine Vorrats-Spalten
/// (Lehre aus B-726: ein reserviertes Feld für einen ungeprüften Entwurf musste zurückgenommen
/// werden). Drei Felder, jedes mit einem Leser.
///
/// CloudKit-Konventionen wie bei den übrigen synchronisierten Typen: Defaults auf allen
/// Attributen, kein `@Attribute(.unique)` (Architekturregel 5).
@Model
public final class ResetSignal {
    /// Die Reset-Nummer. Vergeben vom Auslöser als `max(sichtbare Signale, eigener Cursor) + 1`.
    ///
    /// Es gibt bewusst keinen zentralen Zähler und keine Eindeutigkeit. Setzen zwei Geräte
    /// gleichzeitig oder offline zurück, vergeben beide dieselbe Nummer — beide haben danach
    /// denselben Cursor und ignorieren das fremde Signal, was richtig ist, denn beide sind
    /// ohnehin frisch. Ein Drittgerät sieht zwei Zeilen mit derselben Nummer und führt genau
    /// einen Lauf mit der stärksten Wirkung aus.
    public var number: Int = 0

    /// Stellung des Schalters „Andere Geräte vollständig zurücksetzen" beim Auslöser
    /// (B-803: nach ausdrücklicher Cloud-Auswahl, ab Werk aus, merkt sich nichts).
    ///
    /// `true` heißt: Das empfangende Gerät räumt zusätzlich Downloads und allgemeine
    /// Geräteeinstellungen. `false` heißt: nur der halbe Zustand aus der Kopfdoku — Katalog,
    /// Poster, quellenbezogene Einstellungen, verwaiste Zugänge. Das ist Fehlerbehebung und
    /// deshalb keine Wahl (Entscheid 4).
    public var wipesDeviceState: Bool = false

    /// Die lokale Uhr des Auslösers beim Schreiben.
    ///
    /// **Einziger Leser ist der Schutz frisch installierter Geräte** (Entscheid 9): Ein Signal,
    /// das älter ist als die Basislinie dieser Installation, wird adoptiert statt ausgeführt.
    /// Für die Reihenfolge ist ausschließlich `number` zuständig — eine Uhr über Gerätegrenzen
    /// hinweg trägt keine Ordnung.
    public var createdAt: Date = Date()

    public init(number: Int, wipesDeviceState: Bool, createdAt: Date) {
        self.number = number
        self.wipesDeviceState = wipesDeviceState
        self.createdAt = createdAt
    }
}
