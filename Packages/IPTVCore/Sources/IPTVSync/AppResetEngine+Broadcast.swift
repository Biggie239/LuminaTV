import Foundation
import SwiftData
import IPTVModels

extension AppResetEngine {
    /// Startet einen Lauf für den angegebenen Scope (B-743).
    ///
    /// `nil` heißt „wie bisher": die Alt-Folge ohne Broadcast. Der Scope wird beim Anlegen des
    /// Markers festgeschrieben, damit ein Absturz mitten im Lauf beim nächsten Start mit dem
    /// **richtigen** Plan und der richtigen Nummer fortgesetzt wird. Ein bereits laufender Marker
    /// behält seinen Scope — ein zweites `run()` darf den Auftrag nicht umschreiben.
    public func run(scope: AppResetScope?) async throws {
        pendingScope = scope
        try await run()
    }

    /// **Cursor vor `clear()`** (Fallstrick 3 des Plans).
    ///
    /// Ein ferngesteuerter Lauf, dessen Marker fällt, bevor der Cursor steht, käme beim nächsten
    /// Start als „neues Signal" wieder — und das immer wieder. Scheitert das Schreiben, bleibt
    /// die Sperre zu und die Fehlerkarte steht: fail-closed statt eines „fertig", das den
    /// Neustart nicht überlebt.
    func commitCursorIfRemote(state: inout AppResetPersistedState) throws {
        guard let number = state.scope?.remoteNumber else { return }
        do {
            try commitCursor(number: number)
        } catch {
            let mapped = AppResetError.wrap(error, during: .sweep)
            state.lastFailure = mapped
            state.failedStep = .sweep
            state.failureCount += 1
            try? stateStore.save(state)
            ActivityQuiesce.current.engage(.resetIncomplete)
            throw mapped
        }
    }

    /// Schreibt die Nachricht an die anderen Geräte (B-743) — **nur** im eigenen Lauf und dort
    /// als letzter Schritt.
    ///
    /// **Die Reihenfolge ist der Vertrag** (Fallstrick 3 des Plans): erst Cursor := N
    /// festschreiben, **dann** die Zeile einfügen und sichern. Stürzt es dazwischen ab, wird beim
    /// Fortsetzen neu gerechnet — `max(sichtbare Signale, Cursor) + 1` ergibt dann N+1, also eine
    /// verschenkte Nummer und kein Fehlverhalten. Umgekehrt wäre es ein Selbst-Trigger: Läge die
    /// Zeile vor dem Cursor, sähe das eigene Gerät beim nächsten Start seine eigene Nachricht als
    /// neu und setzte sich erneut zurück.
    ///
    /// **Idempotenz beim Fortsetzen:** Doppelte Zeilen gleicher Nummer sind zulässig; Leser
    /// vergleichen ausschließlich Nummern.
    func broadcastResetSignal(scope: AppResetScope?) throws {
        guard case .own(let wipesDeviceState) = scope else {
            // Ein ferngesteuerter Lauf broadcastet nie — sonst entstünde eine Kaskade über alle
            // Geräte. Dass dieser Schritt dort gar nicht im Plan steht, ist die eigentliche
            // Absicherung; dieser Guard ist die zweite und verhindert stilles Fehlverhalten,
            // falls jemand den Schritt künftig anderswo einhängt.
            throw AppResetError.wrap(BroadcastError.nichtDerEigeneLauf, during: .broadcast)
        }
        guard let cursorStore else {
            // Ohne Cursor-Store gäbe es keinen Ort, an dem die vergebene Nummer den Reset
            // überlebt. Eine Nachricht ohne festgeschriebenen Cursor triebe genau das eigene
            // Gerät in den Selbst-Trigger — deshalb lieber sichtbar scheitern als still senden.
            throw AppResetError.wrap(BroadcastError.keinCursorSpeicher, during: .broadcast)
        }

        let context = ModelContext(container)
        let sichtbar = try Self.sightings(in: context)
        let cursor = try cursorStore.load()
        let nummer = ResetSignalDecider.nextNumber(cursor: cursor, signals: sichtbar)

        // Schritt 1: Cursor festschreiben. Ab hier ignoriert dieses Gerät die eigene Nachricht.
        try cursorStore.save(
            ResetSignalCursor(
                executedNumber: nummer,
                baselineDate: cursor?.baselineDate ?? Date(timeIntervalSince1970: 0)
            )
        )

        // Schritt 2: Die Nachricht. **Bewusst mit gewöhnlichem `save()`** statt über
        // `saveUnlessResetting()`: Die Reset-Sperre steht in diesem Moment, und sie gehört
        // diesem Lauf selbst. Der getorte Weg würde den eigenen letzten Schritt abweisen.
        context.insert(
            ResetSignal(number: nummer, wipesDeviceState: wipesDeviceState, createdAt: Date())
        )
        try context.save()
    }

    /// Die sichtbaren Signale als Werte — gedeckelt und absteigend nach Nummer (Architekturregel 7,
    /// auch wenn diese Tabelle winzig ist).
    public static func sightings(in context: ModelContext, limit: Int = 64) throws -> [ResetSignalSighting] {
        var descriptor = FetchDescriptor<ResetSignal>(
            sortBy: [SortDescriptor(\ResetSignal.number, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return try context.fetch(descriptor).map {
            ResetSignalSighting(
                number: $0.number, wipesDeviceState: $0.wipesDeviceState, createdAt: $0.createdAt
            )
        }
    }

    /// **Der eine fail-closed Schreibweg für die Nummer.**
    ///
    /// Drei Wege enden hier: der erfolgreiche Fernlauf, das Aufgeben eines Fernlaufs und der
    /// Broadcast des eigenen Laufs. Vorher gab es zwei widersprüchliche Verhalten — der Broadcast
    /// scheiterte laut, der Fernabschluss schwieg. Genau diese Lücke ließ einen Fernlauf ohne
    /// Cursor erfolgreich abschließen und seinen Marker löschen; beim nächsten Signal-Check wäre
    /// dieselbe Zeile wieder neu gewesen.
    ///
    /// **Ein fehlender Cursor ist für einen Fern-Scope ein Fehler, nie ein stilles Nichts.** Nur
    /// Läufe ohne Scope — der eigene Alt-Lauf — dürfen ohne ihn zu Ende gehen.
    ///
    /// Die Basislinie bleibt erhalten: Sie sagt, ab wann dieses Gerät Signale für sich gelten
    /// lässt, und das ändert ein ausgeführter oder aufgegebener Lauf nicht.
    func commitCursor(number: Int) throws {
        try ResetSignalCursorCommit.commit(number: number, to: cursorStore)
    }

    /// Aufgeben eines ferngesteuerten Laufs schreibt den Cursor ebenfalls (Entscheid 12 des
    /// Plans: der Vorgang kommt nicht wieder).
    ///
    /// Ohne das sähe der Monitor beim nächsten Start dieselbe Zeile erneut als neu und böte
    /// einen Reset an, den der Nutzer ausdrücklich aufgegeben hat. Scheitert das Schreiben,
    /// wirft dieser Weg — die Sperre bleibt dann zu, was richtig ist: Ein „aufgegeben", das den
    /// Neustart nicht überlebt, wäre schlimmer als eine sichtbare Fehlermeldung.
    func commitCursorOnAbandon(state: AppResetPersistedState) throws {
        guard let number = state.scope?.remoteNumber else { return }
        try commitCursor(number: number)
    }

    enum BroadcastError: Error, Equatable {
        case nichtDerEigeneLauf
        case keinCursorSpeicher
    }
}
