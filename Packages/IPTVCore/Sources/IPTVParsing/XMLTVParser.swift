import Foundation
import IPTVModels

/// Streaming-Parser für XMLTV-EPG-Dateien.
///
/// XMLTV-Dateien können sehr groß werden (mehrere hundert MB bei großen Providern),
/// daher wird bewusst `XMLParser` (SAX, event-basiert) statt eines DOM-Parsers genutzt.
/// Über `parse(_ stream:)` bleibt der Speicherbedarf konstant, unabhängig von der Feed-Größe —
/// der bevorzugte Pfad für echte Importe. Das Öffnen der Datei/Netz-Quelle bleibt beim Aufrufer
/// (Provider/Repository-Layer), damit `IPTVParsing` frei von I/O bleibt (Modulgrenze laut Architecture).
/// `parse(_ data:)` lädt den Feed vollständig und ist nur für Tests/kleine In-Memory-Fälle gedacht.
public struct XMLTVParser: Sendable {
    /// Wie viele Namen ein einzelner Sender höchstens beisteuert (B-707) — siehe die Begründung
    /// an der Sammelstelle. Echte Feeds führen zwei bis fünf.
    public static let maxDisplayNamesPerChannel = 16

    /// Längste Icon-Adresse in **UTF-8-Bytes**, die der Parser weiterreicht (B-904) — dieselbe
    /// Konstante wie die Adressprüfung (`CleanHTTPAddress.maxUTF8Bytes`). Längere Werte werden **verworfen, nicht gekürzt**: Eine
    /// abgeschnittene Adresse zeigte auf etwas anderes, und derselbe Grund gilt für die Namensliste
    /// (`maxDisplayNamesPerChannel`) — die Grenze muss greifen, bevor ein Wert den Speicher füllt.
    public static let maxIconURLBytes = CleanHTTPAddress.maxUTF8Bytes

    /// Zusatzregeln für einen Lauf (B-905). Die Vorgabe ändert nichts — Anbieter-Feeds laufen damit
    /// exakt wie bisher.
    public let options: XMLTVParseOptions

    public init(options: XMLTVParseOptions = XMLTVParseOptions()) {
        self.options = options
    }

    /// Streaming-Parse aus einem `InputStream` — materialisiert den Feed nie komplett.
    /// Der Aufrufer öffnet den Stream (Datei/Netz); der Parser selbst macht kein I/O.
    /// Der Callback wird synchron während des Parse-Laufs pro `<programme>`-Element aufgerufen.
    /// `onSkippedProgramme` (B-599-Diagnose): feuert je `<programme>`, das mangels verwertbarer
    /// Startzeit verworfen wird. Ohne diesen Zähler war ein Feed mit unlesbarem Datumsformat von
    /// einem Feed ohne Sendungen nicht zu unterscheiden — beide ergaben still eine Null.
    /// `shouldAbort` (B-612 PR 3): wird am Ende **jedes** Elements gefragt — nicht nur an
    /// Programm-Grenzen. Sagt es `true`, hält der Parser an und
    /// `parse` wirft `XMLTVParseError.aborted`.
    ///
    /// **Warum ein Rückruf und kein `Task.isCancelled` hier drin:** `IPTVParsing` ist bewusst frei
    /// von I/O **und** von Nebenläufigkeits-Annahmen (Modulgrenze laut Architecture). Der Parser
    /// weiß nicht, ob er überhaupt in einer Task läuft. Wer abbrechen will, reicht sein Kriterium
    /// herein; der Parser kennt nur „weitermachen oder nicht".
    ///
    /// **Warum es einen eigenen Fehlerfall braucht:** Ohne ihn käme ein Abbruch als
    /// `XMLTVParseError.malformed` zurück — ein abgebrochener Import sähe aus wie ein kaputter
    /// Feed des Anbieters. Genau diese Verwechslung ist die Fehlerklasse, die dieser PR beseitigt.
    public func parse(
        _ stream: InputStream,
        onProgramme: @escaping (ParsedProgramme) -> Void,
        onChannel: ((ParsedXMLTVChannel) -> Void)? = nil,
        onSkippedProgramme: (@Sendable () -> Void)? = nil,
        shouldAbort: (() -> Bool)? = nil
    ) throws {
        try run(
            XMLParser(stream: stream), onProgramme: onProgramme, onChannel: onChannel,
            onSkippedProgramme: onSkippedProgramme, shouldAbort: shouldAbort
        )
    }

