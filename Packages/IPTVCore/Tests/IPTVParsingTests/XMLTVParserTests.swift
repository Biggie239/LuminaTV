import Foundation
import Testing
import IPTVModels
@testable import IPTVParsing

@Test func parsesTwoPropgrammesFromTV() throws {
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
        <desc>Die Nachrichten des Tages</desc>
      </programme>
      <programme start="20260701130000 +0200" stop="20260701140000 +0200" channel="zdf.de">
        <title>heute</title>
        <desc>Nachrichtensendung</desc>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)

    #expect(programmes.count == 2)
    #expect(programmes[0].channelTvgID == "das.de")
    #expect(programmes[0].title == "Tagesschau")
    #expect(programmes[0].description == "Die Nachrichten des Tages")
    #expect(programmes[1].channelTvgID == "zdf.de")
    #expect(programmes[1].title == "heute")
    #expect(programmes[1].description == "Nachrichtensendung")
}

@Test func convertsOffsetTimestampToCorrectUTCInstant() throws {
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)
    #expect(programmes.count == 1)

    // 12:00 Uhr Lokalzeit bei +0200 Offset == 10:00 Uhr UTC.
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = try #require(TimeZone(identifier: "UTC"))

    let startComponents = utcCalendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: programmes[0].start
    )
    #expect(startComponents.year == 2026)
    #expect(startComponents.month == 7)
    #expect(startComponents.day == 1)
    #expect(startComponents.hour == 10)
    #expect(startComponents.minute == 0)
    #expect(startComponents.second == 0)

    let stop = try #require(programmes[0].stop)
    let stopComponents = utcCalendar.dateComponents(
        [.year, .month, .day, .hour, .minute, .second],
        from: stop
    )
    #expect(stopComponents.hour == 11)
    #expect(stopComponents.minute == 0)
}

@Test func missingDescYieldsNilDescription() throws {
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)
    #expect(programmes.count == 1)
    #expect(programmes[0].description == nil)
}

@Test func unparsableStartTimestampSkipsProgramme() throws {
    let xml = """
    <tv>
      <programme start="not-a-timestamp" stop="20260701130000 +0200" channel="das.de">
        <title>Kaputt</title>
      </programme>
      <programme start="20260701130000 +0200" stop="20260701140000 +0200" channel="zdf.de">
        <title>heute</title>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)

    // Nur das zweite (valide) Programme bleibt übrig — das erste wird übersprungen, kein Crash.
    #expect(programmes.count == 1)
    #expect(programmes[0].channelTvgID == "zdf.de")
    #expect(programmes[0].title == "heute")
}

@Test func streamingCallbackFiresOncePerProgramme() throws {
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
      <programme start="20260701130000 +0200" stop="20260701140000 +0200" channel="zdf.de">
        <title>heute</title>
      </programme>
      <programme start="20260701140000 +0200" stop="20260701150000 +0200" channel="rtl.de">
        <title>RTL Aktuell</title>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)

    var callbackCount = 0
    var receivedTitles: [String] = []
    try XMLTVParser().parse(data) { programme in
        callbackCount += 1
        receivedTitles.append(programme.title)
    }

    #expect(callbackCount == 3)
    #expect(receivedTitles == ["Tagesschau", "heute", "RTL Aktuell"])
}

@Test func capturesCDATAWrappedTitleAndDescription() throws {
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title><![CDATA[Tom & Jerry <Spezial>]]></title>
        <desc><![CDATA[Action & Spaß für die ganze Familie]]></desc>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)

    // CDATA-Inhalt kommt über parser(_:foundCDATA:), nicht über foundCharacters — darf nicht verloren gehen.
    #expect(programmes.count == 1)
    #expect(programmes[0].title == "Tom & Jerry <Spezial>")
    #expect(programmes[0].description == "Action & Spaß für die ganze Familie")
}

@Test func parsesMinutePrecisionTimestamps() throws {
    // XMLTV-DTD erlaubt verkürzte Zeitstempel — Minuten-Präzision (12 Ziffern) muss geparst werden,
    // nicht stillschweigend verschluckt.
    let xml = """
    <tv>
      <programme start="202607011200 +0200" stop="202607011300 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)
    #expect(programmes.count == 1)

    // 12:00 Lokalzeit bei +0200 == 10:00 UTC, Sekunden auf 00 aufgefüllt.
    var utcCalendar = Calendar(identifier: .gregorian)
    utcCalendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let comps = utcCalendar.dateComponents([.hour, .minute, .second], from: programmes[0].start)
    #expect(comps.hour == 10)
    #expect(comps.minute == 0)
    #expect(comps.second == 0)
}

