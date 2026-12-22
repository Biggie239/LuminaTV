import Foundation
import OSLog
import IPTVModels

/// B-679-Diagnose: eigener Kanal, damit sich der komplette Download-Weg — Netzlage, erzeugter
/// Auftrag, vermerkter Start, ausgebliebener Start, unvermerkter Start, Verdrängung und
/// Startabgleich — am Gerät mit einem einzigen Filter verfolgen lässt.
///
/// **Warum es diesen Kanal gibt:** Der Download-Stapel hatte bis hierher keine einzige
/// Protokollzeile. Das hat dreimal eine Ursachensuche blockiert (B-654, B-676, B-678) und jedes
/// Mal einen eigenen Mess-Umbau samt Gerätedurchgang gekostet. Eine dauerhafte Spur ist billiger
/// als der vierte Umbau.
///
/// **ADR 0002 durchgängig:** In keiner dieser Zeilen steht eine Adresse, ein Host, ein Titel oder
/// ein Dateipfad. Interpoliert werden ausschließlich zufällig erzeugte Kennungen (UUID), Anzahlen,
/// Wahrheitswerte und `rawValue`s typisierter Aufzählungen — `privacy: .public` gilt genau diesen.
/// Der Präzedenzfall für die UUIDs ist `EPGImportDiagnostics` (B-599), das `sourceID` ebenso
/// führt: Eine UUID trägt nichts Rückrechenbares, verbindet aber die Zeilen eines Vorgangs.
///
/// **Die Entwurfsregel dieses Kanals — sie gilt für jede künftige Zeile:** Jedes Feld ist entweder
/// ein an der Aufrufstelle vorliegender Parameter oder stammt aus dem Ergebnis derselben
/// Transaktion. **Keine Zeile nennt eine Ursache, die sie nicht beobachtet hat.** Fünf
/// Fehler waren Verstöße dagegen: ein laufender Transfer als ausgebliebener Start,
/// eine Abweisung als Nutzerabbruch, eine Angabe, die anderswo zu finden sein sollte, eine
/// Verzweigung auf globalen Aktor-Zustand statt auf die lokale Tatsache — und ein tatsächlich
/// erzeugter Auftrag, über den gar nichts geschrieben wurde. **Die Regel hat zwei Hälften:** nichts
/// behaupten, was die Stelle nicht beweist, und nichts verschweigen, was sie beweist. Wer hier eine
/// Zeile ergänzt oder einen Ausstieg hinzufügt, prüft beide.
///
/// **Und die Lehre daraus, wie eine Lücke zu schließen ist:** Drei der Funde waren derselbe Befund
/// auf drei Wegen — nach `begin` erreichen mehrere Pfade `dl-start` nie, und jeder ließ Frage ① aus
/// B-679 unbeantwortet. Pfad für Pfad nachzurüsten hätte den nächsten offengelassen. `dl-begun`
/// steht deshalb **vor** der Verzweigung. Fehlt eine Auskunft auf mehreren Wegen, gehört sie an die
/// Stelle, an der sie entsteht — nicht in jeden Ast.
///
/// **Ausdrücklich nicht aufgenommen** (damit die Auslassung eine Entscheidung bleibt und nicht als
/// Lücke nachgerüstet wird): `displayTitle` und `relativeFilePath` — der Pfad ist vom Titel
/// abgeleitet und damit derselbe Verstoß; `streamID`, auch gehasht — die Zeilen-UUID verbindet
/// bereits alles, ein Hash brächte allein Rückrechenrisiko gegen einen Anbieterkatalog; jede Form
/// von Adresse; und der rohe Transportfehler, dessen `userInfo` die gescheiterte Adresse samt
/// Zugangsdaten trägt.
let downloadDiagnosticsLogger = Log.downloads