    /// Convenience für Tests/kleine In-Memory-Fälle — lädt `data` vollständig.
    /// Für große Feeds `parse(_ stream:)` mit einem aufrufer-geöffneten Stream nutzen.
    public func parse(
        _ data: Data,
        onProgramme: @escaping (ParsedProgramme) -> Void,
        onChannel: ((ParsedXMLTVChannel) -> Void)? = nil,
        onSkippedProgramme: (@Sendable () -> Void)? = nil,
        shouldAbort: (() -> Bool)? = nil
    ) throws {
        try run(
            XMLParser(data: data), onProgramme: onProgramme, onChannel: onChannel,
            onSkippedProgramme: onSkippedProgramme, shouldAbort: shouldAbort
        )
    }

    /// Convenience für Tests/kleine Fälle: sammelt alle Programme in ein Array.
    public func parse(_ data: Data) throws -> [ParsedProgramme] {
        var programmes: [ParsedProgramme] = []
        try parse(data) { programmes.append($0) }
        return programmes
    }

    /// Nur für Tests (B-905): parst und meldet, wie viele UTF-8-Bytes der Textpuffer höchstens hielt
    /// und wie groß der größte CDATA-Block war, den `XMLParser` übergab.
    func parseMeasuringTextBuffer(_ data: Data) throws -> XMLTVParseMeasurement {
        var programmes: [ParsedProgramme] = []
        let peak = try run(
            XMLParser(data: data), onProgramme: { programmes.append($0) }, onChannel: nil,
            onSkippedProgramme: nil, shouldAbort: nil
        )
        return XMLTVParseMeasurement(
            programmes: programmes, peakTextBytes: peak.textBytes, peakCDATABytes: peak.cdataBytes
        )
    }

    /// Nur für Tests: dasselbe über einen Datei-Stream — so, wie der Import parst.
    func parseMeasuringTextBuffer(contentsOf url: URL) throws -> (peakTextBytes: Int, peakCDATABytes: Int) {
        guard let stream = InputStream(url: url) else { throw XMLTVParseError.malformed }
        let peak = try run(XMLParser(stream: stream), onProgramme: { _ in }, onChannel: nil,
                           onSkippedProgramme: nil, shouldAbort: nil)
        return (peak.textBytes, peak.cdataBytes)
    }

    /// Gemeinsamer Parse-Lauf: Delegate anhängen, parsen, bei Fehlschlag werfen. Liefert die höchste
    /// Belegung des Textpuffers in UTF-8-Bytes (nur für Tests ausgewertet).
    @discardableResult
    private func run(
        _ parser: XMLParser,
        onProgramme: @escaping (ParsedProgramme) -> Void,
        onChannel: ((ParsedXMLTVChannel) -> Void)?,
        onSkippedProgramme: (@Sendable () -> Void)?,
        shouldAbort: (() -> Bool)?
    ) throws -> (textBytes: Int, cdataBytes: Int) {
        let delegate = XMLTVParserDelegate(
            onProgramme: onProgramme, onChannel: onChannel,
            onSkippedProgramme: onSkippedProgramme, shouldAbort: shouldAbort, options: options
        )
        parser.delegate = delegate
        guard parser.parse() else {
            // **Die Reihenfolge dieser Zweige ist der Kern der Erweiterung.**
            // `abortParsing()` lässt `parse()` ebenfalls `false` liefern und setzt einen
            // `parserError` — ohne die Abfrage des eigenen Merkers käme jeder Abbruch als
            // Parse-Fehler zurück, und ein abgebrochener Import sähe aus wie ein kaputter Feed.
            // B-905: Ein abgelehntes Wurzelelement ist ebenfalls ein eigener Abbruch, aber ein
            // Formatbefund — kein Abbruch des Aufrufers.
            if delegate.rejectedRoot { throw XMLTVParseError.unexpectedRoot }
            if delegate.didAbort { throw XMLTVParseError.aborted }
            throw parser.parserError ?? XMLTVParseError.malformed
        }
        return (delegate.peakTextBytes, delegate.peakCDATABytes)
    }
}

