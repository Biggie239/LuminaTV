import Foundation
import IPTVModels

/// **Der Stand einer Folge in einer ANDEREN freien Fassung desselben Titels** (B-908 P5d, Plan §29.29.2 A): ein
/// gelesener **Wert**, nie ein Ziel. Er trägt bewusst keinen Titel, keinen Serientitel und keine Dateiendung der
/// fremden Zeile — nur das, was die Seite für „Gesehen“, Balken, Restzeit und Startwahl braucht.
public struct TitleEpisodeStand: Sendable, Equatable {
    /// Die Stream-Kennung der **fremden** Folge. Die Seite nutzt sie nie als Ziel; sie dient nur der Rückverfolgung
    /// (und `TitleStandResolution`, das den fremden Stand von einem eigenen unterscheidet).
    public let streamID: String
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let updatedAt: Date
    public let finished: Bool

    public init(streamID: String, positionSeconds: Double, durationSeconds: Double, updatedAt: Date, finished: Bool) {
        self.streamID = streamID
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
        self.finished = finished
    }
}

/// **Was der Folgenstand-Leser über eine Serie sagt:** die fremden Stände je Staffel und Folge — und, welche der
/// **eigenen** Folgen keine Anreicherung bekommen (`withheld`, Befund F9: eine einzeln gesperrte eigene Folge zeigt nie
/// einen Stand aus einer anderen Fassung).
public struct TitleEpisodeStandReading: Sendable, Equatable {
    /// Fremde Stände, nach (Staffel, Folge). Folgen der eigenen Fassung stehen hier nie.
    public let foreign: [EpisodeNumbering: TitleEpisodeStand]
    /// Eigene Stream-Kennungen, die keine Anreicherung bekommen.
    public let withheld: Set<String>
    /// **Die Ausblendungsmarke dieses Leseversuchs** (B-908 P5d-3b): die Menge `HiddenGroupKey` der Quelle (Art
    /// Serie), die der Versuch **selbst** gelesen hat — dieselbe Form wie im Stempel. Die Seite übernimmt das Ergebnis nur, wenn sie
    /// der aktuellen Marke gleicht. `nil`: ohne Marke (eigener Stand, Prüfnähte). Zählt nicht zur Gleichheit zweier Lesungen.
    public let hiddenGroups: Set<HiddenGroupKey>?

    public init(foreign: [EpisodeNumbering: TitleEpisodeStand], withheld: Set<String> = [], hiddenGroups: Set<HiddenGroupKey>? = nil) {
        self.foreign = foreign
        self.withheld = withheld
        self.hiddenGroups = hiddenGroups
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.foreign == rhs.foreign && lhs.withheld == rhs.withheld }

    /// Nur der eigene Stand gilt.
    public static let own = TitleEpisodeStandReading(foreign: [:], withheld: [])

    /// Ohne fremden Stand gilt der eigene Stand; `withheld` ändert dann nichts.
    public var isOwn: Bool { foreign.isEmpty }
}

/// **Der Stempel einer Folgenstand-Lesung** (B-908 P5d, Plan §29.29.2 A): wofür eine gelesene Überlagerung gilt.
/// Alle Bestandteile stehen **beim Auslöser** fest und werden an der Schreibstelle und beim Zeichnen mit dem Wert von
/// jetzt verglichen; ein Stempel kehrt nicht zurück, weil Zähler nur steigen.
public struct TitleEpisodeStamp: Sendable, Equatable, Hashable {
    /// Einstieg der Seite, Sperrrevision, Katalogzähler und Tor-Generation.
    public let deck: TitleDeckStamp
    /// `SeriesEpisodeListEpoch.current`; die M3U-Seite hat keine Listen und trägt konstant 0.
    public let listEpoch: Int
    /// Die ausgeblendeten Gruppen der Quelle für die Art Serie — **dieselbe Schlüsselart** wie beim Deck-Leser
    /// (`HiddenGroupKey`, Befund N4), damit auch „Ohne Gruppe“ (`groupTitle == nil`) als eigener Eintrag zählt.
    /// Eine Menge: gleich, wenn derselbe Inhalt vorliegt, unabhängig von der Reihenfolge.
    public let hiddenGroups: Set<HiddenGroupKey>
    /// Der Ladelauf der eigenen Folgenliste; ein Neuladen entwertet jede Überlagerung der alten Liste.
    public let loadRun: Int

    public init(deck: TitleDeckStamp, listEpoch: Int, hiddenGroups: Set<HiddenGroupKey>, loadRun: Int) {
        self.deck = deck
        self.listEpoch = listEpoch
        self.hiddenGroups = hiddenGroups
        self.loadRun = loadRun
    }
}

/// **Das Fach für den Folgenstand einer Serienseite** (B-908 P5d, Plan §29.29.2 A) — Geschwister von `TitleStandSlot`,
/// dieselben Regeln, anderer Stempel und anderer Wert: `begin` zählt die Laufnummer hoch und leert das Fach vor dem ersten
/// `await`; `finish` schreibt nur für den jüngsten, nicht abgebrochenen Lauf unter dem Stempel von jetzt. „Erledigt“
/// heißt: Der Lauf ist unter dem Stempel von jetzt zu Ende, mit oder ohne Wert (Lesefehler); ein abgebrochener oder
/// veralteter Lauf ist nie erledigt.
public struct TitleEpisodeSlot: Sendable, Equatable {
    public private(set) var run = 0
    private var stamp: TitleEpisodeStamp?
    private var held: TitleEpisodeStandReading?
    private var settled = false

    public init() {}

    @discardableResult
    public mutating func begin(_ stamp: TitleEpisodeStamp) -> Int {
        run += 1
        self.stamp = stamp
        held = nil
        settled = false
        return run
    }

    /// Schließt einen Lauf ab. `result == nil` heißt Lesefehler: erledigt, ohne Wert.
    @discardableResult
    public mutating func finish(
        run: Int, now: TitleEpisodeStamp, result: TitleEpisodeStandReading?, isCancelled: Bool
    ) -> Bool {
        guard !isCancelled, run == self.run, let stamp, stamp == now else { return false }
        held = result
        settled = true
        return true
    }

    /// Die gelesene Lesung, nur unter einem Stempel, der dem des Laufs gleicht.
    public func reading(now: TitleEpisodeStamp) -> TitleEpisodeStandReading? {
        guard let stamp, stamp == now else { return nil }
        return held
    }

    /// Ob der Lauf unter dem Stempel von jetzt erledigt ist (mit oder ohne Wert).
    public func isSettled(now: TitleEpisodeStamp) -> Bool {
        guard let stamp, stamp == now else { return false }
        return settled
    }
}
