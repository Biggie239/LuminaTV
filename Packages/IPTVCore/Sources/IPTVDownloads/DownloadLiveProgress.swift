import Foundation
import Observation
import IPTVModels

/// **Der Fortschritt, den die Oberfläche zeigt — im Prozess statt in der Datenbank** (B-678).
///
/// **Warum es diesen Typ gibt.** Gemessen am 2026-08-07: Nicht der Neuaufbau der Ansichten
/// verursachte das Stottern beim Herunterladen, sondern die Schreibvorgänge des Fortschritts.
/// Erträglich wurde es erst unter einem Schreibvorgang pro Sekunde — und dort bewegte sich der
/// Balken nur noch alle sieben Sekunden. Beides zugleich geht nur, wenn die sichtbare Zahl und die
/// gespeicherte Zahl aufhören, dieselbe Zahl zu sein.
///
/// **Was er ausdrücklich NICHT ist: eine zweite Wahrheit.** Er kennt keine Zustände, keine
/// Übergänge und keine Nachbedingungen — nur Bytes zu Versuchskennungen. Wer der aktuelle Versuch
/// einer Zeile ist, bleibt allein die Auskunft der Registry. Genau daran hängt, dass hier nicht das
/// Muster entsteht, das B-699 im Download-Kern gerade beseitigen will.
///
/// **Der Schlüssel ist die Versuchskennung, nicht die Zeile.** Der heiße Pfad kennt vor dem ersten
/// Aktor-Wechsel nur sie; die Zeile aufzulösen wäre genau der Zugriff, den die Koaleszenz
/// vermeiden soll. Nebenbei fallen dadurch überholte Versuche von selbst heraus — ihre Kennung
/// steht an keiner Zeile mehr.
@MainActor
@Observable
public final class DownloadLiveProgress: DownloadProgressSink {

    /// Byte-Stände je laufendem Versuch, mit dem Rang ihrer letzten Aktualisierung.
    private var entries: [UUID: (bytes: Int64, rank: UInt64)] = [:]
    private var nextRank: UInt64 = 0

    public init() {}

    /// Der Live-Stand eines Versuchs, sofern einer vorliegt.
    public func bytes(forAttempt attemptID: UUID) -> Int64? {
        entries[attemptID]?.bytes
    }

    /// **Übernimmt nur, was größer ist.** Die Meldungen erreichen diesen Typ über einen
    /// Isolationswechsel, und dessen Ankunftsreihenfolge ist nicht zugesichert — zwei dicht
    /// aufeinanderfolgende Stände könnten vertauscht eintreffen und den Balken sichtbar
    /// zurücklaufen lassen. Innerhalb eines Versuchs wachsen Bytes monoton; diese eine Bedingung
    /// macht die Anzeige davon unabhängig, ohne eine Ordnungs-Maschinerie zu bauen.
    ///
    /// **Eine Meldung wird NIE abgelehnt.** Ist der Speicher voll, weicht der am längsten nicht
    /// aktualisierte Eintrag. Der laufende Download ist das im Normalfall nie, denn er meldet
    /// ständig — und die Zustellung ist geordnet, sodass Meldungen beendeter Versuche nicht mehr
    /// nach ihm eintreffen können (`DownloadCoordinator.deliverToSink`). Das ist
    /// die Lehre aus früheren Fassungen an dieser Stelle: Jede Fassung, die Einträge ablehnte oder
    /// auf pünktliches Aufräumen von außen angewiesen war, hatte irgendwo einen Weg, auf dem der
    /// Speicher volllief — und ein voller Speicher hieß „der Balken bewegt sich nicht mehr",
    /// Wochen nach der Ursache. Wer nie ablehnt und selbst verdrängt, kann daran nicht scheitern.
    public func record(bytes: Int64, forAttempt attemptID: UUID) {
        guard bytes >= 0 else { return }
        if let bekannt = entries[attemptID], bytes <= bekannt.bytes { return }
        nextRank &+= 1
        entries[attemptID] = (bytes, nextRank)
        guard entries.count > Self.trackedAttemptLimit else { return }
        if let aeltester = entries.min(by: { $0.value.rank < $1.value.rank })?.key {
            entries.removeValue(forKey: aeltester)
        }
    }

    /// Gibt den Platz eines abgeschlossenen Versuchs frei.
    ///
    /// **Reine Aufräumarbeit, keine Zusage.** Bleibt der Aufruf aus — weil ein Abschluss nicht
    /// gespeichert werden konnte oder ein Weg ihn schlicht nicht erreicht —, verdrängt ihn
    /// spätestens der nächste Download. Genau daran hängt, dass dieser Typ keine Pflege von außen
    /// braucht, um korrekt zu bleiben.
    public func clear(attempt attemptID: UUID) {
        entries.removeValue(forKey: attemptID)
    }

    /// Wie viele Versuche gleichzeitig einen Stand halten.
    ///
    /// **Praktisch einer.** Seit der Aktor nur noch den laufenden Versuch meldet, kommt hier gar
    /// nichts anderes mehr an; der Deckel ist reines Sicherheitsnetz für den Fall, dass diese
    /// Zusage einmal bricht. Ein grösserer Deckel würde nur länger brauchen, bis ein Fehler
    /// auffiele.
    static let trackedAttemptLimit = 16
}

/// **Welche Zahl der Balken zeigt** (B-678) — als reine Rechnung, damit beide Oberflächen
/// dieselbe Antwort geben und sie ohne Datenbank prüfbar ist.
///
/// Für `Apple/Shared` gibt es kein Testziel; eine Regel, die dort zweimal ausformuliert stünde,
/// liefe irgendwann auseinander. Deshalb steht sie hier einmal.
/// **Auf dem Hauptakteur**, weil der Live-Stand dort lebt — die Regel wird ausschliesslich beim
/// Aufbau einer Ansicht gebraucht, und die läuft ohnehin dort.
@MainActor
public enum DownloadProgressDisplay {

    /// **Der Live-Stand gilt nur für den Versuch, der aktuell an der Zeile hängt.**
    ///
    /// Diese eine Bedingung trägt drei Fälle auf einmal: Ein überholter Versuch, der noch meldet,
    /// erreicht die Zeile nicht. Der gehaltene Ersatzversuch bleibt unsichtbar, bis die atomare
    /// Rückkehr ihn zum aktuellen macht — dieselbe Zusage, die der Schreibpfad ohnehin gibt. Und
    /// nach einem Neustart gibt es keinen Live-Stand, also antwortet die Datenbank.
    public static func bytes(
        live: DownloadLiveProgress?, currentAttemptID: UUID?, persisted: Int64
    ) -> Int64 {
        guard let live, let currentAttemptID,
              let laufend = live.bytes(forAttempt: currentAttemptID)
        else { return persisted }
        // Der gespeicherte Stand kann in einem Fall größer sein als der Live-Stand: Der Abschluss
        // schreibt die exakte Endgröße, und danach wird der Live-Eintrag geräumt. Zwischen beidem
        // liegt ein Augenblick, in dem der ältere Live-Stand sonst gewönne.
        return max(laufend, persisted)
    }
}
