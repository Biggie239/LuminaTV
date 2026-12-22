import Foundation
import Synchronization

/// Welche Quellen gerade importiert werden — der EINE Begriff, den jeder Heil-Pfad konsultiert
/// (B-609).
///
/// **Warum es das gibt.** Abgeleitete Bestände (`CachedSeries`, `CachedChannelGroup`) werden beim
/// LESEN geheilt, wenn sie fehlen oder veraltet wirken. Ein Import macht sie zwischenzeitlich
/// genau das: Er löscht die alten Zeilen und schreibt die neuen erst am Ende. Die Healer laufen
/// dabei auf EIGENEN Repository-Aktoren mit eigenem `ModelContext` auf demselben Store — es gibt
/// also zwei Schreiber auf denselben Zeilen, und der Healer kann NACH dem Import fertig werden
/// und dessen korrekte Zähler mit denen eines Teilbestands überschreiben. Das überlebt einen
/// ansonsten erfolgreichen Import.
///
/// **Warum eine gemeinsame Registry und keine Sperre je Healer.** Die erste Fassung saß im
/// `SeriesDirectoryHealCoordinator` und bewachte damit den AUSLÖSER statt die MUTATION. Der
/// Gruppen-Heal hat gar keinen Coordinator — er sitzt synchron im Lesepfad von
/// `groups(sourceIDs:kind:)` und war deshalb per Konstruktion nie abgedeckt. Ein Begriff an einer
/// Stelle schließt die Klasse; zwei Sperren an zwei Auslösern hätten die nächste Fundstelle nur
/// verschoben.
///
/// **Warum nicht persistiert.** Das Rennen ist rein prozess-intern — kein zweiter Prozess
/// schreibt hier. Ein persistiertes „Import läuft"-Flag wäre Zustand ohne Lebensdauer-Bindung:
/// Nach einem Absturz bliebe es gesetzt und blockierte die Heilung dauerhaft. Diese Menge stirbt
/// mit dem Prozess, und danach ist der fehlende Ableitungs-Stempel wieder das richtige Signal.
///
/// **Warum `Mutex` und kein Aktor.** `ChannelGroupDirectory.heal` ist eine synchrone Funktion
/// innerhalb eines `@ModelActor`. Ein `await` auf einen anderen Aktor würde `groups(sourceIDs:kind:)`
/// und jeden seiner acht Aufrufer auf `async` umstellen — für eine Abfrage, die einen
/// Set-Lookup kostet.
///
/// **Warum eine Epoche und keine Momentaufnahme.** Siehe `mayCommit` — ein Import, der komplett
/// innerhalb eines Heal-Scans liegt, ist am Ende des Scans nicht mehr „aktiv" und wäre für eine
/// reine Ja/Nein-Abfrage unsichtbar.

/// Zustand einer Quelle: wie viele Importe gerade laufen, und wie oft sich das seit jeher
/// geändert hat.
private struct ImportActivityState {
    /// **Zähler statt Menge**: `SourceImporter` ist `public` und `Sendable`
    /// und verbietet nebenläufige Aufrufe nicht. Überlappen zwei Importe derselben Quelle, fielen
    /// beide `begin`-Aufrufe in einer Menge zu EINEM Eintrag zusammen — der zuerst fertige Import
    /// hätte ihn entfernt, während der zweite noch schreibt.
    var activeImports = 0
    /// **Epoche**: steigt bei JEDEM `begin` UND JEDEM `end` — seit dem Plan
    /// „Import-Reservierung" (2026-09-03, §3.1) auch bei JEDER erfolgreichen `reserve` UND JEDER
    /// wirksamen `release`. Sonst sähe ein vorher gezogenes `AutoRefreshTicket` nur einen echten
    /// Import, nicht den Reservierungswechsel, der ihm zuvorkam. Wird nie zurückgesetzt, auch
    /// nicht wenn `activeImports` auf 0 fällt — sonst vergliche ein alter Token gegen eine
    /// frische 0 und käme fälschlich durch.
    var epoch = 0
    /// **Fenster-Epoche** (B-908): steigt nur bei `begin` und `end`, also genau mit dem tatsächlichen Importfenster —
    /// nicht bei `reserve`/`release`. Wer wissen will, ob ein Importfenster dazwischenlag (der Abschluss der Titelkennungs-Reparatur),
    /// fragt sie; eine Reservierung ohne Fenster (App-Start eines Imports, der nie öffnet oder schon geendet hat) ändert sie nicht.
    var windowEpoch = 0
    /// **Reservierung „höchstens ein Import je Quelle"** (Plan 2026-09-03, §3.1) — unabhängig von
    /// `activeImports`: `ImportFlowController.start` nimmt sie synchron, lange BEVOR
    /// `SourceImporter.import` die Registry überhaupt über `begin` bespielt (siehe dortige
    /// Türreihenfolge). `nil` heißt frei. Beantwortet eine ANDERE Frage als `activeImports` —
    /// „darf jetzt gestartet werden" statt „läuft gerade etwas" — deshalb ein eigenes Feld statt
    /// einer Ableitung daraus.
    var reservation: (owner: UUID, generation: Int)?
}