@Test func parsesFromCallerOpenedInputStream() throws {
    // Streaming-Pfad: der Aufrufer öffnet den (datei-gestützten) Stream, der Parser macht selbst kein I/O.
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title>Tagesschau</title>
      </programme>
    </tv>
    """
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("xmltv-\(UUID().uuidString).xml")
    try Data(xml.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let stream = try #require(InputStream(url: url))
    var titles: [String] = []
    try XMLTVParser().parse(stream) { titles.append($0.title) }
    #expect(titles == ["Tagesschau"])
}

@Test func trimsInsignificantWhitespaceInTitleAndDesc() throws {
    // Pretty-printed Feed: Titel/Beschreibung enthalten umgebende Newlines/Einrückung —
    // die sind laut XMLTV bedeutungslos und dürfen nicht im Ergebnis landen.
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="das.de">
        <title>
          Tagesschau
        </title>
        <desc>
          Die Nachrichten des Tages
        </desc>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)
    #expect(programmes.count == 1)
    #expect(programmes[0].title == "Tagesschau")
    #expect(programmes[0].description == "Die Nachrichten des Tages")
}

@Test func keepsProgrammeWithOmittedStop() throws {
    // XMLTV markiert stop als optional (#IMPLIED). Offene Einträge (24/7-/News-Sender) haben nur
    // start und dürfen nicht verworfen werden; stop bleibt dann nil.
    let xml = """
    <tv>
      <programme start="20260701120000 +0200" channel="news.de">
        <title>Dauernachrichten</title>
      </programme>
    </tv>
    """
    let data = Data(xml.utf8)
    let programmes = try XMLTVParser().parse(data)
    #expect(programmes.count == 1)
    #expect(programmes[0].title == "Dauernachrichten")
    #expect(programmes[0].stop == nil)
}

@Test func malformedXMLThrows() {
    // Abgeschnittenes/kaputtes XML: XMLParser scheitert → parse(_:) muss werfen statt leeren Erfolg zu melden.
    let xml = "<tv><programme start=\"20260701120000 +0200\" channel=\"das.de\"><title>Kaputt"
    let data = Data(xml.utf8)

    #expect(throws: (any Error).self) {
        try XMLTVParser().parse(data)
    }
}

/// **Die Namensliste eines Senders ist gedeckelt** (B-707).
///
/// Die Grenze der Sammelstelle greift zu spät — sie sieht den Sender erst, wenn seine Namensliste
/// vollständig im Speicher steht. Eine fehlerhafte Datei mit sehr vielen Namen an einem Sender
/// liesse sie unbegrenzt wachsen, und die Dubletten-Prüfung liefe je Name über die ganze bisherige
/// Liste.
///
/// Der Speichereffekt ist nicht messbar, die Länge schon — und sie ist der Beleg.
@Test func aChannelContributesAtMostTheCappedNumberOfNames() throws {
    let grenze = XMLTVParser.maxDisplayNamesPerChannel
    let namen = (0..<(grenze + 20)).map { "<display-name>Name \($0)</display-name>" }.joined()
    let xml = "<tv><channel id=\"k\">\(namen)</channel></tv>"

    var gesehen: [ParsedXMLTVChannel] = []
    try XMLTVParser().parse(Data(xml.utf8), onProgramme: { _ in }, onChannel: { gesehen.append($0) })

    let sender = try #require(gesehen.first)
    #expect(sender.displayNames.count == grenze)
    // In Dateireihenfolge gekappt — der Hauptname bleibt der erste.
    #expect(sender.displayNames.first == "Name 0")
    #expect(sender.displayNames.last == "Name \(grenze - 1)")
}

/// **Wiederholungen verbrauchen keine Plätze.** Sonst kappte eine Datei, die denselben Namen
/// mehrfach nennt, die echten Schreibweisen weg.
@Test func repeatedNamesDoNotConsumeCapacity() throws {
    let grenze = XMLTVParser.maxDisplayNamesPerChannel
    let wiederholt = String(repeating: "<display-name>Immer Gleich</display-name>", count: 50)
    let weitere = (1..<grenze).map { "<display-name>Name \($0)</display-name>" }.joined()
    let xml = "<tv><channel id=\"k\">\(wiederholt)\(weitere)</channel></tv>"

    var gesehen: [ParsedXMLTVChannel] = []
    try XMLTVParser().parse(Data(xml.utf8), onProgramme: { _ in }, onChannel: { gesehen.append($0) })

    let sender = try #require(gesehen.first)
    #expect(sender.displayNames.count == grenze)
    #expect(sender.displayNames.first == "Immer Gleich")
}
