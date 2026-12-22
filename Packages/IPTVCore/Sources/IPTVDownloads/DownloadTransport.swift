import Foundation
import IPTVModels

/// Ereignisse vom Transport zum Coordinator — FIFO, genau ein Konsument.
///
/// Der Transport meldet ausschließlich Beobachtungen, nie Absichten: Was daraus für die Zeile
/// folgt, entscheidet allein die Übergangstabelle. Deshalb trägt jedes Ereignis die
/// Versuchskennung mit, gegen die die Tür es prüft. Eine überholte Kennung kann bis zu ihrem
/// terminalen Ausgang als dauerhafter Altversuch weiter zur Zeile gehören; erst danach ist ein
/// verspäteter Rückruf wirklich herrenlos.
public enum DownloadTransportEvent: Sendable, Equatable {
    case progressed(attemptID: UUID, byteCount: Int64, expectedByteCount: Int64?)
    /// Der Transport hat die Systemdatei bereits **synchron** nach `Staging/<attemptID>`
    /// übernommen — die Systemdatei existiert nur bis zur Rückkehr aus dem Rückruf.
    case fileStaged(attemptID: UUID, containerExtension: String?)
    /// Der angeforderte Abbruch ist beendet. Eine parallel fertiggestellte Datei meldet sich
    /// stattdessen als `fileStaged` und gewinnt den Abschluss.
    case taskCancelled(attemptID: UUID)
    /// `reason` ist bereits sanitiert (ADR 0002) — der Coordinator prüft das nicht nach, weil er
    /// den rohen Fehler nie zu sehen bekommt. Die Sanitierung liegt beim Adapter, der als
    /// einziger `URLError` kennt.
    case transferFailed(attemptID: UUID, reason: DownloadFailureReason)
    /// Der Auftrag endete auf **unsere** Zurückstellung hin (B-859, `suspend`/`suspendIfWithoutBytes`).
    /// `resumable`: Der Transport hält einen Fortsetzungsblock im Prozessspeicher.
    case taskSuspended(attemptID: UUID, resumable: Bool)
    /// Der Anbieter hat den Transfer nach vorhandenen Bytes gekappt oder abgelehnt (B-859,
    /// `DownloadContentionCheck`). `fallbackReason` ist, was der Adapter ohne dieses Urteil als
    /// `transferFailed` gemeldet hätte: Hat unter dem Auftrag das Netz gewechselt, gilt der
    /// bisherige Weg, und der Koordinator leitet genau damit um.
    case transferContended(attemptID: UUID, resumable: Bool, fallbackReason: DownloadFailureReason)
    /// Ein fortgesetzter Auftrag ist gescheitert, **bevor** ein neues Byte kam: Der Block war
    /// unbrauchbar (B-859). Der Koordinator startet danach frisch.
    case resumeRejected(attemptID: UUID)
    /// Marker: Die Sitzung hat alle aufgelaufenen Meldungen zugestellt (Quittungsordnung).
    case backgroundEventsFinished(pool: DownloadSessionPool)
}

/// Die zwei Hintergrund-Sitzungen — semantisch, ohne Bundle-Strings (die kennt nur die App).
///
/// Zwei statt einer, weil `allowsCellularAccess` eine Eigenschaft der **Sitzung** ist und nicht
/// des einzelnen Auftrags: Ein Auftrag kann seine Netzfreigabe nicht nachträglich wechseln, er
/// kann nur auf der anderen Sitzung neu starten.
public enum DownloadSessionPool: String, Sendable, Equatable, CaseIterable {
    case wifiOnly
    case allowsCellular

    /// Zu welcher Sitzung ein Auftrag mit dieser Freigabe gehört.
    public static func pool(allowsCellular: Bool) -> DownloadSessionPool {
        allowsCellular ? .allowsCellular : .wifiOnly
    }

    /// Darf diese Sitzung unter der aktuellen Netzlage überhaupt übertragen?
    ///
    /// Die Frage gilt der **Sitzung**, nicht der Zeile: Genau daran hing der Fall, den die
    /// Verdrängung sonst nie erkennt — eine nachträglich erteilte Mobilfunk-Freigabe hebt das
    /// Zeilen-Flag, aber der Auftrag liegt weiterhin auf der WLAN-Sitzung.
    public func canTransfer(on networkClass: DownloadNetworkClass) -> Bool {
        // Ohne Zurückstellung: Die Erste-Byte-Frist ist eine Beobachtung über eine **Zeile**, keine
        // Eigenschaft der Sitzung. Was diese Sitzung technisch übertragen darf, ändert sie nicht.
        DownloadPolicy.isRunnable(
            allowsCellular: self == .allowsCellular, cellularStalled: false, on: networkClass
        )
    }
}

