import Foundation
import OSLog
import IPTVModels

/// B-679-Diagnose, Frage ②: **warum kein Transfer startet.**
///
/// Die Warteschlange ist eine idempotente Ableitung aus persistiertem Zustand plus Netzlage — und
/// ihr Ergebnis war bisher unsichtbar. Startete nichts, gab es dafür kein einziges Zeichen: kein
/// Fehler, keine Zeile, nur Stille. Am Gerät ließ sich „wartet berechtigterweise" nicht von
/// „hängt" unterscheiden.
///
/// **Die Auskunft entsteht als Nachbedingung, nicht als zweite Rechnung** — das ist der Kern des
/// Entwurfs. `claimNextRunnable` gibt statt eines stummen `nil` einen typisierten Ausgang zurück,
/// und dessen Zahlen fallen in derselben Schleife an, die ohnehin läuft. Eine zweite, daneben
/// gepflegte Ableitung hätte nach der nächsten Änderung an der Regel etwas anderes behauptet als
/// die Regel selbst — und eine Diagnose, die die falsche Ursache nennt, ist teurer als gar keine.
///
/// Es gilt die Entwurfsregel aus `DownloadDiagnostics.swift`: Jedes Feld ist beobachtet, keines
/// behauptet — und keines wird verschwiegen.
let downloadQueueDiagnosticsLogger = downloadDiagnosticsLogger

/// Warum ein Durchlauf der Warteschlange keinen Transfer begonnen hat.
public enum DownloadQueueIdleReason: String, Sendable, Equatable {
    /// Der Startabgleich ist noch nicht durch. Vor ihm darf kein Versuch beansprucht werden.
    case notReady
    /// Es liegt noch keine Pfadmeldung vor. Die Netzlage wird nicht geraten, also wartet der
    /// Scheduler — sichtbar statt stumm.
    case netUnknown
    /// Der eine Transfer-Platz ist belegt. `occupied` nennt den Zustand, der ihn hält.
    case slotOccupied
    /// Keine Zeile wartet.
    case noneQueued
    /// Es warten Zeilen, aber unter dieser Netzlage darf keine davon starten — der klassische
    /// „Wartet auf WLAN"-Fall, und genau der, der ohne Protokoll wie ein Stillstand aussieht.
    case noneRunnable
    /// Die Auswahl hat geworfen. **Mehr sagt dieser Fall nicht**.
    ///
    /// `claimNextRunnable` kann an drei Stellen werfen: beim Lesen der Zeilen, beim sichtbaren
    /// Scheiternlassen einer quellenlosen Zeile und beim Beanspruchen selbst. Die Aufrufstelle
    /// sieht nur, **dass** es geworfen hat — sie kann nicht unterscheiden, welche. Der frühere
    /// Name `readFailed` behauptete ein gescheitertes Lesen und hätte damit einem
    /// Schreibfehler widersprochen, den `dl-writeFailed` im selben Moment meldet.
    ///
    /// **Die Unterscheidung steht trotzdem im Protokoll, nur an der richtigen Stelle:** Liegt eine
    /// `dl-writeFailed`-Zeile daneben, war es ein Schreibvorgang; fehlt sie, blieb es beim Lesen.
    /// Eine Zeile, die zwei Dinge zusammenwirft, ist schlechter als zwei, die je eines belegen.
    case claimThrew
    /// Eine Zeile war startbar, aber ihr Beanspruchen wurde abgewiesen. Defensiv: Innerhalb des
    /// Aktors kann sich der Zustand zwischen Auswahl und Beanspruchung nicht ändern. Bliebe der
    /// Fall unbenannt, müsste die Auswahl einen Wert erzwingen, den sie nicht beweisen kann.
    case claimRejected
}