/// Fehler beim XMLTV-Parsen, wenn `XMLParser` fehlschlägt und keinen spezifischen `parserError` liefert.
public enum XMLTVParseError: Error, Sendable {
    case malformed
    /// Der Aufrufer hat den Lauf über `shouldAbort` angehalten — **kein** Feed-Problem.
    case aborted
    /// B-905: Das Wurzelelement ist nicht `<tv>` (nur mit `XMLTVParseOptions.requiresTVRoot`). Eine
    /// wohlgeformte Fehlerseite ist damit kein leerer Feed.
    case unexpectedRoot
}

/// Zusatzregeln eines Parse-Laufs (B-905, externe EPG-Quellen). Die Vorgabe schaltet beides aus;
/// Anbieter-Feeds laufen damit unverändert.
public struct XMLTVParseOptions: Sendable, Equatable {
    /// Verlangt `<tv>` als Wurzelelement; sonst endet der Lauf mit `XMLTVParseError.unexpectedRoot`,
    /// bevor eine Sendung gemeldet wird.
    public var requiresTVRoot: Bool
    /// Höchstens so viele Zeichen sammelt der Parser je Textknoten (Titel, Beschreibung, Name) —
    /// **schon beim Empfang**, nicht erst danach. Führender Leerraum zählt nicht. Text außerhalb dieser
    /// Elemente wird dann gar nicht gesammelt. `nil`: unbegrenzt wie bisher.
    public var maxTextCharacters: Int?
    /// Zusätzlich höchstens so viele UTF-8-Bytes je Textknoten: Ein einzelnes
    /// Zeichen kann aus beliebig vielen kombinierten Skalaren bestehen; erst das Bytebudget begrenzt den
    /// Zwischenpuffer wirklich. Ein Zeichen, das nicht mehr ganz hineinpasst, entfällt. Wirkt nur
    /// zusammen mit `maxTextCharacters`; `nil` dort: ohne Wirkung.
    public var maxTextBytes: Int?

    public init(requiresTVRoot: Bool = false, maxTextCharacters: Int? = nil, maxTextBytes: Int? = nil) {
        self.requiresTVRoot = requiresTVRoot
        self.maxTextCharacters = maxTextCharacters
        self.maxTextBytes = maxTextBytes
    }
}