/// Wie ein bedingter Abbruch ausgegangen ist (B-676).
///
/// **Vierwertig, weil drei der vier Ausgänge NICHT „abgebrochen" heißen.** Ein Wahrheitswert
/// zwänge die Aufrufstelle, „es kam doch etwas an", „den Auftrag gibt es nicht mehr" und „die
/// Erlaubnis ist erloschen" gleich zu behandeln — und die drei verlangen Verschiedenes: eine
/// Rücknahme hier, ein Abwarten des ohnehin unterwegs befindlichen Terminalereignisses dort,
/// und nach einem Netzkipp dieselbe Rücknahme ohne Abbruch.
public enum DownloadCancellationOutcome: String, Sendable, Equatable {
    /// Der Stand liegt nicht über der Basislinie, Auftrag abgebrochen. Das terminale Ereignis folgt.
    case cancelled
    /// Der Auftrag hat die Basislinie überschritten und läuft unangetastet weiter.
    case bytesArrived
    /// Es gibt keinen solchen Auftrag (mehr) — nichts wurde abgebrochen.
    case noTask
    /// Die Erlaubnis war beim Abbruch nicht mehr gültig; der Auftrag läuft unangetastet weiter.
    case noLongerWanted
}

/// Eine synchron ungültig zu machende Erlaubnis für den bedingten Abbruch (B-735).
///
/// Der Coordinator gibt frei, sobald der Transport auf seiner Delegate-Reihe wartet. Ein
/// Netzwechsel in dieser Lücke darf den Abbruch noch verhindern — und zwar **in demselben Block**,
/// der den Byte-Stand liest, nicht als zweiter Aufruf davor. Deshalb ist die Prüfung ein Schloss,
/// kein Aktor-Hop: Wer das Schloss hält, entscheidet, ob der Abbruch stattfindet.
public final class DownloadCancellationPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    private let condition: (@Sendable () -> Bool)?

    /// `condition` wird **im Schloss, unmittelbar vor dem Abbruch** gefragt (B-920): eine Lage,
    /// die sich ändern kann, ohne dass jemand die Erlaubnis rechtzeitig entzieht — etwa die
    /// App-Lage, deren Zustellung an den Koordinator hinter dem Transport-Hop liegen kann.
    public init(condition: (@Sendable () -> Bool)? = nil) {
        self.condition = condition
    }

    public func invalidate() { lock.withLock { valid = false } }

    /// Führt `body` nur aus, wenn die Erlaubnis noch gilt, und hält das Schloss dabei.
    /// Ungültigmachen wartet, bis der Abbruch ausgesprochen oder verworfen ist.
    @discardableResult
    public func cancelIfValid(_ body: () -> Void) -> Bool {
        lock.withLock {
            guard valid, condition?() ?? true else { return false }
            body()
            valid = false
            return true
        }
    }
}

/// Der Systemtransfer als Naht — die einzige Stelle, an der URLSession das Paket berührt.
///
/// Alles hinter dieser Naht liegt im App-Target (PR 3); das Paket selbst kennt weder Sitzungen
/// noch Aufträge. Die Richtung ist strikt: Der Coordinator ruft hier hinein, der Transport
/// antwortet **ausschließlich** über den Ereignisstrom und schreibt nie an einer Zeile.
public protocol DownloadTransporting: Sendable {
    var events: AsyncStream<DownloadTransportEvent> { get }

    /// Trennt den bisherigen Ereignispuffer atomar von allen künftigen Meldungen.
    ///
    /// Der bisherige Strom wird **nach** seinen bereits gepufferten Werten beendet; jede Meldung,
    /// die gleichzeitig oder später eintrifft, landet im anschließend von `events` gelieferten
    /// frischen Strom. Der Coordinator setzt diese Grenze nach `aliveAttemptIDs()`: So kann er
    /// genau die von dessen Ordnungsbarriere erfassten Meldungen vollständig konsumieren, bevor
    /// die Warteschlange anläuft — ohne Zeitfenster, Zählannahme oder verlorene Meldung.
    func prepareForNewPipeline()

    /// Erzeugt den Systemauftrag, schreibt `attemptID` in `taskDescription`, ruft `resume()`.
    ///
    /// **Liegt für diese Kennung ein Fortsetzungsblock vor (B-859), setzt der Auftrag damit fort**
    /// — mit derselben Kennung, ohne die Adresse zu benutzen. Der Block wird dabei verbraucht: Je
    /// Kennung gibt es nur einen Fortsetzungsversuch.
    ///
    /// Die URL wird nur gelesen, nie gehalten (ADR 0002). Wirft nicht: Die Auftragserzeugung
    /// scheitert lokal nicht, und alles Spätere kommt als Ereignis.
    ///
    /// `false`, wenn ein zuvor linearisiert angeforderter Abbruch diesen Versuch bereits sperrt.
    /// **Dann ist kein Auftrag entstanden, und es folgt zu diesem Versuch kein einziges
    /// Ereignis** — insbesondere kein `taskCancelled`. Der Aufrufer muss den gespeicherten
    /// Abbruch selbst zu Ende führen; wartete er auf eine Meldung, bliebe die Zeile für immer im
    /// Abbruch stehen und hielte den einzigen Transfer-Platz besetzt.
    func begin(attemptID: UUID, url: URL, allowsCellular: Bool) async -> Bool

