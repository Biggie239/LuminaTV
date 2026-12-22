import Foundation
import IPTVModels

/// Die Netzlage aus Sicht der Warteschlange.
///
/// Bewertet wird der **Kostencharakter**, nicht der Anschlusstyp:
/// Ein persönlicher Hotspot ist teuer, ohne Mobilfunk zu sein; Ethernet über
/// einen USB-C-Adapter ist unbeschränkt, obwohl es kein WLAN ist. Die frühere Prüfung auf den
/// Interface-Typ ließ Downloads am Adapter dauerhaft warten.
///
/// `unknown` gibt es bewusst nicht: Der Aufrufer wartet beim Kaltstart kurz auf die erste
/// Pfadmeldung, statt hier zu raten.
public enum DownloadNetworkClass: String, Sendable, Equatable {
    case unrestricted
    case expensive
    case offline
}

/// Reine Entscheidungen rund um Downloads — ohne Speicher, ohne Dateisystem, ohne Uhr.
public enum DownloadPolicy {

    // MARK: - Startbarkeit

    /// Darf dieser Auftrag unter der aktuellen Netzlage starten?
    ///
    /// WLAN-only bei teurem Pfad ist ausdrücklich **nicht** startbar — sonst beanspruchte er den
    /// einen Transfer-Platz und verhungerte dort, weil die Sitzung nicht übertragen darf.
    ///
    /// **`cellularStalled` ist die zweite, jüngere Hälfte derselben Frage** (B-676): Eine Zeile,
    /// deren letzter Versuch auf dem teuren Pfad kein einziges Byte gebracht hat, darf dort nicht
    /// sofort wieder starten. Ohne diese Bedingung wäre der beschlossene sichtbare Rückfall keiner
    /// — die Zeile ginge zurück in die Warteschlange, wäre dort im selben Atemzug wieder startbar
    /// und liefe in den nächsten Versuch, der aus demselben Grund wieder eine Minute lang nichts
    /// überträgt.
    ///
    /// **Nur auf dem teuren Pfad.** Die Marke beschreibt eine Beobachtung über Mobilfunk, keine
    /// Eigenschaft der Zeile; im WLAN ist sie gegenstandslos, und genau darauf wartet die Nutzerin.
    ///
    /// **Ein Parameter ohne Vorgabewert, absichtlich:** Jede Aufrufstelle muss beide Tatsachen
    /// benennen. Eine zweite, ähnlich heißende Funktion daneben wäre dieselbe Regel in zwei
    /// Formulierungen — und die laufen erfahrungsgemäß auseinander.
    public static func isRunnable(
        allowsCellular: Bool, cellularStalled: Bool, on networkClass: DownloadNetworkClass
    ) -> Bool {
        switch networkClass {
        case .offline: false
        case .unrestricted: true
        case .expensive: allowsCellular && !cellularStalled
        }
    }

    /// Bleibt diese Zeile bei einer Sammelaktion ausgenommen?
    ///
    /// Der Fall entsteht nur gemischt: Eine Staffel enthält eine Wiederholung, die ihre
    /// Mobilfunk-Freigabe schon trägt, und daneben Folgen ohne. Der Sammeldialog entscheidet dann
    /// für die ganze Auswahl **ohne** Freigabe und sagt „später im WLAN" zu — die alte Freigabe
    /// ließe die eine Zeile aber sofort über den teuren Pfad starten.
    ///
    /// **Warum ausnehmen und nicht herabstufen:** Die Freigabe ist im Register monoton
    /// (`DownloadRegistry.enqueue`); sie wird angehoben, nie stillschweigend entzogen. Die
    /// Sammelaktion darf eine früher erteilte Einzelfreigabe deshalb nicht überschreiben — sie
    /// kann die Zeile nur diesmal in Ruhe lassen. Einzeln gestartet läuft sie unverändert.
    ///
    /// Formuliert als Vergleich zweier Startbarkeiten statt als Netzlagen-Sonderfall: Ausgenommen
    /// wird genau die Zeile, die mit ihrer eigenen Freigabe liefe, mit der beschlossenen aber
    /// nicht. Im WLAN laufen beide, offline keine — dort gibt es nichts auszunehmen.
    public static func seasonStartDefers(
        existingAllowsCellular: Bool,
        decidedAllowsCellular: Bool,
        on networkClass: DownloadNetworkClass?
    ) -> Bool {
        guard let networkClass else { return false }
        return isRunnable(allowsCellular: existingAllowsCellular, cellularStalled: false, on: networkClass)
            && !isRunnable(allowsCellular: decidedAllowsCellular, cellularStalled: false, on: networkClass)
    }