/// Wie die Start-Pipeline einen bereits beanspruchten Versuch verlassen hat.
///
/// **Der Grund benennt zugleich die Stelle** — ein zweites Feld für den Schritt wäre redundant und
/// könnte gegenüber dem Grund auseinanderlaufen. `failed` entsteht ausschließlich in der
/// Adressauflösung; jeder übrige Fall hat genau einen Ausstieg.
enum DownloadStartAbort: Sendable, Equatable {
    /// Bei erfolgreichem Lesen war zu dieser Zeile keine Quelle auffindbar — sie trägt keine
    /// Kennung mehr oder die Quelle ist fort. Endgültig: Ein erneuter Versuch fände sie auch nicht.
    case sourceMissing
    /// Das Lesen der Quelle ist gescheitert — **keine** Aussage über die Quelle selbst.
    case sourceUnreadable
    /// Der Schlüsselbund hat die Zugangsdaten **vorübergehend** nicht herausgegeben (B-746).
    /// Bewusst ein eigener Ausgang neben `sourceUnreadable`: Dort ist der Quellen-Datensatz
    /// unlesbar, hier das Secret. Am Gerät ist genau das der Unterschied zwischen „Datenbank
    /// klemmt" und „Bildschirm ist aus", und beide brauchen eine andere Erklärung.
    ///
    /// **Der Status steht dabei**, und das ist keine Zierde: Bei der Messung am 2026-08-28 wurde
    /// er nicht abgelesen, und die Einordnung „vorübergehend" beruht bislang auf Apples
    /// Dokumentation statt auf einer eigenen Beobachtung. Diese Zeile beantwortet die Frage beim
    /// nächsten Gerätelauf. Ein `OSStatus` ist eine Zahl — kein Secret, keine Adresse (ADR 0002).
    case credentialsUnreadable(OSStatus)
    /// Die Netzfreigabe ist während einer asynchronen Vorbereitung weggefallen. Der häufigste
    /// gutartige Fall und genau der, der ohne Protokoll wie ein Stillstand aussieht. Wohin die
    /// Zeile danach geht, entscheidet ihr Zustand: meist zurück in die Warteschlange, bei einem
    /// zwischenzeitlichen Abbruch oder Löschauftrag aber auch dorthin.
    case networkChanged
    /// Der Transport hat den Auftrag verweigert. Sein Vertrag nennt dafür genau einen Grund — einen
    /// zuvor linearisiert angeforderten Abbruch —, deshalb ist das hier keine Vermutung.
    case beginRefused
    /// Der Startvermerk wurde abgewiesen. **Ohne jede Ursachenbehauptung:** Getragen werden allein
    /// die Abweisungsart und der Zustand, den dieselbe Transaktion vorgefunden hat.
    ///
    /// Beide Angaben sind nötig. Ein Abbruch der Nutzerin sieht hier genauso aus wie ein Transfer,
    /// der bereits fertig wurde, während der Vermerk unterwegs war — die Übergangstabelle erlaubt
    /// `preparing → finishing` ausdrücklich für diesen Fall. Und `from` allein genügt nicht: Wurde
    /// die Zeile verdrängt, zurückgestellt und mit **neuer** Kennung erneut beansprucht, steht dort
    /// wieder `preparing`, und erst `staleAttempt` macht den Fall lesbar.
    case recordRejected(rejection: DownloadTransitionRejection?, from: DownloadStatus?)
    /// Die Adressauflösung ist mit einem bereits typisierten Grund gescheitert.
    case failed(DownloadFailureReason)

    /// Die Kennung im Protokoll. Ausschließlich feste Zeichenketten und `rawValue`s.
    var token: String {
        switch self {
        case .sourceMissing: "sourceMissing"
        case .sourceUnreadable: "sourceUnreadable"
        case let .credentialsUnreadable(status): "credentialsUnreadable:\(status)"
        case .networkChanged: "networkChanged"
        case .beginRefused: "beginRefused"
        case let .recordRejected(rejection, from):
            "recordRejected:" + (rejection?.rawValue ?? "none") + ":" + (from?.rawValue ?? "gone")
        case let .failed(reason): "failed:" + reason.rawValue
        }
    }
}

/// Die Netzlage hat sich geändert (Frage ① aus B-679, erste Hälfte).
///
/// Nur bei tatsächlicher Änderung — ein Pfadmonitor meldet denselben Zustand beliebig oft, und
/// eine Zeile je Meldung wäre Rauschen ohne Erkenntnis.
/// `boundaries` ist die Zahl der Klassengrenzen seit der letzten Lesung (B-719).
/// Sie ist fast immer 1; steht dort mehr, hat das Netz zwischen zwei Lesungen mehrfach
/// gewechselt und der Endwert allein verschweigt es — genau der Fall, der ohne diese Zahl in der
/// Diagnose unsichtbar wäre.
///
/// **Stufe `notice`** (B-920): Ob unter einem Transfer eine Klassengrenze lag, entscheidet das
/// Urteil „Zugang anderswo genutzt" (`DownloadContentionDiagnostics`), und dieser Fall tritt
/// unterwegs auf — `info` wäre beim Auslesen schon fort. Die Zeile ist selten.
func logDownloadNetworkClass(_ networkClass: DownloadNetworkClass, boundaries: UInt64) {
    downloadDiagnosticsLogger.notice(
        """
        dl-net class=\(networkClass.rawValue, privacy: .public) \
        boundaries=\(boundaries, privacy: .public)
        """
    )
}

