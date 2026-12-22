import Foundation
import OSLog
import IPTVModels

/// B-679-Diagnose, Frage ④: **wie oft Fortschritt tatsächlich geschrieben wird.**
///
/// Das ist die Zahl, an der **B-678** hängt — die App wird träge, während ein Download läuft, und
/// die Vermutung lautet, dass jeder Schreibvorgang die `@Query`-gebundenen Oberflächen weckt. Ob
/// das reicht, um das Stottern zu erklären, ist bis heute **ungemessen**.
///
/// **Der Widerspruch, den dieser Entwurf auflösen muss:** Gemessen werden soll der heiße Pfad —
/// also ausgerechnet der, dessen Kosten die Messung erklären soll. Eine Zeile je Ereignis würde
/// das Problem mitverursachen statt es zu messen. Deshalb steht im Fortschrittspfad **nur ein
/// Zähler-Inkrement**: kein Aktorwechsel, kein Schreibvorgang, kein Protokoll. Die Zeile fällt erst
/// an einer Zählerschwelle und einmal am Ende jedes Abschnitts.
///
/// **Nach Zählerstand, nicht nach Uhr.** `DownloadPolicy` kommt bewusst ohne Uhr-Abstraktion aus,
/// damit die Tests ohne Warten reproduzierbar bleiben; ein Zeitfenster würde genau das brechen.
///
/// Es gilt die Entwurfsregel aus `DownloadDiagnostics.swift`: Jedes Feld ist beobachtet, keines
/// behauptet.
let downloadProgressDiagnosticsLogger = downloadDiagnosticsLogger

/// Die Zähler eines **beobachteten Abschnitts** eines Versuchs.
///
/// **Abschnitt, nicht Versuch — und das ist der Kern des Entwurfs** (nach
/// sechs Fehlern derselben Klasse). Die Zählung wird nicht mehr von außen um den Lebenszyklus
/// gelegt: Sie **entsteht mit der ersten Fortschrittsmeldung** eines Versuchs und endet mit dessen
/// terminaler Meldung. Beide sind Punkte auf demselben, streng sequenziell konsumierten
/// Ereignisstrom — damit gibt es keine Startseite mehr, die man relativ zu einem Aktorwechsel
/// falsch platzieren könnte.
///
/// Genau daran waren alle sechs Funde gescheitert: Zähler beim Start gesetzt (der übernommene
/// Transfer bekam keinen), am Abbruchwunsch geschlossen (zu früh), hinter der Ereignisbehandlung
/// geschlossen (der Nachfolger überschrieb ihn), nur für ladende Zeilen angelegt, nach `begin`
/// angelegt (der Auftrag läuft schon davor), und beim Abschluss während des Startabgleichs gar
/// nicht angelegt.
struct DownloadProgressCounters: Sendable, Equatable {
    let attemptID: UUID
    /// Der Byte-Stand, bei dem dieser Abschnitt **begonnen** hat.
    ///
    /// **Ersetzt das frühere `resumed`, und zwar nicht als Kompromiss:** Jenes Feld war eine
    /// Behauptung der Erzeugungsstelle („ich wurde im Abgleich angelegt"). Die gibt es nicht mehr,
    /// also könnte sie auch niemand mehr beweisen. Dieser Wert ist die Beobachtung, die dieselbe
    /// Leserfrage beantwortet — nahe null heißt „von Anfang an gezählt", ein großer Wert heißt
    /// „mittendrin eingestiegen", und um wie viel.
    ///
    /// Für B-678 ist er sogar mehr wert: `bytes - startedAt` ist die beobachtete Byte-Spanne, und
    /// `seen` darauf bezogen ergibt die Meldungsdichte — die Größe, die die Schreiblast erklärt.
    let startedAtBytes: Int64
    /// Wie viele Fortschrittsmeldungen dieser Abschnitt geliefert bekam. Mindestens eine — ohne
    /// sie gäbe es ihn nicht.
    var seen = 0
    /// Wie viele davon tatsächlich in die Datenbank **geschrieben** wurden.
    var persisted = 0
    /// Der zuletzt geschriebene Byte-Stand. Aus der Meldung, die auch geschrieben wurde.
    ///
    /// Bleibt null, solange nichts geschrieben wurde — bei `persisted=0` ist das kein Widerspruch
    /// zu einem großen `startedAt`, sondern seine Erklärung.
    var byteCount: Int64 = 0
}

/// Die Fortschrittsbilanz eines beobachteten Abschnitts (Frage ④ aus B-679).
///
/// **`seen` gegen `persisted` ist der eigentliche Befund.** Die Koaleszenz verlangt ein Megabyte
/// Zuwachs je Schreibvorgang; das Verhältnis zeigt, wie viel sie tatsächlich abfängt. Und
/// `persisted` gegen die Zeit zwischen zwei Zeilen — die `os_log` selbst stempelt — sagt, wie
/// viele Schreibvorgänge pro Sekunde auflaufen. Genau das entscheidet B-678.
///
/// **Was die Zeile bilanziert, exakt:** einen zusammenhängend beobachteten Abschnitt eines
/// Versuchs. `seen` zählt jede Meldung dieses Versuchs, die **dieser Konsument** geliefert bekam,
/// ab der ersten. Was davor lag — ein Vorgängerprozess, eine verworfene Pipeline — steht nicht
/// darin und wird durch `startedAt` **sichtbar** statt verschwiegen.
///
/// **Folge, ebenfalls ehrlich:** Ein Versuch kann über Prozess- oder Pipeline-Grenzen hinweg
/// mehrere Schlusszeilen hinterlassen. `final` heißt „Abschnitt zu Ende", nicht zwingend „Versuch
/// zu Ende". Fehlt die Schlusszeile ganz, ist der Prozess mittendrin gestorben; der nächste
/// `dl-reconcile` zeigt dann, was aus dem Versuch wurde.
func logDownloadProgressCounts(_ counters: DownloadProgressCounters, final: Bool) {
    downloadProgressDiagnosticsLogger.info(
        """
        dl-progress attempt=\(counters.attemptID, privacy: .public) \
        seen=\(counters.seen, privacy: .public) \
        persisted=\(counters.persisted, privacy: .public) \
        bytes=\(counters.byteCount, privacy: .public) \
        startedAt=\(counters.startedAtBytes, privacy: .public) \
        final=\(final, privacy: .public)
        """
    )
}

/// Der Deckel der Zähler-Sammlung ist erreicht; für diesen Versuch wird **nicht** gezählt.
///
/// **Ein Deckel ohne Signal wäre gefährlicher als das unbegrenzte Wachstum** — dieselbe Lehre wie
/// bei `EPGImportDiagnostics.channelIDSetTruncated`: Eine stillschweigend abgeschnittene Messung
/// sähe aus wie eine vollständige. Diese Zeile ist zugleich der Befund: Bei einem einzigen
/// Transfer-Platz kann es nicht mehr als eine Handvoll gleichzeitig meldender Versuche geben; wer
/// sie sieht, hat ein anderes Problem als die Zählung.
func logDownloadProgressCountersOverflow(attemptID: UUID, tracked: Int) {
    downloadProgressDiagnosticsLogger.error(
        """
        dl-progressOverflow attempt=\(attemptID, privacy: .public) \
        tracked=\(tracked, privacy: .public)
        """
    )
}