/// Interner SAX-Delegate. Der Parse-Lauf ist synchron und einmalig pro Aufruf,
/// daher genügt eine einfache Klasse ohne zusätzliche Isolation.
private final class XMLTVParserDelegate: NSObject, XMLParserDelegate {
    private let onProgramme: (ParsedProgramme) -> Void
    private let onChannel: ((ParsedXMLTVChannel) -> Void)?
    private var currentChannelID = ""
    private var currentDisplayNames: [String] = []
    /// Das erste brauchbare `<icon src>` des laufenden `<channel>` (B-904).
    private var currentIconURL: String?
    /// **Eigener Merker** (B-904): `<icon>` kommt auch in `<programme>` vor (Sendungsbild) und darf
    /// dort nie als Senderlogo gelten. Gesetzt bei `<channel>`, gelöscht bei `</channel>`.
    private var insideChannel = false
    private let onSkippedProgramme: (@Sendable () -> Void)?
    private let shouldAbort: (() -> Bool)?
    /// Merkt den eigenen Abbruch, damit `run` ihn von einem echten Parse-Fehler unterscheiden kann.
    private(set) var didAbort = false
    /// B-905: Das Wurzelelement war nicht `<tv>`, obwohl die Optionen es verlangen.
    private(set) var rejectedRoot = false
    private let options: XMLTVParseOptions
    private var sawRoot = false
    /// Zeichen und UTF-8-Bytes in `textBuffer` — mitgezählt, damit der Deckel nicht je Stück neu
    /// zählen muss.
    private var textBufferCount = 0
    private var textBufferBytes = 0
    /// Die höchste Belegung des Puffers in Bytes (Testbeleg für den Deckel).
    private(set) var peakTextBytes = 0
    /// Der größte CDATA-Block, den `XMLParser` am Stück übergab (Testbeleg für die Eingangsgrenze).
    private(set) var peakCDATABytes = 0
    /// Nur diese Textknoten tragen etwas; mit Deckel wird anderer Text gar nicht gesammelt.
    private static let textElements: Set<String> = ["title", "desc", "display-name"]

    private var currentElement: String = ""
    private var currentChannel: String = ""
    private var currentTitle: String = ""
    private var currentDesc: String = ""
    private var hasDesc = false
    private var currentStart: Date?
    private var currentStop: Date?
    private var textBuffer: String = ""