/// Wer den einen Transfer-Platz hält.
///
/// **Die beiden Lagen sehen im Protokoll sonst gleich aus, meinen aber Verschiedenes.** Hält ihn
/// die Zeile, läuft ein Transfer und der Platz wird von selbst wieder frei. Hält ihn eine
/// Terminalbarriere, wartet die ganze Warteschlange auf die Endmeldung eines Systemauftrags — und
/// bleibt sie aus, weil iOS den Auftrag ohne Rückruf verworfen hat, löst erst der nächste Kaltstart
/// die Sperre. Ohne diese Unterscheidung wäre das ein stummer Stillstand (B-641).
///
/// **Ein Typ statt zweier Felder:** Als Zustand plus Wahrheitswert daneben wäre „nicht belegt, aber
/// von einem Altversuch belegt" konstruierbar gewesen — ein Zustand ohne Bedeutung, den erst der
/// Leser ausschließen muss.
public enum DownloadSlotHolder: Sendable, Equatable {
    /// Die Zeile selbst hält ihn: Sie lädt, bereitet vor, wird verdrängt, abgebrochen oder gelöscht.
    case row(DownloadStatus)
    /// Ein gehaltener Altversuch hält ihn — ein noch laufender Ersatz oder eine Terminalbarriere.
    case retainedAttempt(DownloadStatus)

    /// Der Zustand der Zeile, an der der Platz hängt.
    public var status: DownloadStatus {
        switch self {
        case let .row(status), let .retainedAttempt(status): status
        }
    }

    public var isRetainedAttempt: Bool {
        switch self {
        case .row: false
        case .retainedAttempt: true
        }
    }
}

/// Was die Auswahl in derselben Schleife nebenbei gesehen hat.
///
/// Fällt nur an, wenn die Registry überhaupt gelesen hat — bei `notReady`, `netUnknown` und
/// `readFailed` gibt es sie nicht, und die Zeile sagt dann ehrlich `unknown` statt einer Null.
/// Eine Null wäre hier die schlimmere Auskunft: Sie sähe aus wie „nichts wartet".
public struct DownloadQueueIdleShape: Sendable, Equatable {
    public let queued: Int
    public let runnable: Int
    /// Wer den Transfer-Platz hält — `nil`, wenn er frei war.
    public let occupied: DownloadSlotHolder?
}

/// Ein Durchlauf der Warteschlange hat keinen Transfer begonnen (Frage ② aus B-679).
///
/// **Höchstens eine Zeile je Durchlauf, und Durchläufe sind ereignisgetrieben:** Sie entstehen
/// nach einer Netzmeldung, nach einer Nutzer-Absicht, nach einem terminalen Transportereignis und
/// am Ende des Startabgleichs — **nie** je Fortschrittsmeldung. Deshalb braucht diese Zeile keine
/// Koaleszenz und keinen Merker über den letzten Stand: Ein Merker wäre wieder Zustand mit einem
/// Lebenszyklus, und genau daran sind an PR 3 sieben Funde entstanden. Weniger Zustand ist hier
/// die sicherere Wahl als weniger Zeilen.
func logDownloadQueueIdle(
    reason: DownloadQueueIdleReason,
    shape: DownloadQueueIdleShape?,
    networkClass: DownloadNetworkClass?
) {
    // Vorab abgeleitet statt in der Zeile: Eine Interpolation verträgt keinen Umbruch, und die
    // beiden Auskünfte über den Platz kämen sonst nur als unlesbare Einzeiler unter.
    let occupied = shape.map { $0.occupied?.status.rawValue ?? "none" } ?? "unknown"
    let occupiedByRetained = shape.map { String($0.occupied?.isRetainedAttempt ?? false) }
        ?? "unknown"
    downloadQueueDiagnosticsLogger.info(
        """
        dl-idle reason=\(reason.rawValue, privacy: .public) \
        queued=\(shape.map { String($0.queued) } ?? "unknown", privacy: .public) \
        runnable=\(shape.map { String($0.runnable) } ?? "unknown", privacy: .public) \
        occupied=\(occupied, privacy: .public) \
        occupiedByRetained=\(occupiedByRetained, privacy: .public) \
        net=\(networkClass?.rawValue ?? "unknown", privacy: .public)
        """
    )
}