    /// Wird der laufende Auftrag verdrängt?
    ///
    /// Entscheidend ist die **Sitzung**, auf der der Versuch tatsächlich liegt — nicht die
    /// Freigabe, die inzwischen an der Zeile steht. Der Unterschied ist genau der Fall, der sonst
    /// ewig hängt: Bestätigt der Nutzer Mobilfunk für den Titel, der gerade auf der WLAN-Sitzung
    /// liegt, hebt das nur das Zeilen-Flag. Der Systemauftrag bleibt auf einer Sitzung, die nicht
    /// übertragen darf, und eine Prüfung am Zeilen-Flag sagte fälschlich „läuft doch".
    ///
    /// Der zweite Arm der Oder-Verknüpfung lässt die Verdrängung auch dann zu, wenn der Wartende
    /// der Verdrängte selbst ist: Er startet danach auf der richtigen Sitzung neu.
    ///
    /// **Lazy:** Hilft die Verdrängung niemandem, bleibt der Auftrag liegen und behält seinen
    /// Teilfortschritt.
    public static func shouldPreempt(
        activePool: DownloadSessionPool,
        activeAllowsCellular: Bool,
        waitingRunnableExists: Bool,
        on networkClass: DownloadNetworkClass
    ) -> Bool {
        guard !activePool.canTransfer(on: networkClass) else { return false }
        // `cellularStalled: false` ist hier keine Annahme, sondern eine Nachbedingung: Die Marke
        // darf ausschließlich an einer wartenden oder gerade angehaltenen Zeile stehen
        // (`DownloadRegistry.mutate`), und diese hier lädt gerade.
        return waitingRunnableExists
            || isRunnable(
                allowsCellular: activeAllowsCellular, cellularStalled: false, on: networkClass
            )
    }

    // Die Größenwarnung stand hier — zwei Schwellen und ihre Auswertung. Sie ist mit B-656
    // ersatzlos entfallen (Nutzerentscheid): Der Dialog beantwortete eine Frage, die niemand
    // gestellt hatte, und die Kostenentscheidung sitzt jetzt einmalig am Mobilfunk-Schalter.

    // MARK: - Fortschritt

    /// Wie viele Bytes müssen dazugekommen sein, damit sich ein Schreibvorgang lohnt.
    ///
    /// Nach Byte-Zuwachs statt nach Zeit — deshalb braucht der gesamte Entwurf keine
    /// Uhr-Abstraktion, und die Tests bleiben ohne Warten reproduzierbar.
    ///
    /// **Fünfzig Megabyte, und das ist eine gemessene Zahl, keine geschätzte** (B-678). Der
    /// Kontrollversuch vom 2026-08-07 fuhr genau diese Konfiguration — fünfzigfaches Delta —, und
    /// dabei fielen die Schreibvorgänge von 6,9 auf 0,14 pro Sekunde, während Durchsatz und
    /// Meldungsrate unverändert blieben: Das Stottern verschwand. Die Zwischenstufen sind
    /// ebenfalls vermessen (1,42/s noch deutlich spürbar); erträglich wird es erst unter einem
    /// Schreibvorgang pro Sekunde.
    ///
    /// **Der Balken leidet darunter nicht mehr**, weil er seit B-678 nicht mehr an dieser Zahl
    /// hängt — siehe `progressDisplayDelta`. Vorher hätte dieses Delta ihn auf einen Sprung alle
    /// sieben Sekunden gebracht, und genau daran ist die Schwelle als alleiniger Hebel gescheitert.
    static let progressWriteDelta: Int64 = 50_000_000