    /// Bricht den Auftrag dieses Versuchs ab; kein Fehler, wenn er nicht (mehr) existiert.
    ///
    /// **Gemeldet wird nur, was wirklich abgebrochen wurde.** Gab es keinen Auftrag, folgt auch
    /// kein `taskCancelled` — der Transport erfindet keine Ereignisse für Aufträge, die nie
    /// existiert haben.
    func cancel(attemptID: UUID) async

    /// Beendet den Auftrag dieses Versuchs **als Zurückstellung** und sichert dabei den
    /// Fortsetzungsblock im Prozessspeicher (B-859). Gemeldet wird `taskSuspended`; gab es keinen
    /// Auftrag, folgt kein Ereignis — wie bei `cancel`.
    ///
    /// Der Block enthält die Adresse samt Zugangsdaten: Er lebt ausschließlich im Speicher, gebunden
    /// an die Versuchskennung, und wird nie geschrieben oder protokolliert (ADR 0002, Addendum).
    func suspend(attemptID: UUID) async

    /// Wie `cancelIfWithoutBytes`, aber als Zurückstellung mit Fortsetzungsblock (B-859): Lesen des
    /// Byte-Stands, Vormerkung und Abbruch im selben Block auf der Delegate-Reihe.
    func suspendIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64, permit: DownloadCancellationPermit?
    ) async -> DownloadCancellationOutcome

    /// Beendet den Auftrag dieses Versuchs als Zurückstellung — **aber nur unter einer gültigen
    /// Startfreigabe** (B-907 PR 3b). Wie `suspendIfWithoutBytes` ohne Byte-Prüfung: Auftragssuche,
    /// Prüfung der Freigabe und Vormerkung samt Abbruch liegen im selben Block auf der
    /// Delegate-Reihe, und der Abbruch geschieht **atomar in `permit.performIfValid`**. Ein Widerruf,
    /// der zurückgekehrt ist, lässt ihn nie mehr zu.
    ///
    /// Das Ergebnis: `.cancelled`, wenn die Zurückstellung ausgesprochen wurde (Meldung folgt über
    /// `taskSuspended`); `.noLongerWanted`, wenn die Freigabe schon widerrufen war und der Auftrag
    /// unangetastet weiterläuft; `.noTask`, wenn es keinen Auftrag gibt (kein Ereignis).
    /// `.bytesArrived` kommt hier nie vor.
    ///
    /// Sperrvertrag: Die Freigabe wird vor jeder anderen Sperre des Transports genommen (L1).
    func suspendIfPermitted(
        attemptID: UUID, permit: PlaybackStartPermit
    ) async -> DownloadCancellationOutcome

    /// Wirft den Fortsetzungsblock dieses Versuchs weg; ohne Block ein No-op (B-859). Der
    /// Koordinator ruft das, sobald die Kennung ihre Zwischenablage verliert — Abbruch, Löschen,
    /// Scheitern.
    func discardResumeData(attemptID: UUID) async

    /// Lebende Versuchs-Kennungen je Pool.
    ///
    /// Nicht als UUID lesbare Auftragsbeschreibungen bricht der Transport hier bereits selbst ab
    /// — sie sind per Definition Zombies und anders gar nicht adressierbar.
    ///
    /// **Zusage an die Reihenfolge:** Die Antwort entsteht erst, nachdem alle zu diesem Zeitpunkt
    /// bereits vorliegenden terminalen Meldungen in den Ereignisstrom gestellt wurden. Ein
    /// Auftrag, der hier fehlt, hat sein `fileStaged` also entweder schon abgegeben — oder es
    /// kommt nie.
    ///
    /// **Was diese Zusage nicht abdeckt:** Meldungen, die das System nach einem Kaltstart noch
    /// gar nicht ausgeliefert hat. Eine Ordnungsgarantie dafür sagt iOS nirgends zu, deshalb ruht
    /// die Korrektheit nicht auf ihr: `interrupted` fängt genau den Fall auf, in dem eine Meldung
    /// den Abgleich überholt. Die Zusage hier verkleinert das Fenster, sie schließt es nicht.
    func aliveAttemptIDs() async -> [DownloadSessionPool: Set<UUID>]

    /// Bricht den Auftrag dieses Versuchs ab — **aber nur, wenn der Byte-Stand die Basislinie
    /// nicht überschritten hat** (B-676, B-735).
    ///
    /// `beyond: 0` ist die Erste-Byte-Frist: kein einziges Byte. Eine höhere Basislinie ist der
    /// Lebensbeweis nach einem Netzwechsel: Gewachsene Bytes halten den Transfer, gleiche Bytes
    /// gelten als Stille.
    ///
    /// **Warum Prüfung und Abbruch zusammengehören, statt nacheinander zu passieren:** Zwischen
    /// einer Prüfung im Coordinator und dem Abbruch liegen zwei Einreihungen auf die serielle
    /// Delegate-Reihe. Die kann sekundenlang belegt sein — dort übernimmt `fileStaged` die
    /// Systemdatei eines anderen Downloads **synchron**. Ein „unmittelbar vorher" gelesener
    /// Byte-Stand wäre also möglicherweise Sekunden alt, und der Abbruch träfe einen Transfer, der
    /// inzwischen läuft. Hier liegen Lesen und Abbrechen in derselben Serialisierungsdomäne wie
    /// die Rückrufe; dazwischen kann keine Meldung liegen.
    ///
    /// Was danach übrig bleibt, ist das physische Rennen — ein Byte, das eintrifft, nachdem der
    /// Abbruch ausgesprochen ist. Das schließt kein Entwurf, und die Übergangstabelle fängt es ab:
    /// Ein fertig gewordener Transfer gewinnt über `(.preempting, .fileStaged)`.
    ///
    /// `permit` gehört in denselben Block: Der Coordinator gibt frei, während diese Methode auf
    /// der Delegate-Reihe wartet. Eine ungültig gewordene Erlaubnis verhindert den Abbruch, ohne
    /// Lesen und Wirken zu trennen.
    func cancelIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64, permit: DownloadCancellationPermit?
    ) async -> DownloadCancellationOutcome

    /// Wie viele Bytes das **System** für diesen Versuch bislang empfangen hat; `nil`, wenn es
    /// keinen solchen Auftrag (mehr) gibt.
    ///
    /// **Warum diese Frage nicht aus dem Ereignisstrom zu beantworten ist** (B-676): Die
    /// Erste-Byte-Frist muss wissen, ob wirklich nichts ankam. Der Strom sagt das nicht
    /// zuverlässig — eine Fortschrittsmeldung kann bereits zugestellt, aber noch nicht konsumiert
    /// sein. Wird die App suspendiert, während der Systemdienst weiterlädt, ist das sogar der
    /// Regelfall: Beim Fortsetzen liegen mehrere Meldungen im Puffer, und die abgelaufene Frist
    /// könnte vor ihnen im Aktor ankommen. Sie würde dann einen gesunden Transfer samt seinem
    /// Fortschritt abbrechen.
    ///
    /// **Zusage an die Reihenfolge — dieselbe wie bei `aliveAttemptIDs`:** Die Antwort entsteht
    /// hinter allen zu diesem Zeitpunkt bereits eingereihten Rückrufen. Was das System gemeldet
    /// hat, ist also in dieser Zahl enthalten, auch wenn die zugehörige Meldung noch im Strom
    /// unterwegs ist.
    func receivedByteCount(attemptID: UUID) async -> Int64?

    /// Gibt die gehaltene System-Vollzugsmeldung dieses Pools frei; ohne gehaltene ein No-op.
    func acknowledgeBackgroundEvents(pool: DownloadSessionPool) async

    /// Was die Antwort-Kopfzeilen des laufenden Auftrags über das Fortsetzen verraten (B-859) —
    /// damit die Abfrage vor einer Pause weiß, ob der Download danach ab Byte-Stand weiterläuft.
    /// `nil`, solange keine HTTP-Antwort da ist oder der Auftrag nicht (mehr) existiert; der Aufrufer
    /// rechnet das als „nicht fortsetzbar". Nur Merkmale, nie Adressen.
    func resumeHints(attemptID: UUID) async -> DownloadResumeHints?
}

extension DownloadTransporting {
    /// Erste-Byte-Frist: Abbruch nur, wenn weiterhin kein Byte da ist.
    func cancelIfWithoutBytes(attemptID: UUID) async -> DownloadCancellationOutcome {
        await cancelIfWithoutBytes(attemptID: attemptID, beyond: 0, permit: nil)
    }

    func cancelIfWithoutBytes(
        attemptID: UUID, beyond baseline: Int64
    ) async -> DownloadCancellationOutcome {
        await cancelIfWithoutBytes(attemptID: attemptID, beyond: baseline, permit: nil)
    }
}