/// Der Systemauftrag ist erzeugt und angelaufen — **die eine Zeile, die Frage ① aus B-679 auf
/// jedem Pfad danach beantwortet.**
///
/// **Warum es sie gibt, obwohl `dl-start` dieselben Felder trägt**:
/// Nach `begin` gibt es fünf Wege, und drei davon erreichen `dl-start` nie — der abgewiesene
/// Vermerk, der erschöpfte Schreibpfad und die Übergabe an die Verdrängung. Jeder dieser Wege
/// wurde einzeln gemeldet, und jedes Mal war die Antwort dieselbe: Der Auftrag lief wirklich, aber
/// Sitzung und Netzklasse standen nirgends. Drei Pfade einzeln nachzurüsten hätte den vierten
/// offengelassen; **eine Zeile vor der Verzweigung deckt alle ab, auch künftige.**
///
/// Sie ersetzt `dl-start` nicht: Diese hier sagt „der Auftrag existiert", jene „sein Start ist
/// dauerhaft vermerkt". Das sind zwei verschiedene Tatsachen, und genau ihr Auseinanderfallen ist
/// der interessante Fall.
func logDownloadBegun(
    attemptID: UUID, pool: DownloadSessionPool, networkClass: DownloadNetworkClass
) {
    downloadDiagnosticsLogger.info(
        """
        dl-begun attempt=\(attemptID, privacy: .public) \
        pool=\(pool.rawValue, privacy: .public) \
        net=\(networkClass.rawValue, privacy: .public)
        """
    )
}

/// Ein Transfer hat wirklich begonnen (Frage ① aus B-679, zweite Hälfte).
///
/// **Das ist die Zeile, an der B-654 und B-676 hängen:** Sie hält Sitzung und Netzklasse derselben
/// Startentscheidung fest. Die Sitzung muss dafür nicht über die Schichtgrenze gereicht werden —
/// `DownloadSessionPool.pool(allowsCellular:)` ist die eine geteilte Abbildung, die auch der
/// `URLSession`-Adapter anwendet. Das App-Target bleibt damit unberührt und die Aussage trotzdem
/// vollständig.
///
/// **`net` ist die geplante Klasse, nicht die Uhrzeit-genaue.** Zwischen der letzten Prüfung und
/// dieser Zeile liegt der Schreibvorgang als Suspendierung; kippt die Netzlage dort, verdrängt der
/// Abgleich unmittelbar danach — die Zeile stünde dann schon. Als „Klasse, unter der dieser Start
/// entschieden wurde" ist der Wert belegt, als Momentaufnahme wäre er es nicht. Die tatsächlichen
/// Wechsel liegen mit `dl-net` daneben.
///
/// **Die Freigabe der Zeile steht bewusst nicht daneben.** Sie wäre an dieser Stelle kein zweiter
/// Befund, sondern derselbe: Der Pool entsteht eine Zeile vorher genau aus ihr. Auseinanderlaufen
/// können Freigabe und tatsächliche Sitzung erst über einen Prozessneustart hinweg — und genau
/// dieser Vergleich ist die Aufgabe von `dl-reconcile`, das den Ist-Pool aus der Auftragsliste
/// liest.
func logDownloadStart(
    id: UUID, attemptID: UUID, pool: DownloadSessionPool,
    networkClass: DownloadNetworkClass, kind: ChannelKind
) {
    downloadDiagnosticsLogger.info(
        """
        dl-start id=\(id, privacy: .public) \
        attempt=\(attemptID, privacy: .public) \
        pool=\(pool.rawValue, privacy: .public) \
        net=\(networkClass.rawValue, privacy: .public) \
        kind=\(kind.rawValue, privacy: .public)
        """
    )
}