    /// Wie viele Bytes dazukommen müssen, damit die **Anzeige** einen neuen Stand bekommt.
    ///
    /// Ein Megabyte — der Rhythmus, in dem sich der Balken bisher bewegt hat und der visuell nie
    /// beanstandet wurde. Bei sieben Megabyte je Sekunde sind das rund sieben Aktualisierungen pro
    /// Sekunde; ein Wörterbuch-Eintrag je Aktualisierung ist neben dem Transfer nicht messbar.
    ///
    /// **Bewusst getrennt von `progressWriteDelta`, nicht daraus abgeleitet:** Die beiden
    /// beantworten verschiedene Fragen. Das eine ist „wann lohnt sich ein Schreibvorgang", das
    /// andere „wann ruckelt der Balken sichtbar". Sie zu koppeln hiesse, die eine Zahl nicht
    /// ändern zu können, ohne die andere zu verschlechtern — der Zustand vor B-678.
    static let progressDisplayDelta: Int64 = 1_000_000

    public static func shouldPersistProgress(lastWritten: Int64, current: Int64, isFinal: Bool) -> Bool {
        if isFinal { return true }
        return current - lastWritten >= progressWriteDelta
    }

    /// Ob dieser Stand an die Anzeige gehen soll. Gleiche Form wie oben, eigene Schwelle.
    static func shouldPublishProgress(lastPublished: Int64, current: Int64) -> Bool {
        current - lastPublished >= progressDisplayDelta
    }

    /// Nach wie vielen **geschriebenen** Fortschritten eine Bilanz ins Protokoll gehört (B-679 ④).
    ///
    /// **Diese Rechnung ist seit B-678 überholt, und das bleibt bewusst so.** Vierundsechzig
    /// Schreibvorgänge à fünfzig Megabyte ergeben eine Zwischenbilanz je gut drei Gigabyte — bei
    /// den meisten Titeln also gar keine mehr. Die Schlussbilanz je Versuch feuert unverändert und
    /// trägt dieselben Zahlen; sie genügt für die Abnahme. Den Deckel nachzuziehen wäre Ausbau von
    /// Messcode ohne offene Frage — genau das, was in B-707 einen ganzen PR gekostet hat.
    static let progressDiagnosticsEvery = 64

    /// Nach Zählerstand statt nach Uhr — aus demselben Grund wie `progressWriteDelta`: Dieser Typ
    /// kommt ohne Uhr aus, und die Tests bleiben dadurch ohne Warten reproduzierbar.
    ///
    /// Der Nullstand liefert bewusst `false`: Vor dem ersten Schreibvorgang gibt es nichts zu
    /// bilanzieren, und `0 % n == 0` würde sonst gleich zu Beginn eine leere Zeile erzeugen.
    static func shouldLogProgressDiagnostics(persistedCount: Int) -> Bool {
        persistedCount > 0 && persistedCount % progressDiagnosticsEvery == 0
    }

    /// Wie viele Versuche gleichzeitig eine Fortschrittsbilanz führen dürfen.
    ///
    /// **Sicherheitsnetz, kein Betriebsmittel.** Es gibt einen Transfer-Platz; im Normalbetrieb
    /// führt genau ein Versuch eine Bilanz. Mehr entsteht nur beim Kaltstart, wenn Zombie-Aufträge
    /// noch melden, bevor der Abgleich sie abbricht. Wird der Deckel je erreicht, ist das selbst
    /// der Befund — und er wird protokolliert, statt still zu greifen.
    static let progressCountersLimit = 16

