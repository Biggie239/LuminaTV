import Foundation
import SwiftData
import IPTVModels
import IPTVSync

/// Sieht nach, ob auf einem anderen Gerät zurückgesetzt wurde (B-743).
///
/// **Was er ist:** ein Leser. Er holt die sichtbaren Nachrichten, fragt die reine
/// Entscheidungsfunktion und meldet das Ergebnis. Die Entscheidung selbst liegt in
/// `ResetSignalDecider` und ist dort über Werten geprüft — hier steht nur, *wann* gefragt wird
/// und was mit der Antwort geschieht.
///
/// **Wann gefragt wird** (§5.3 des Plans): nach der Marker-Prüfung beim Start, bei jedem
/// Aktivwerden der App und nach jedem erfolgreichen CloudKit-Import. Drei Zeitpunkte, weil der
/// Spiegel keinen zugesicherten Takt hat — die Nachricht kann Sekunden bis Minuten nach dem Start
/// eintreffen. **Kein Text verspricht „sofort beim Öffnen"** (§12 Punkt 1).
///
/// **Der Marker hat immer Vorrang.** Ein eigener laufender, steckengebliebener oder aufgegebener
/// Reset wird zuerst zu Ende gebracht; erst in Phase `.released` schaut dieses Gerät nach fremden
/// Nachrichten. Sonst überschrieben sich zwei Läufe im selben Marker.
@MainActor
@Observable
final class ResetSignalMonitor {
    /// Der Lauf, den die Erklärkarte nach dem Bestätigen starten soll. `nil` heißt: nichts zu tun.
    private(set) var pendingScope: AppResetScope?

    /// Verhindert, dass zwei gleichzeitige Prüfungen (Start und Aktivwerden treffen sich) beide
    /// dieselbe Nachricht melden.
    private var isChecking = false

    private let cursorStore: any ResetSignalCursorStoring

    init(cursorStore: any ResetSignalCursorStoring) {
        self.cursorStore = cursorStore
    }

    /// Eine Prüfung. `container` ist der bereits offene Store — der Monitor öffnet keinen eigenen.
    ///
    /// **Fehler beim Lesen des Cursors werden bewusst geschluckt und führen zu „nichts tun".**
    /// Ein unlesbarer Cursor darf keinen Reset auslösen; er ist die Schutzbarriere, und ohne sie
    /// gilt die sichere Richtung. Der Fehler wiederholt sich beim nächsten Prüfzeitpunkt ohnehin.
    func check(container: ModelContainer, ownMarkerIsBusy: Bool) {
        guard !isChecking, pendingScope == nil else { return }
        isChecking = true
        defer { isChecking = false }

        let cursor: ResetSignalCursor?
        do {
            cursor = try cursorStore.load()
        } catch {
            return
        }

        let signale: [ResetSignalSighting]
        do {
            signale = try AppResetEngine.sightings(in: ModelContext(container))
        } catch {
            return
        }

        switch ResetSignalDecider.decide(
            cursor: cursor, signals: signale, ownMarkerIsBusy: ownMarkerIsBusy
        ) {
        case .nichts:
            return
        case .adoptieren(let number):
            // Still. Kein Lauf, keine Karte — der Reset ist an diesem Gerät vorbeigegangen.
            //
            // **Die Basislinie fällt hier auf JETZT zurück, nicht auf die Epoche**.
            // Ein Gerät ohne Cursor, das hier adoptiert, ist ab
            // diesem Moment eingerichtet; eine Basislinie in der fernen Vergangenheit ließe
            // jedes später eintreffende alte Signal als „neu" gelten und ausführen. Der Aufrufer
            // prüft ohnehin erst nach dem Onboarding — dies ist die zweite Absicherung, weil
            // der Fehler sonst nur an einer einzigen Aufrufreihenfolge hängt.
            try? cursorStore.save(
                ResetSignalCursor(
                    executedNumber: number,
                    baselineDate: cursor?.baselineDate ?? Date()
                )
            )
        case .ausfuehren(let scope):
            pendingScope = scope
        }
    }

    /// Nach dem Start des Laufs: Die Meldung ist verbraucht.
    func consumePendingScope() -> AppResetScope? {
        defer { pendingScope = nil }
        return pendingScope
    }

    /// Schreibt die Basislinie beim Abschluss des Onboardings (Entscheid 9, §5.4).
    ///
    /// **Ein Gerät ohne Cursor gilt als frisch und holt nichts nach.** Diese Zeile macht aus dem
    /// frischen Gerät ein eingerichtetes: Ab jetzt gelten Nachrichten, die danach entstehen. Alles
    /// Ältere wird adoptiert statt ausgeführt — sonst holte eine frische Installation den Reset
    /// eines fremden Geräts nach, der sie nie betroffen hat.
    ///
    /// Ein bereits vorhandener Cursor wird **nicht** überschrieben: Wer das Onboarding ein zweites
    /// Mal durchläuft (nach einem Reset), hat seinen Stand schon.
    func writeBaselineIfNeeded(container: ModelContainer) {
        guard (try? cursorStore.load()) == nil else { return }
        let hoechste = ((try? AppResetEngine.sightings(in: ModelContext(container))) ?? [])
            .map(\.number).max() ?? 0
        try? cursorStore.save(
            ResetSignalCursor(executedNumber: hoechste, baselineDate: Date())
        )
    }
}