/// Die Start-Pipeline hat den Versuch verlassen, **ohne selbst einen Start zu vermerken** (Frage ②
/// aus B-679, soweit sie nach dem Claim liegt).
///
/// **Bewusst so und nicht „hat es nicht bis zum Transfer geschafft":** Bei `recordRejected` mit
/// `from=finishing` lief der Transfer sehr wohl und wurde sogar fertig — nur diese Pipeline war
/// nicht mehr diejenige, die ihn vermerkt. Die Kopfzeile darf nicht behaupten, was ihre
/// Einzelfälle widerlegen.
///
/// Höchstens eine Zeile je Startversuch, und ein Startversuch braucht immer einen freien
/// Transfer-Platz — die Menge ist damit strukturell gedeckelt, ohne dass hier gezählt werden muss.
func logDownloadStartAbort(attemptID: UUID, abort: DownloadStartAbort) {
    downloadDiagnosticsLogger.info(
        """
        dl-noStart attempt=\(attemptID, privacy: .public) \
        outcome=\(abort.token, privacy: .public)
        """
    )
}

/// Der Systemauftrag ist erzeugt und wurde von dieser Pipeline nicht abgebrochen — aber die Zeile
/// trägt seinen Vermerk nicht.
///
/// **Ausdrücklich keine `dl-noStart`-Zeile**: Der Auftrag ist zu diesem
/// Zeitpunkt längst angelaufen — nur der dauerhafte Vermerk ist am erschöpften Schreibpfad
/// gescheitert. Ihn als ausgebliebenen Start zu protokollieren, wäre das Gegenteil dessen, was
/// geschah, und würde ausgerechnet die Mobilfunk-Untersuchung fehlleiten, für die diese Spur
/// angelegt wurde. Er wird beim nächsten Startabgleich adoptiert und erscheint dort in
/// `dl-reconcile`. Auf `error`-Ebene, weil ein unvermerkter Transfer wirklich einer ist.
///
/// **Diese Zeile ersetzt `dl-start` auf ihrem Pfad** — deshalb trägt sie die
/// Netzklasse mit. Ohne sie bliebe Frage ① aus B-679 ausgerechnet für diesen Fehlerfall
/// unbeantwortet, und die letzte `dl-net`-Zeile wäre kein Ersatz: Zwischen ihr und hier kann ein
/// Wechsel liegen. Es gilt dieselbe Lesart wie bei `dl-start` — die Klasse der Startentscheidung.
func logDownloadStartUnrecorded(
    attemptID: UUID, pool: DownloadSessionPool, networkClass: DownloadNetworkClass
) {
    downloadDiagnosticsLogger.error(
        """
        dl-unrecorded attempt=\(attemptID, privacy: .public) \
        pool=\(pool.rawValue, privacy: .public) \
        net=\(networkClass.rawValue, privacy: .public)
        """
    )
}

/// Was aus einer angeforderten Verdrängung tatsächlich wurde.
///
/// **In zwei von vier Ausgängen läuft der Auftrag weiter** — deshalb gibt es diesen Typ überhaupt.
/// Ein Aufrufer, der das Ergebnis verwirft und pauschal „verdrängt" meldet,
/// protokolliert einen gestoppten Transfer, den es nicht gibt.
enum DownloadPreemptionOutcome: String, Sendable, Equatable {
    /// Der Abbruch ist beim Transport **angefordert** — mehr sagt dieser Fall nicht.
    /// `DownloadTransporting.cancel` bricht ab, was es findet, und meldet nur, was
    /// wirklich abgebrochen wurde; wird der Transfer fertig, bevor die Anfrage die Auftragsliste
    /// durchgeht, war sie ein No-op. Ob wirklich abgebrochen wurde, sagt erst das terminale
    /// Ereignis — `cancelled` zu schreiben hieße, einen normal abgeschlossenen Download als
    /// gestoppt zu protokollieren.
    case cancelRequested
    /// Die Absicht war beim zweiten Hinsehen gegenstandslos und wurde zurückgenommen. Der Auftrag
    /// lief die ganze Zeit weiter.
    case withdrawn
    /// Die Rücknahme selbst ging nicht durch — die Zeile bleibt auf `preempting` stehen, der
    /// Auftrag läuft weiter. Der nächste Startabgleich bringt beides zur Deckung.
    case withdrawalRejected
    /// Es wurde gar keine Absicht gespeichert: Der Übergang wurde abgewiesen oder der Schreibpfad
    /// war erschöpft. Der Auftrag läuft unverändert weiter.
    case notRequested
}