    // MARK: - Fristen

    /// Die **äußerste** Lebensdauer eines Transfers (B-682).
    ///
    /// **Ohne sie gilt Apples Vorgabe von sieben Tagen** — und die ist keine theoretische Größe:
    /// Eine Hintergrund-Sitzung lässt einen Auftrag bei einem Fehler auf der Leitung nicht
    /// scheitern, sondern versucht still weiter, bis genau diese Frist greift. Bei B-676 stand
    /// eine Zeile deshalb vier Minuten lang auf „lädt", ohne ein einziges Byte und ohne jedes
    /// Ereignis; ohne den Abbruch durch den Nutzer wäre sie eine Woche so geblieben.
    ///
    /// **Warum 24 Stunden und nicht weniger:** Dies ist der Notausgang für einen Transfer, der
    /// *Fortschritt macht, aber nicht fertig wird* — ein großer Film über eine schwache Leitung
    /// braucht echte Zeit, und ein zu knapper Wert würde einen funktionierenden Download kurz vor
    /// dem Ziel abschneiden. Der aussichtslose Fall — **kein einziges Byte** — gehört nicht
    /// hierher: Ihn fängt die weit kürzere Anlauffrist ab, denn diese Frist hier misst die
    /// Gesamtdauer und nicht den Stillstand.
    public static let transferResourceTimeout: TimeInterval = 24 * 60 * 60

    /// Wie lange ein Versuch auf der **Mobilfunk-Sitzung unter teurer Netzlage** ohne ein einziges
    /// Byte laufen darf, bevor die Zeile sichtbar auf „wartet auf WLAN" zurückfällt (B-676).
    ///
    /// **Der Fall, für den es sie gibt, ist gemessen und nicht vermutet:** In einem IPv6-only-
    /// Mobilfunknetz mit NAT64/DNS64 verbindet der Hintergrunddienst eine IPv4-Zahlen-Adresse nie —
    /// von neun Kontrollserver-Zellen am 2026-08-08 erreichte den Server von den Mobilfunk-
    /// Literal-Anfragen kein einziges Paket. Die Sitzung meldet daraufhin gar nichts: kein Byte,
    /// kein Fehler, kein Antwortkopf. Ohne diese Frist stünde die Zeile bis zur 24-Stunden-Grenze
    /// darüber auf „lädt".
    ///
    /// **Warum rund eine Minute:** Sie muss über dem liegen, was ein gesunder Verbindungsaufbau
    /// über Mobilfunk kostet — in derselben Messreihe war das erste Byte über 5G nach 829 ms da —
    /// und deutlich darunter, was eine Nutzerin als „hängt" empfindet. Eine Minute ist beides mit
    /// reichlich Abstand.
    ///
    /// **Warum sie nicht `timeoutIntervalForRequest` heißt:** In einer Hintergrund-Sitzung löst
    /// dieser Wert nur einen erneuten Versuch aus, keinen Fehler — die Zeile bliebe stumm stehen.
    /// Die Frist braucht deshalb eine eigene Überwachung im Coordinator.
    ///
    /// **Und warum sie nicht im WLAN gilt:** Dort ist ein langer Anlauf kein Befund, sondern eine
    /// schwache Leitung; die Gesamtdauer deckelt oben die 24-Stunden-Frist.
    public static let firstByteTimeout: TimeInterval = 60