/// Beweis, dass zwischen Scan-Beginn und Commit kein Import dazwischenkam. Trägt bewusst die
/// `sourceID` mit sich, damit ein Token nicht versehentlich gegen eine andere Quelle geprüft wird.
///
/// **Explizit `Sendable`** (B-773, `AutoRefreshTicket`): Der Token wird ab jetzt auch in einem
/// öffentlichen, `Sendable`-Wertobjekt außerhalb dieser Datei gehalten. Beide Felder sind Value
/// Types ohne eigenen Zustand — die Konformität ist reine Feststellung, kein Verhaltenswechsel.
struct ImportActivityScanToken: Sendable {
    let sourceID: UUID
    let epoch: Int
}

/// Beweis einer Reservierung — paketintern, analog zu `ImportActivityScanToken` (Plan 2026-09-03,
/// §3.1, Muster `AutoRefreshTicket`). Die öffentliche Fassade `SourceImportReservation`
/// (`SourceImportReservations.swift`) hält genau diesen Token, ohne ihn nach außen zu zeigen.
struct ImportReservationToken: Sendable {
    let sourceID: UUID
    let owner: UUID
    let generation: Int
}

final class ImportActivityRegistry: Sendable {
    static let shared = ImportActivityRegistry()

    private let states = Mutex<[UUID: ImportActivityState]>([:])

    func begin(sourceID: UUID) {
        states.withLock { states in
            var state = states[sourceID] ?? ImportActivityState()
            state.activeImports += 1
            state.epoch += 1
            state.windowEpoch += 1
            states[sourceID] = state
        }
    }

    /// Zählt herunter, lässt den Eintrag aber stehen — die Epoche muss die Quelle überleben.
    /// Ein `end` ohne passendes `begin` ist ein No-Op und kann den Zähler nicht unter 0 drücken;
    /// sonst könnte ein doppeltes `end` das Fenster eines noch laufenden Imports schließen.
    func end(sourceID: UUID) {
        states.withLock { states in
            guard var state = states[sourceID], state.activeImports > 0 else { return }
            state.activeImports -= 1
            state.epoch += 1
            state.windowEpoch += 1
            states[sourceID] = state
        }
    }

    func isImporting(sourceID: UUID) -> Bool {
        states.withLock { ($0[sourceID]?.activeImports ?? 0) > 0 }
    }

    /// Vor einem Heil-Scan zu ziehen. Der Token hält fest, wie der Import-Zustand der Quelle beim
    /// START des Scans aussah.
    func beginScan(sourceID: UUID) -> ImportActivityScanToken {
        states.withLock {
            ImportActivityScanToken(sourceID: sourceID, epoch: $0[sourceID]?.epoch ?? 0)
        }
    }

    /// Die Fenster-Epoche der Quelle (`ImportActivityState.windowEpoch`).
    func windowEpoch(sourceID: UUID) -> Int {
        states.withLock { $0[sourceID]?.windowEpoch ?? 0 }
    }

    /// Lag seit `epoch` kein Importfenster dazwischen, und läuft gerade keines? Reservierungen zählen nicht.
    func isWindowQuiet(sourceID: UUID, since epoch: Int) -> Bool {
        states.withLock {
            let state = $0[sourceID]
            return (state?.windowEpoch ?? 0) == epoch && (state?.activeImports ?? 0) == 0
        }
    }