/// Der Auftrag war erzeugt, und die Start-Pipeline hat ihn ohne Vermerk an die Verdrängung
/// übergeben.
///
/// **Die Lücke, die diese Zeile schließt**: Wechselt die Netzlage, während
/// `begin` läuft, kann der Auftrag trotzdem entstehen — und die anschließende Prüfung übergibt ihn
/// an die Verdrängung, bevor `recordStart` je erreicht wird. Zuvor stand dann **gar nichts** im
/// Protokoll: kein `dl-start`, kein `dl-unrecorded`, und `dl-noStart` zu Recht auch nicht. Ein
/// wirklich angelaufener Transfer blieb also unsichtbar, ausgerechnet in dem Rennen, um das es in
/// B-676 geht.
///
/// **`outcome` ist der Grund, warum die Zeile nicht `dl-startPreempted` heißt**:
/// Bei `withdrawn`, `withdrawalRejected` und `notRequested` läuft der Transfer weiter — eine
/// Zeile, die pauschal von Verdrängung spräche, behauptete das Gegenteil. Und selbst
/// `cancelRequested` sagt nur, dass der Abbruch **angefordert** wurde; ob er griff, entscheidet
/// erst das terminale Ereignis.
///
/// Sie verdoppelt keinen Start: Nach `dl-start` beschreibt sie ein späteres, eigenes Ereignis;
/// davor ist sie die einzige Spur des erzeugten Auftrags.
func logDownloadPreemption(
    attemptID: UUID, pool: DownloadSessionPool,
    networkClass: DownloadNetworkClass, outcome: DownloadPreemptionOutcome
) {
    downloadDiagnosticsLogger.info(
        """
        dl-preempt attempt=\(attemptID, privacy: .public) \
        pool=\(pool.rawValue, privacy: .public) \
        net=\(networkClass.rawValue, privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public)
        """
    )
}

/// Was aus einer abgelaufenen Erste-Byte-Frist tatsächlich wurde (B-676).
///
/// **Sieben Ausgänge, weil sechs davon NICHT „angehalten" heißen.** Ein einzelner Wahrheitswert
/// verschwiege genau das, wofür diese Zeile am Gerät gebraucht wird: die Unterscheidung zwischen
/// „die Frist hat gegriffen", „sie kam zu spät" und „sie durfte nicht greifen". Dieselbe Lehre wie
/// bei `DownloadPreemptionOutcome`.
enum DownloadFirstByteDeadlineOutcome: String, Sendable, Equatable {
    /// Die Frist hat gegriffen: Die Zurückstellung ist gespeichert, der Abbruch angefordert. Ob er
    /// griff, sagt erst das terminale Ereignis.
    case cancelRequested
    /// Die Netzlage ist nicht mehr teuer. Der Auftrag liegt auf der mobilfunkfähigen Sitzung und
    /// darf im WLAN weiterlaufen.
    case networkNoLongerExpensive
    /// Der Versuch ist nicht mehr der aktive, hat keinen Systemauftrag mehr oder trägt keine Zeile
    /// mehr — die Frist kam zu spät.
    case attemptGone
    /// Der Systemauftrag hat sehr wohl Bytes empfangen; die Meldung darüber war nur noch nicht
    /// verarbeitet. Nach einer Suspendierung der Regelfall.
    case bytesArrived
    /// Die Zeile ließ sich nicht lesen. **Keine Aussage über den Transfer** — die Frist wurde
    /// deshalb neu geschärft statt verbraucht.
    case rowUnreadable
    /// Der Übergang wurde abgewiesen oder der Schreibpfad war erschöpft. Der Auftrag läuft
    /// unverändert weiter; **ohne jede Ursachenbehauptung**, denn diese Stelle sieht nur, DASS
    /// nichts gespeichert wurde.
    case notApplied
    /// Die Zurückstellung war beim zweiten Hinsehen gegenstandslos und wurde zurückgenommen.
    case withdrawn
    /// Die Rücknahme selbst ging nicht durch — die Zeile bleibt angehalten stehen, der Auftrag
    /// läuft weiter. Der nächste Startabgleich bringt beides zur Deckung.
    case withdrawalRejected
}