    /// Wie lange ein **synthetisierter** Versuch nach dem Wechsel auf `unrestricted` noch
    /// Byte-Zuwachs zeigen muss, bevor er verdrängt wird (B-735).
    ///
    /// **Warum nicht sofort:** Die Pflicht-Neustart-Regel aus ADR 0004 ist berechtigt — eine
    /// selbst synthetisierte Adresse zeigt nach dem Verlassen ihres Netzes stumm ins Leere. Sie
    /// tötete aber auf Verdacht, während derselbe Code sonst den Byte-Stand erfragt. Ein
    /// liefernder Transfer überlebt den Wechsel; ein stummer wird nach dieser Minute roh neu
    /// gestartet. Der schlechteste Fall verschiebt sich um eine Minute; der Gewinn ist, dass ein
    /// liefernder Transfer nie mehr stirbt.
    ///
    /// **Dieselbe Minute wie die Erste-Byte-Frist**, aus demselben Grund: über einem gesunden
    /// Zuwachs, unter dem, was als Hänger gelesen wird. Eine zweite, geratene Grenze hätte hier
    /// schon eigene Folgefehler erzeugt.
    public static let synthesizedPathWatchTimeout: TimeInterval = 60

    /// Wie lange die Adress-Synthese dauern darf (B-676 PR B, ADR 0004).
    ///
    /// **Großzügig für eine lokale Rechnung, und genau deshalb so kurz:** `getaddrinfo` auf ein
    /// Zahlen-Literal befragt kein DNS, sondern rechnet mit dem Präfix des Netzes — das ist eine
    /// Sache von Millisekunden. Die Frist ist das Sicherheitsnetz für den blockierenden Aufruf,
    /// nicht der Normalfall. Bliebe sie es, wartete die Nutzerin nach der ersten Minute ein zweites
    /// Mal umsonst.
    public static let synthesisTimeout: TimeInterval = 5

    /// Wie lange die Fähigkeitsprüfung dauern darf (B-719 PR 1, ①, RFC 7050).
    ///
    /// **Derselbe Wert wie `synthesisTimeout`:** Anders als das Literal ist `ipv4only.arpa` ein
    /// Name und kann echten DNS-Verkehr brauchen; sie laufen aber **je Epoche höchstens einmal**.
    public static let nat64DiscoveryTimeout: TimeInterval = 5

    // MARK: - Plausibilität der übernommenen Datei

    /// Wie viele Bytes vom Anfang der Datei für die Klassifikation gelesen werden.
    ///
    /// Die Ablage liest genau diese Zahl — **eine Quelle**, damit das Fenster der Prüfung nicht
    /// von dem abweicht, was ihr gereicht wird. Ein Kilobyte, weil eine Fehlerseite mit Hunderten
    /// Bytes Leerraum beginnen kann und ein Kilobyte davon bereits jenseits des Realistischen
    /// liegt; für ein Medium sind die Kosten dieses Lesevorgangs nicht messbar.
    public static let headByteLimit = 1_024

    /// Erkennt an den ersten Bytes, dass die Datei kein Medium sein kann.
    ///
    /// Zweite, unabhängige Instanz nach der Antwortprüfung (`DownloadPayloadCheck`): Diese sieht
    /// die Kopfzeilen, jene die Wirklichkeit. Ein Anbieter, der eine Fehlerseite mit dem
    /// Inhaltstyp eines Films ausliefert, kommt nur hier vorbei.
    ///
    /// Bewusst eine **Negativliste**: Nur was erkennbar kein Medium ist, wird abgelehnt. Eine
    /// Positivliste bekannter Container würde gültige Formate abweisen, die niemand vorhergesehen
    /// hat — und ein fälschlich abgewiesener Download ist teurer als ein durchgerutschter
    /// Sonderfall, den spätestens die Wiedergabe fängt.
    ///
    /// **Die Grenzen dieser Prüfung, ausdrücklich:** Sie sieht `headByteLimit` Bytes. Eine
    /// Textdatei, deren erste Kennung noch dahinter beginnt, erkennt sie nicht — ebenso wenig
    /// Zwei-Byte-Text ohne Marke, denn geraten wird hier nicht. Beides ist hingenommen: Diese
    /// Prüfung ist die zweite von drei Linien, und die anderen beiden (Kopfzeilen davor,
    /// Wiedergabe danach) bleiben davon unberührt.
    public static func rejectsPrefix(_ prefix: Data) -> DownloadFailureReason? {
        guard !prefix.isEmpty else { return .notMedia }
        let head = decodedHead(prefix).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if head.hasPrefix("#extm3u") || head.hasPrefix("#extinf") { return .unsupportedFormat }
        if head.hasPrefix("{") || head.hasPrefix("[") { return .notMedia }
        // Ein spitzes Klammerauf ist die Gattung, nicht die Einzelform: Kein Medien-Container
        // beginnt damit — die fangen alle mit binären Kennungen an (`ftyp`, `RIFF`, `ID3`, `0x47`,
        // Matroskas Kennung). Was hier steht, ist Auszeichnungstext.
        //
        // Bewusst die Gattung statt einer Liste einzelner Formen: Sonst käme nach dem Kommentar
        // die Verarbeitungsanweisung, danach die nächste Wurzel, und jede davon wäre eine eigene
        // Runde. Offen ist ab hier nur noch der GRUND.
        guard head.hasPrefix("<") else { return nil }
        // Endgültig ist nur ein echtes Inhaltsverzeichnis: Dessen Format ändert sich beim nächsten
        // Versuch nicht. Eine XML-Fehlerseite dagegen kann beim erneuten Versuch verschwunden sein
        // und darf den Nutzer nicht mit „Format nicht unterstützt" abweisen.
        return firstElementName(in: head) == "mpd" ? .unsupportedFormat : .notMedia
    }

