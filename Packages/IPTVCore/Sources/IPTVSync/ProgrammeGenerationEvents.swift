import Foundation
import Synchronization

/// Ein erfolgreiches Ende der Sichtbarkeit eines Programmführer-Bestands (B-904, Nachtrag A1).
public struct ProgrammeGenerationEvent: Sendable, Equatable {
    /// Die Quelle, deren Programmführer sich geändert hat. `nil` heißt „jede Quelle" (App-Reset).
    public let sourceID: UUID?
    /// **Nur für Tests:** Der Strom ist prozessweit, parallel laufende Tests feuern hinein. Ein Test
    /// bindet `ProgrammeGenerationEvents.currentScope` und filtert darauf — nur so lässt sich
    /// „es wurde KEIN Ereignis gesendet" belegen, ohne vom Nachbartest verunreinigt zu werden. In
    /// Produktion immer `nil`.
    let scope: UUID?

    init(sourceID: UUID?, scope: UUID? = nil) {
        self.sourceID = sourceID
        self.scope = scope
    }
}

/// **Der prozesslokale Ereignisstrom „der Programmführer einer Quelle hat sich geändert"**
/// (B-904, Nachtrag A1).
///
/// **Wozu.** Stille Erneuerungen (`refreshProgrammes`) laufen außerhalb jedes Import-Ablaufs. Wer aus
/// dem Programmführer etwas Gemerktes ableitet (die Senderlogos der Oberfläche), erfährt davon
/// sonst nie: Sind alle sichtbaren Zeilen schon im Merker, liest niemand neu. Das Repository meldet
/// deshalb jede Änderung an der **sichtbaren** Generation selbst.
///
/// **Wann gesendet wird, und nur dann:**
/// - nach dem erfolgreichen Marker-`save()` des Umschwenks (`withProgrammeGenerationSwap`, die eine
///   gemeinsame Schreibstelle beider Schreibwege — Vollimport, stille Erneuerung und das Leeren
///   über den Array-Weg laufen alle dort durch);
/// - nach der Quellen-Löschung (`removeAllLocked`), jeweils nach dem erfolgreichen `save()`;
/// - nach jedem erfolgreichen Löschen der Datenbank-Dateien (`postAfterSuccessfulErase`, siehe
///   unten) und nach dem Tabellen-Löschen des Resets (`deleteLocal`, `deleteCatalogCaches`),
///   jeweils mit `sourceID == nil`.
///
/// **Nie** bei Abbruch oder Fehler: Der Fehlerpfad wirft vor der Sendestelle. Die Zusage betrifft nur
/// die Ereignisausgabe, nicht den Bestand: Beim Umschwenk bleibt der alte Stand sichtbar, beim
/// dateibasierten Löschen kann dagegen ein Teil schon entfernt sein, bevor ein späterer Schritt
/// wirft (mehrere Dateien nacheinander, beide Stores trotz ersten Fehlers). Ein ausbleibendes
/// Ereignis heißt also nicht „unverändert“; die Generationsprüfung beim Lesen fängt das ab.
///
/// **Das Signal ist ein Hinweis, kein Beweis.** Die Korrektheit der Abnehmer hängt nicht daran;
/// ein Umschwenk ohne Signal fängt die Generationsprüfung beim Lesen ab. Das Signal macht die
/// Erneuerung nur prompt. Es trägt deshalb weder Generation noch Inhalt.
///
/// Mehrere Abonnenten sind möglich (jeder `events()`-Aufruf ist ein eigener Strom). Zugestellt wird
/// unbegrenzt gepuffert: Ereignisse sind selten, ein Verlust wäre schlimmer als ein Stau.
public enum ProgrammeGenerationEvents {
    private static let registry = Mutex(Registry())

    /// Nur für Tests (siehe `ProgrammeGenerationEvent.scope`). Produktiv nie gebunden.
    @TaskLocal static var currentScope: UUID?

    private struct Registry {
        var continuations: [UUID: AsyncStream<ProgrammeGenerationEvent>.Continuation] = [:]
        /// Die Veröffentlichungsepoche (B-905 PR 5d): zählt jedes gesendete Ereignis.
        var epoch: UInt64 = 0
    }

    /// **Die Veröffentlichungsepoche** (B-905 PR 5d, Plan §23.6, V-18): Sie steigt in `post` unter
    /// derselben Sperre, **bevor** irgendein Abonnent das Ereignis sieht. Wer etwas liest, erfasst sie
    /// beim Fragen und prüft sie an der Schreibstelle: Eine Antwort, die ein Ereignis überquert hat,
    /// wird verworfen — auch dann, wenn die Zustellung des Ereignisses selbst noch aussteht (ein
    /// Abonnent, der erst später läuft, ist der Weg, den die Epoche absichert). Prozessweit und
    /// monoton; nur die Verbraucher bei offenem Freigabeschalter lesen sie (`EPGConsumerGuard`).
    public static var epoch: UInt64 { registry.withLock { $0.epoch } }

    /// Ein neuer Strom, der ab **diesem Aufruf** alle Ereignisse zustellt. Die Anmeldung geschieht
    /// synchron, ein danach ausgelöster Umschwenk geht also nicht verloren.
    public static func events() -> AsyncStream<ProgrammeGenerationEvent> {
        let token = UUID()
        return AsyncStream(bufferingPolicy: .unbounded) { continuation in
            registry.withLock { $0.continuations[token] = continuation }
            continuation.onTermination = { _ in
                registry.withLock { _ = $0.continuations.removeValue(forKey: token) }
            }
        }
    }

    /// **Die gemeinsame Stelle der dateibasierten Löschwege**: Löschaufruf und
    /// Signal gehören zusammen, damit kein Weg das eine ohne das andere bekommt. Gesendet wird erst,
    /// wenn `erase` zurückgekehrt ist, und **nie**, wenn es wirft — ein Fehler lässt `erase` vor der
    /// Sendestelle aussteigen. Der Fehler geht unverändert weiter.
    ///
    /// Genutzt von: `AppResetEngine` (Schritt `.eraseLocalStores` und `reassertLocalReset()`),
    /// `AppResetEmergencyWipe` (Schritt 7) und `ModelContainerBootstrap.rebuildLocalStoreAndLoad`.
    static func postAfterSuccessfulErase(_ erase: () throws -> Void) rethrows {
        try erase()
        post(sourceID: nil)
    }

    /// Meldet allen Abonnenten die Änderung. Nur vom Repository und dem Reset aufzurufen — an der
    /// Stelle, an der der neue Stand erfolgreich gespeichert ist.
    static func post(sourceID: UUID?) {
        let event = ProgrammeGenerationEvent(sourceID: sourceID, scope: currentScope)
        // Zähler und Zielliste unter einer Sperre, die Zustellung erst danach: Wer die Epoche liest,
        // sieht jedes Ereignis, das irgendein Abonnent schon sehen konnte, als bereits gezählt.
        let targets = registry.withLock { registry -> [AsyncStream<ProgrammeGenerationEvent>.Continuation] in
            registry.epoch &+= 1
            return Array(registry.continuations.values)
        }
        for continuation in targets { continuation.yield(event) }
    }
}