/// Eine Erste-Byte-Frist ist abgelaufen (B-676).
///
/// **Genau eine Zeile je abgelaufener Frist, auch für die Ausgänge ohne Wirkung.** Am Gerät ist
/// „die Frist hat nicht gegriffen" genauso erklärungsbedürftig wie ihr Zuschlagen — ohne Zeile
/// wäre der Unterschied zwischen „nie geschärft" und „geschärft, aber wirkungslos" nicht lesbar,
/// und die Menge ist durch den einen Transfer-Platz strukturell gedeckelt.
///
/// `pool` ist `nil`, wenn die Frist keinen aktiven Versuch mehr vorfand: Die Sitzung stünde dann
/// nur noch als Erinnerung da, und diese Stelle beobachtet sie nicht.
func logDownloadFirstByteDeadline(
    attemptID: UUID, pool: DownloadSessionPool?, networkClass: DownloadNetworkClass?,
    outcome: DownloadFirstByteDeadlineOutcome
) {
    downloadDiagnosticsLogger.info(
        """
        dl-firstByte attempt=\(attemptID, privacy: .public) \
        pool=\(pool?.rawValue ?? "none", privacy: .public) \
        net=\(networkClass?.rawValue ?? "unknown", privacy: .public) \
        outcome=\(outcome.rawValue, privacy: .public)
        """
    )
}

/// Der übernommene Transfer eines Startabgleichs.
///
/// **Pool und Freigabe stehen bewusst nebeneinander** — anders als in `dl-start`, wo beide
/// denselben Wert hätten. Hier stammen sie aus zwei verschiedenen Quellen: der Pool aus der
/// **Auftragsliste des Systems**, die Freigabe aus der **Zeile**. Genau ihre Abweichung ist der
/// Befund.
struct DownloadAdoption: Sendable, Equatable {
    let id: UUID
    let attemptID: UUID
    let pool: DownloadSessionPool
    let allowsCellular: Bool
}

/// Was der Startabgleich vorgefunden und übernommen hat.
///
/// **Der Ist-Pool aus der Auftragsliste, nicht das Zeilen-Flag.** Genau daran hängt der Fall, den
/// die Verdrängung sonst nie erkennt: Eine nachträglich erteilte Mobilfunk-Freigabe hebt das Flag
/// an der Zeile, der Systemauftrag liegt aber weiter auf der WLAN-Sitzung.
///
/// **Diese Abweichung war zunächst unsichtbar**: Die Zeile trug nur den Pool, und
/// `dl-start` sagt für denselben Vorgang ebenfalls `wifiOnly` — die inzwischen erteilte Freigabe
/// stand nirgends. Die Doku behauptete den Vergleich also, ohne ihn zu ermöglichen. Jetzt tragen
/// `adoptedPool` und `adoptedCellular` beide Seiten, und `adoptedID` verbindet die Zeile mit ihrem
/// `dl-start`.
///
/// Nur am erfolgreichen Ende: Bricht der Abgleich ab, wird der Scheduler nie bereit — dieser Fall
/// gehört zur Warteschlangen-Auskunft und nicht hierher.
func logDownloadReconcile(
    rows: Int, aliveWifiOnly: Int, aliveAllowsCellular: Int,
    adoption: DownloadAdoption?, networkClass: DownloadNetworkClass?
) {
    downloadDiagnosticsLogger.info(
        """
        dl-reconcile rows=\(rows, privacy: .public) \
        aliveWifi=\(aliveWifiOnly, privacy: .public) \
        aliveCellular=\(aliveAllowsCellular, privacy: .public) \
        adopted=\(adoption != nil, privacy: .public) \
        adoptedID=\(adoption?.id.uuidString ?? "none", privacy: .public) \
        adoptedAttempt=\(adoption?.attemptID.uuidString ?? "none", privacy: .public) \
        adoptedPool=\(adoption?.pool.rawValue ?? "none", privacy: .public) \
        adoptedCellular=\(adoption.map { String($0.allowsCellular) } ?? "none", privacy: .public) \
        net=\(networkClass?.rawValue ?? "unknown", privacy: .public)
        """
    )
}