    /// Der lokale Name des ersten **echten** Start-Tags — oder `nil`, wenn er sich im Ausschnitt
    /// nicht eindeutig bestimmen lässt.
    ///
    /// Betrifft nur den GRUND der Ablehnung, nie die Ablehnung selbst: Ein spitzes Klammerauf am
    /// Anfang beweist bereits Auszeichnungstext. Ein Name reicht dafür aber nicht als Teilstring
    /// — „mpd-code" oder „mpdata" wären sonst ein Inhaltsverzeichnis, und ein im Fließtext
    /// erwähntes MPD ebenfalls.
    ///
    /// Übersprungen werden Kommentare und Verarbeitungsanweisungen; Werkzeuge schreiben
    /// Verzeichnissen gern beides voran. Deklarationen wie `<!DOCTYPE …` sind keine Elemente und
    /// beenden die Suche.
    ///
    /// **Im Zweifel `nil`.** Ein abgeschnittener oder unabgeschlossener Kopf führt damit zum
    /// wiederholbaren Fehler statt zu einem endgültigen — die teurere Aussage braucht den Beleg.
    private static func firstElementName(in markup: String) -> String? {
        var rest = Substring(markup)
        for _ in 0..<8 {
            rest = rest.drop { $0.isWhitespace || $0.isNewline }
            guard rest.hasPrefix("<") else { return nil }
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return nil }
                rest = rest[end.upperBound...]
                continue
            }
            if rest.hasPrefix("<?") {
                guard let end = rest.range(of: "?>") else { return nil }
                rest = rest[end.upperBound...]
                continue
            }
            guard !rest.hasPrefix("<!") else { return nil }
            let name = rest.dropFirst().prefix {
                !$0.isWhitespace && !$0.isNewline && $0 != ">" && $0 != "/"
            }
            // Endet der Name am Rand des Ausschnitts, könnte er abgeschnitten sein.
            guard !name.isEmpty, rest.dropFirst().count > name.count else { return nil }
            // Namensraum-Präfix abtrennen: Es zählt der lokale Name.
            return String(name.split(separator: ":").last ?? name)
        }
        return nil
    }

    /// Macht aus den ersten Bytes lesbaren Text — **die eine Stelle, an der über die Kodierung
    /// entschieden wird.**
    ///
    /// Ausgewertet wird ausschließlich, was die Datei selbst über sich sagt: ihre Byte-Order-Mark.
    /// Geraten wird nicht. Eine kodierungsblinde Heuristik — etwa Nullbytes wegwerfen — erkennte
    /// zwar mehr Textdateien, könnte aber echte Mediendaten in eine der Kennungen hineinstolpern
    /// lassen, und ein fälschlich abgewiesener Download ist teurer als ein durchgerutschter.
    ///
    /// Die Marke selbst fällt weg: Sie ist kein Leerraum und überlebte sonst das Trimmen, womit
    /// keine einzige Kennung mehr anspräche — gerade M3U-Dateien werden häufig mit Marke geliefert.
    ///
    /// **Der ganze Ausschnitt wird umgewandelt, nicht nur sein Anfang.** Eine Fehlerseite kann mit
    /// Leerzeilen beginnen — bei manchen Server-Vorlagen sind das Hunderte Bytes. Würden hier nur
    /// die ersten paar Dutzend Bytes gelesen, bestünde der Text am Ende aus reinem Leerraum, das
    /// Trimmen ergäbe eine leere Zeichenkette, und die Datei ginge als Medium durch. Erst der
    /// Leerraum wegtrimmen, dann die Kennung suchen — deshalb entscheidet die Größe des
    /// Ausschnitts, nicht die Position der Kennung darin.
    private static func decodedHead(_ prefix: Data) -> String {
        let bytes = prefix.prefix(headByteLimit)
        // **Die Reihenfolge trägt hier Bedeutung:** Die Vier-Byte-Marke beginnt mit derselben
        // Folge wie die Zwei-Byte-Marke. Zuerst die kürzere zu prüfen hieße, jeden Vier-Byte-Text
        // als Zwei-Byte-Text zu lesen — und der wäre wieder voller Nullbytes.
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            return decodedWideHead(bytes.dropFirst(4), as: .utf32LittleEndian, unit: 4)
        }
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return decodedWideHead(bytes.dropFirst(4), as: .utf32BigEndian, unit: 4)
        }
        if bytes.starts(with: [0xFF, 0xFE]) {
            return decodedWideHead(bytes.dropFirst(2), as: .utf16LittleEndian, unit: 2)
        }
        if bytes.starts(with: [0xFE, 0xFF]) {
            return decodedWideHead(bytes.dropFirst(2), as: .utf16BigEndian, unit: 2)
        }
        let withoutMark = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? bytes.dropFirst(3) : bytes
        // Latin-1 statt UTF-8: Die gelesenen Bytes enden an willkürlicher Stelle und können ein
        // mehrbyte-Zeichen zerschneiden. UTF-8 scheiterte daran, und ein Scheitern hieße hier
        // „ist wohl ein Medium" — ausgerechnet bei einer Textdatei, also genau verkehrt herum.
        // Latin-1 kann nicht scheitern, und alle gesuchten Kennungen sind reines ASCII.
        return String(bytes: withoutMark, encoding: .isoLatin1) ?? ""
    }

    /// Dieselbe Vorsicht für breiten Text: Der abgeschnittene Kopf kann auf einem halben Zeichen
    /// enden. Statt daran zu scheitern — und die Datei damit für ein Medium zu halten — wird der
    /// Rest um ganze Einheiten gekürzt, bis er aufgeht. Die gesuchten Kennungen stehen ohnehin
    /// ganz vorn.
    private static func decodedWideHead(
        _ bytes: Data.SubSequence, as encoding: String.Encoding, unit: Int
    ) -> String {
        var count = bytes.count - bytes.count % unit
        while count > 0 {
            if let text = String(bytes: bytes.prefix(count), encoding: encoding) { return text }
            count -= unit
        }
        return ""
    }

    /// Passt die tatsächliche Größe zur angekündigten?
    ///
    /// Ohne Ankündigung gilt jede Größe über null — der Anbieter hat nichts versprochen.
    public static func rejectsSize(actual: Int64, expected: Int64?) -> DownloadFailureReason? {
        guard actual > 0 else { return .notMedia }
        guard let expected, expected > 0 else { return nil }
        return actual == expected ? nil : .transferFailed
    }
}