    init(
        onProgramme: @escaping (ParsedProgramme) -> Void,
        onChannel: ((ParsedXMLTVChannel) -> Void)?,
        onSkippedProgramme: (@Sendable () -> Void)?,
        shouldAbort: (() -> Bool)?,
        options: XMLTVParseOptions
    ) {
        self.onProgramme = onProgramme
        self.onChannel = onChannel
        self.onSkippedProgramme = onSkippedProgramme
        self.shouldAbort = shouldAbort
        self.options = options
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        textBuffer = ""
        textBufferCount = 0
        textBufferBytes = 0
        if !sawRoot {
            sawRoot = true
            if options.requiresTVRoot, elementName != "tv" {
                rejectedRoot = true
                parser.abortParsing()
                return
            }
        }

        // **Die Senderdefinitionen des Feeds** (B-707). Bis dahin hat dieser Parser sie
        // vollständig überlesen — es gab schlicht nichts, wogegen ein Namensabgleich hätte laufen
        // können. Sie stehen am Feed-Anfang; der Streaming-Charakter bleibt unberührt.
        if elementName == "channel" {
            currentChannelID = attributeDict["id"] ?? ""
            currentDisplayNames = []
            currentIconURL = nil
            insideChannel = true
        }
        if elementName == "icon", insideChannel, currentIconURL == nil {
            // Erstes nicht leeres `src` zählt; getrimmt, und über dem Deckel verworfen statt
            // gekürzt. Schema und Host prüft der Parser bewusst nicht (kein Regelwerk, kein I/O).
            let src = (attributeDict["src"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !src.isEmpty, src.utf8.count <= XMLTVParser.maxIconURLBytes { currentIconURL = src }
        }
        if elementName == "programme" {
            currentChannel = attributeDict["channel"] ?? ""
            currentTitle = ""
            currentDesc = ""
            hasDesc = false
            currentStart = XMLTVDateParser.parse(attributeDict["start"])
            currentStop = XMLTVDateParser.parse(attributeDict["stop"])
        }
    }

    /// **Auch beim Textsammeln gefragt**. Ein einzelnes, sehr
    /// großes Textelement — ein aufgeblähtes `<desc>` eines fehlerhaften Feeds — landet in vielen
    /// Aufrufen hier, und keiner davon erreicht je ein Element-Ende. Ohne diese Abfrage bliebe ein
    /// Abbruch für ein solches Element beliebig lange wirkungslos.
    ///
    /// Zusammen mit der Abfrage am Element-Ende ist damit **jede** Stelle abgedeckt, an der dieser
    /// Parser nennenswert Zeit verbringt.
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        collect(string)
        checkAbort(parser)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        peakCDATABytes = max(peakCDATABytes, CDATABlock.count)
        // Titel/Beschreibungen in <![CDATA[…]]> liefert XMLParser hierüber, nicht über foundCharacters.
        guard options.maxTextCharacters != nil else {
            guard let string = String(data: CDATABlock, encoding: .utf8) else { return }
            collect(string)
            checkAbort(parser)
            return
        }
        // B-905: Erst prüfen, ob das Feld interessiert und noch Budget
        // da ist; dann nur den nötigen Präfix dekodieren — nie den ganzen Block.
        if let room = remainingTextBytes(), room > 0 {
            // Führender Leerraum verbraucht kein Budget: Solange der Puffer
            // leer ist, wird er in begrenzten Stücken übersprungen, bevor der Präfix genommen wird.
            let start = textBuffer.isEmpty
                ? Self.offsetAfterLeadingWhitespace(CDATABlock, window: room)
                : CDATABlock.startIndex
            let text = Self.decodeUTF8Prefix(CDATABlock[start...], maxBytes: room)
            if !text.isEmpty { collect(text) }
        }
        checkAbort(parser)
    }

    /// Die erste Position nach führendem Leerraum, gelesen in Stücken von höchstens `window` Bytes —
    /// nie der ganze Block auf einmal als Text. Endet bei nicht dekodierbaren Bytes.
    static func offsetAfterLeadingWhitespace(_ data: Data, window: Int) -> Data.Index {
        var offset = data.startIndex
        while offset < data.endIndex {
            let piece = decodeUTF8Prefix(data[offset...], maxBytes: max(window, 4))
            guard !piece.isEmpty else { return offset }
            let blank = piece.prefix(while: \.isWhitespace)
            offset = data.index(offset, offsetBy: blank.utf8.count)
            // Nur Leerraum im Stück: weiter mit dem nächsten; sonst steht der Text hier.
            guard blank.endIndex == piece.endIndex else { return offset }
        }
        return offset
    }

    /// Wie viele Bytes der laufende Textknoten noch aufnimmt; `nil` ohne Deckel, `0` bei einem Feld,
    /// das nicht interessiert oder voll ist.
    private func remainingTextBytes() -> Int? {
        guard let limit = options.maxTextCharacters else { return nil }
        guard Self.textElements.contains(currentElement), textBufferCount < limit else { return 0 }
        let byteLimit = options.maxTextBytes ?? Int.max
        // Vier Byte je fehlendem Zeichen reichen für jeden einzelnen Skalar; mehr wird nie dekodiert.
        let charRoom = (limit - textBufferCount).multipliedReportingOverflow(by: 4)
        return min(byteLimit - textBufferBytes, charRoom.overflow ? Int.max : charRoom.partialValue)
    }

    /// Dekodiert höchstens `maxBytes` Bytes als UTF-8. Ein am Schnitt zerteiltes Zeichen fällt weg.
    static func decodeUTF8Prefix(_ data: Data, maxBytes: Int) -> String {
        var cut = data.prefix(maxBytes)
        for _ in 0..<4 {
            if let text = String(data: cut, encoding: .utf8) { return text }
            guard !cut.isEmpty else { break }
            cut = cut.dropLast()
        }
        return ""
    }

    /// Sammelt ein Textstück. Ohne Deckel wie bisher; mit Deckel (B-905) nur in den Textknoten, ohne
    /// führenden Leerraum, höchstens `maxTextCharacters` Zeichen und `maxTextBytes` Bytes — der Rest
    /// wird gar nicht erst gespeichert, egal wie stückweise oder als CDATA er ankommt.
    private func collect(_ string: String) {
        guard let limit = options.maxTextCharacters else {
            textBuffer += string
            return
        }
        guard Self.textElements.contains(currentElement), textBufferCount < limit else { return }
        let byteLimit = options.maxTextBytes ?? Int.max
        let piece = textBuffer.isEmpty ? Substring(string).drop(while: \.isWhitespace) : Substring(string)
        for character in piece {
            let bytes = character.utf8.count
            guard textBufferCount < limit, textBufferBytes + bytes <= byteLimit else { break }
            textBuffer.append(character)
            textBufferCount += 1
            textBufferBytes += bytes
        }
        peakTextBytes = max(peakTextBytes, textBuffer.utf8.count)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "title":
            // XMLTV behandelt umgebenden Whitespace (Pretty-Print/Einrückung) als bedeutungslos → trimmen.
            currentTitle = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        case "desc":
            currentDesc = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            hasDesc = true
        case "display-name":
            // **Alle Namen, in der Reihenfolge der Datei** (Nutzerentscheid 2026-08-12). Bis
            // hierher zählte nur der erste, mit der Begründung, weitere erzeugten die
            // Mehrdeutigkeit, die B-707 vermeiden will. Das war zu pauschal: Mehrere Namen an
            // DERSELBEN Kennung sind nicht mehrdeutig. Mehrdeutig wird es erst, wenn zwei
            // verschiedene Sender denselben Namen tragen — und darüber entscheidet die
            // Sammelstelle, nicht der Parser. Der Rang (erst = Hauptname) reist als Reihenfolge
            // mit; er ist dort die ganze Regel.
            //
            // **Gedeckelt je Sender**. Die Grenze der Sammelstelle greift zu
            // spät: Sie sieht den Sender erst bei `</channel>`, wenn seine Namensliste längst
            // vollständig im Speicher steht. Eine fehlerhafte oder maschinell erzeugte Datei mit
            // sehr vielen Namen an einem Sender liesse diese Liste unbegrenzt wachsen — und die
            // Dubletten-Prüfung darunter läuft je Name über die ganze bisherige Liste, der
            // Aufwand wüchse also quadratisch. Echte Feeds führen zwei bis fünf Namen.
            //
            // Still gekappt und ohne Meldung: Ab der sechzehnten Schreibweise entscheidet keine
            // weitere mehr etwas, und ein Zähler dafür wäre Zusatzcode ohne Auftrag.
            if !currentChannelID.isEmpty, currentDisplayNames.count < XMLTVParser.maxDisplayNamesPerChannel {
                let name = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !currentDisplayNames.contains(name) {
                    currentDisplayNames.append(name)
                }
            }
        case "channel":
            // B-904: Ein Sender mit Kennung wird gemeldet, wenn er einen Namen ODER ein Icon
            // trägt — ein Sender nur mit Icon ging bis dahin verloren. Der Abnehmer verträgt
            // deshalb eine leere Namensliste.
            if !currentChannelID.isEmpty, !currentDisplayNames.isEmpty || currentIconURL != nil {
                onChannel?(
                    ParsedXMLTVChannel(
                        channelID: currentChannelID, displayNames: currentDisplayNames,
                        iconURL: currentIconURL
                    )
                )
            }
            currentChannelID = ""
            currentDisplayNames = []
            currentIconURL = nil
            insideChannel = false
        case "programme":
            // XMLTV: start ist #REQUIRED, stop #IMPLIED. Ohne verwertbares start ist der Eintrag
            // unbrauchbar → überspringen; ein fehlendes/unparsebares stop bleibt einfach nil.
            // B-599-Diagnose: Der Zähler steht VOR dem `return` — hinter dem Guard wäre
            // ausgerechnet der verwerfende Zweig stumm.
            guard let start = currentStart else {
                onSkippedProgramme?()
                break
            }
            onProgramme(ParsedProgramme(
                channelTvgID: currentChannel,
                title: currentTitle,
                description: hasDesc ? currentDesc : nil,
                start: start,
                stop: currentStop
            ))
        default:
            break
        }
        // **Gefragt wird am Ende JEDES Elements**, nicht nur an
        // Programm-Grenzen.
        //
        // Ein XMLTV-Feed beginnt typischerweise mit Tausenden `<channel>`-Definitionen, bevor die
        // erste Sendung kommt — und manche Feeds haben überhaupt keine Sendungen. Fragte nur der
        // Programm-Zweig, liefe ein Abbruch dort ins Leere, und der Parser äße sich durch
        // hunderte Megabyte, die niemand mehr will. Die Korrektheit trug der Anker im Umschwenk
        // ohnehin; hier geht es um die zugesagte Reaktionszeit.
        //
        // **NACH der Verarbeitung, nicht davor:** Ein eben ausgeliefertes Programm soll der
        // Aufrufer noch verarbeiten dürfen — sonst hinge die Abbruch-Entscheidung an einem
        // Element, das er nie gesehen hat.
        //
        // Der Preis ist ein Abfragen je Element statt je Sendung. `Task.isCancelled` ist ein
        // atomares Lesen; bei einem Feed mit Millionen Elementen sind das einstellige
        // Millisekunden — gegen Minuten, die ein ignorierter Abbruch kostet.
        //
        // B-905: Mit Deckel endet hier auch das Sammeln — Text nach `</title>` (etwa Einrückung vor
        // `</programme>`) gehört zu keinem Textknoten und landet sonst im Puffer des letzten.
        finishElement(parser)
    }

