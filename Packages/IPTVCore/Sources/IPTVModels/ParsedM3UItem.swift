import Foundation

public struct ParsedM3UItem: Sendable, Equatable {
    public var name: String
    public var url: String
    public var tvgID: String?
    public var tvgName: String?
    public var tvgLogo: String?
    public var groupTitle: String?
    /// Optionale Beschreibung aus `#EXTDESC:` bzw. `tvg-description`/`plot` am `#EXTINF`
    /// (B-809). Leer bleibt `nil` — die Detailseite zeigt sonst nichts statt einer leeren Fläche.
    public var plot: String?
    /// EPG-Zeitversatz in Sekunden aus `tvg-shift` (B-893 PR 2), `nil` = kein Versatz. Der Parser
    /// legt hier bereits die Kopf-Vorgabe ein, wenn der Eintrag kein eigenes Attribut trägt.
    public var epgShiftSeconds: Int?
    /// Radiosender laut Playlist (`radio="true"`, B-893 Teil 3). **Steht bewusst zwischen dem
    /// Versatz und der Sendernummer:** Der `Int?` darüber belegt 9 von 16 Byte, das `Bool` nimmt
    /// eines der drei freien Byte dahinter, und die Sendernummer (`UInt32`, 4-Byte-Ausrichtung)
    /// bleibt an ihrem Platz — das Element wächst nicht. Hinter der Nummer stünde es in einem
    /// neuen 8-Byte-Block.
    public var isRadio: Bool = false
    /// Senderzahl des Anbieters (`tvg-chno`, B-893 PR 3), `nil` = keine. Gültig sind 1 bis 999.999
    /// (`TVGChannelNumber`). **Gespeichert als `UInt32` mit 0 = keine Nummer**, nicht als `Int?`:
    /// Hinter dem 9-Byte-`Int?` des Versatzes bleiben im 16-Byte-Block vier freie Byte, genau
    /// genug für ein `UInt32` — ein weiteres optionales Feld ließe das Element wachsen, und der
    /// 50.000-Zeilen-Parser hält Tausende davon gleichzeitig.
    private var channelNumberStorage: UInt32 = 0
    public var channelNumber: Int? {
        get { channelNumberStorage == 0 ? nil : Int(channelNumberStorage) }
        set { channelNumberStorage = newValue.flatMap { UInt32(exactly: $0) } ?? 0 }
    }

    public init(
        name: String,
        url: String,
        tvgID: String? = nil,
        tvgName: String? = nil,
        tvgLogo: String? = nil,
        groupTitle: String? = nil,
        plot: String? = nil,
        epgShiftSeconds: Int? = nil,
        channelNumber: Int? = nil,
        isRadio: Bool = false
    ) {
        self.name = name
        self.url = url
        self.tvgID = tvgID
        self.tvgName = tvgName
        self.tvgLogo = tvgLogo
        self.groupTitle = groupTitle
        self.plot = plot
        self.epgShiftSeconds = epgShiftSeconds
        self.channelNumber = channelNumber
        self.isRadio = isRadio
    }
}

/// Vollständiges Parse-Ergebnis einer M3U-Playlist: Einträge plus optionale EPG-Adresse aus dem
/// `#EXTM3U`-Kopf (`url-tvg`, Variante `x-tvg-url`). `epgURL` ist der rohe Attributwert —
/// Validierung macht der Konsument; persistiert wird die Adresse nie (nur transient für den Fetch).
public struct ParsedM3UPlaylist: Sendable, Equatable {
    public var items: [ParsedM3UItem]
    public var epgURL: String?
    /// Anfrage-Header je Eintrag (B-893), Schlüssel = `ParsedM3UItem.url` (die Adresse OHNE
    /// `|Name=Wert`-Anhang). Nur Einträge mit gültigem User-Agent und/oder Referer stehen hier.
    /// Bewusst NICHT am `ParsedM3UItem`: Das Element bleibt gleich groß, und die Werte erreichen
    /// nur den Import, der sie nie speichert.
    public var requestHints: [String: StreamRequestHints]

    public init(
        items: [ParsedM3UItem],
        epgURL: String? = nil,
        requestHints: [String: StreamRequestHints] = [:]
    ) {
        self.items = items
        self.epgURL = epgURL
        self.requestHints = requestHints
    }
}

public struct ParsedProgramme: Sendable, Equatable {
    public var channelTvgID: String
    public var title: String
    public var description: String?
    public var start: Date
    /// XMLTV markiert `stop` als `#IMPLIED` (optional) — offene Einträge (24/7-/News-Sender) haben nur `start`.
    public var stop: Date?

    public init(
        channelTvgID: String,
        title: String,
        description: String? = nil,
        start: Date,
        stop: Date? = nil
    ) {
        self.channelTvgID = channelTvgID
        self.title = title
        self.description = description
        self.start = start
        self.stop = stop
    }
}

/// **Eine Senderdefinition aus dem XMLTV-Feed** (B-707).
///
/// Der Feed beschreibt am Anfang seine Sender — Kennung und Anzeigename — und danach die
/// Sendungen, die sich über die Kennung darauf beziehen. Bis B-707 hat die App diesen ersten Teil
/// vollständig überlesen: Sie brauchte nur die Kennung, und die steht auch an jeder Sendung.
///
/// **Gebraucht wird er, weil manche Anbieter ihre Kennungen unbrauchbar vergeben.** Bei einer der
/// Testquellen fanden nur 364 von 3.010 Sendern ihr Programm (12 %), bei der Kontrollquelle 96 %.
/// Der Anzeigename ist dann das einzige, worüber sich Sender und Programm noch zusammenführen
/// lassen.
public struct ParsedXMLTVChannel: Sendable, Equatable {
    public let channelID: String
    /// **Alle Namen dieses Senders, in der Reihenfolge der Datei** — XMLTV erlaubt mehrere
    /// `<display-name>` je Sender (Kurzform, Langform, andere Sprache). Der erste ist der
    /// Hauptname; die weiteren sind Zweitnamen.
    ///
    /// **Die Reihenfolge ist die Aussage** (Nutzerentscheid 2026-08-12): Ein Name, den genau ein
    /// Sender als HAUPTnamen trägt, gehört ihm — auch wenn ihn andere als Zweitnamen führen.
    /// Zweitnamen greifen nur dort, wo sie eindeutig sind. Damit findet ein Sender sein Programm
    /// auch über eine Kurzform, ohne dass ein anderer seines verliert.
    public let displayNames: [String]

    /// Der Hauptname — für Aufrufer, die nur einen brauchen.
    public var displayName: String? { displayNames.first }

    /// **Das Senderlogo aus `<channel><icon src>`** (B-904) — die rohe Adresse, getrimmt und höchstens
    /// `XMLTVParser.maxIconURLBytes` UTF-8-Bytes lang, sonst `nil`. Der Parser prüft kein Schema: Ob die
    /// Adresse brauchbar ist, entscheidet erst `CleanHTTPAddress` beim Sammeln.
    public let iconURL: String?

    public init(channelID: String, displayNames: [String], iconURL: String? = nil) {
        self.channelID = channelID
        self.displayNames = displayNames
        self.iconURL = iconURL
    }
}