    /// Darf das Ergebnis dieses Scans geschrieben werden?
    ///
    /// **Warum beide Bedingungen nötig sind**: Eine reine Momentaufnahme
    /// („läuft gerade ein Import?") ist blind für einen Import, der komplett INNERHALB des Scans
    /// lag — er ist am Ende vorbei, und der Heal schriebe Zähler aus dem alten Bestand über die
    /// frischen des Imports. Die Epoche erkennt das rückwirkend, weil sie bei `begin` und bei
    /// `end` steigt. Umgekehrt reicht die Epoche allein nicht: Ein Import, der vor dem Scan
    /// begann und noch läuft, hat sie seit dem Token nicht verändert — dafür ist `isImporting` da.
    ///
    /// Die vier Verschachtelungen, die damit abgedeckt sind:
    /// - Import beginnt UND endet im Scan → zwei Bumps → erkannt.
    /// - Import beginnt im Scan und läuft noch → Bump und aktiv → erkannt.
    /// - Import lief bei Scan-Start und endet vor dem Commit → `end`-Bump → erkannt.
    /// - Import lief bei Scan-Start und läuft noch → aktiv → erkannt.
    ///
    /// **Was bewusst offen bleibt und warum es harmlos ist:** Beginnt ein Import zwischen dieser
    /// Prüfung und dem `save()` des Aufrufers, kommt der Heal durch. Beide Commit-Blöcke sind
    /// synchroner Aktor-Code ohne `await`, und der Import schreibt sein Verzeichnis am ENDE —
    /// also zwangsläufig nach diesem Save. Der Import gewinnt, das Ergebnis korrigiert sich
    /// selbst. Die gefährliche Richtung war immer nur „Heal schreibt nach Import-Ende", und
    /// genau die ist geschlossen.
    func mayCommit(_ token: ImportActivityScanToken) -> Bool {
        states.withLock {
            let state = $0[token.sourceID]
            return (state?.epoch ?? 0) == token.epoch && (state?.activeImports ?? 0) == 0
        }
    }

    /// Reserviert `sourceID` für `owner` — „höchstens ein Import je Quelle" (Plan 2026-09-03,
    /// §3.1). Atomar unter demselben `Mutex` wie `begin`/`end`, damit Prüfung und Eintrag nicht
    /// auseinanderfallen können.
    ///
    /// - Frei → neue Reservierung, Generation 1.
    /// - **Derselbe** Eigentümer hält schon eine (Wiedereintritt, §3.3 des Plans) → neue
    ///   Reservierung mit Generation **+1**. Der Fall trägt: „Abbrechen, sofort erneut
    ///   Aktualisieren" — der alte, kooperativ noch nachlaufende Task hält die alte Generation und
    ///   gibt sie beim Ende als No-op frei (`release` unten prüft die Generation), der neue Lauf
    ///   übernimmt mit der neuen.
    /// - **Fremder** Eigentümer hält schon eine → `nil`. Kein Wiedereintritt für fremde Eigentümer.
    ///
    /// Jede erfolgreiche Reservierung erhöht die Epoche, damit ein vorher gezogenes
    /// `AutoRefreshTicket` den Wechsel sieht, auch wenn daraus (noch) kein echter Import wurde.
    func reserve(sourceID: UUID, owner: UUID) -> ImportReservationToken? {
        states.withLock { states in
            var state = states[sourceID] ?? ImportActivityState()
            if let existing = state.reservation, existing.owner != owner {
                return nil
            }
            let generation = (state.reservation?.generation ?? 0) + 1
            state.reservation = (owner: owner, generation: generation)
            state.epoch += 1
            states[sourceID] = state
            return ImportReservationToken(sourceID: sourceID, owner: owner, generation: generation)
        }
    }

    /// Gibt eine Reservierung frei — nur wenn Eigentümer **und** Generation noch zum aktuellen
    /// Zustand passen, sonst No-op (Muster `SeriesDirectoryHealCoordinator.swift:93-95`). Ein
    /// veralteter Token — etwa der eines per Wiedereintritt überholten Laufs — darf die
    /// Reservierung eines inzwischen neu gestarteten Laufs derselben Quelle nicht aufheben. Auch
    /// eine wirksame Freigabe erhöht die Epoche.
    func release(_ token: ImportReservationToken) {
        states.withLock { states in
            guard var state = states[token.sourceID],
                  let reservation = state.reservation,
                  reservation.owner == token.owner,
                  reservation.generation == token.generation
            else { return }
            state.reservation = nil
            state.epoch += 1
            states[token.sourceID] = state
        }
    }

    /// Nur für Tests: Hält gerade irgendjemand eine Reservierung dieser Quelle?
    func isReserved(sourceID: UUID) -> Bool {
        states.withLock { $0[sourceID]?.reservation != nil }
    }
}