    private func finishElement(_ parser: XMLParser) {
        if options.maxTextCharacters != nil { currentElement = "" }
        checkAbort(parser)
    }

    /// Fragt das Abbruch-Kriterium und hält den Lauf an. **Jeder Weg, der ein `<programme>`
    /// abschließt, muss hier vorbeikommen** — auch der verwerfende (siehe dort).
    private func checkAbort(_ parser: XMLParser) {
        guard shouldAbort?() == true else { return }
        didAbort = true
        parser.abortParsing()
    }
}

/// Parst XMLTV-Zeitstempel im Format `YYYYMMDDHHMMSS ±HHMM`.
///
/// Die XMLTV-DTD erlaubt „initial substrings": Feeds dürfen weniger signifikante Felder weglassen
/// (Tag = 8, Stunde = 10, Minute = 12, Sekunde = 14 Ziffern), der Zonen-Offset ist optional (dann UTC).
enum XMLTVDateParser {
    private static let formatterWithOffset: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    private static let formatterWithoutOffset: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    static func parse(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // Führenden Ziffernlauf vom optionalen Zonen-Offset trennen (beliebiger Whitespace dazwischen).
        let digits = String(trimmed.prefix(while: \.isNumber))
        let zone = trimmed.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)

        // Nur Feldgrenzen zulassen (Tag/Stunde/Minute/Sekunde); fehlende Felder mit Nullen auffüllen.
        guard [8, 10, 12, 14].contains(digits.count) else { return nil }
        let padded = digits.padding(toLength: 14, withPad: "0", startingAt: 0)

        if zone.isEmpty {
            return formatterWithoutOffset.date(from: padded)
        }
        return formatterWithOffset.date(from: "\(padded) \(zone)")
    }
}

/// Nur für Tests: die Präfix-Dekodierung des (privaten) Delegates.
enum XMLTVParserDelegateTestHook {
    static func decode(_ data: Data, maxBytes: Int) -> String {
        XMLTVParserDelegate.decodeUTF8Prefix(data, maxBytes: maxBytes)
    }

    static func offsetAfterLeadingWhitespace(_ data: Data, window: Int) -> Data.Index {
        XMLTVParserDelegate.offsetAfterLeadingWhitespace(data, window: window)
    }
}

/// Nur für Tests: Ergebnis und Speicherbelege eines Parse-Laufs.
struct XMLTVParseMeasurement {
    let programmes: [ParsedProgramme]
    let peakTextBytes: Int
    let peakCDATABytes: Int
}
