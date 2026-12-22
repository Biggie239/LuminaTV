#if DEBUG
import IPTVModels
import IPTVProviders
import IPTVSync
import SwiftUI

/// Prüfstand des Fassungsknopfs auf dem Apple TV (B-908 P4d-2, nur DEBUG, nur UI-Tests und Sichtprüfung).
///
/// Startargument `-UITestTVVersion <Fall>`, dazu `-debugTitleGroupingReadGate YES`: Die App zeigt die **echte, gepushte**
/// Film- oder Serienseite über ihre Hüllen (`MovieDetailEntry`, `SeriesDetailEntry`, `M3USeriesDetailEntry`) in einer
/// Tab-Leiste mit Navigationsstapel — mit der Fassungswahl-Betriebsart an (`platformAllows`). Quelle und Titel sind erfunden
/// und liegen lokal; TMDB hat keinen Zugang, Deck, Titelstand, Folgen und Fortschritt kommen aus netzfreien Lesern über die
/// vorhandenen Nähte. Ein Start öffnet keinen Player (`recordsOnly`). Die Prüfstand-Ansicht steht in `TVVersionHarness`.
///
/// **Das Deck verändern (M7, UF7):** Eine Aktion lässt den Leser anders antworten und meldet dem Modell eine Änderung, so dass der
/// Stempel wechselt. Zwei Wege:
/// - von außen per Darwin-Mitteilung: `xcrun simctl spawn <UDID> notifyutil -p de.lokalwerk.luminatv.uitest.tvversion.<Aktion>`;
/// - per Startargument `-UITestTVVersionDevalueAfter <Sekunden>` (einmal nach dem Start; die Aktion steht in
///   `-UITestTVVersionAction <Aktion>`, Vorgabe `devalue`).
///
/// Aktionen: `devalue` und `catalogReplaced` (Katalog ersetzt: der Leser kennt den Einstieg nicht mehr), `restore`, `lockOther`
/// (andere Fassung gesperrt), `lockCurrent` (die gezeigte Fassung gesperrt: das Seiten-Tor greift), `gateClosed` und `gateOpen`
/// (Debug-Tor), `openSecondLink` (UF14: ein zweiter Top-Shelf-Link auf einen anderen Serientitel über denselben Routingweg, danach ein Tipp aus dem alten
/// Menü). Die Sperren brauchen das Startargument `-UITestTVVersionLocks YES` (Modell mit PIN und Sperrliste).
///
/// Das Startargument `-UITestTVVersionTitleStar YES` öffnet die Auswahl des Titel-Sterns der Prüfnähte (B-908 P5b-3c, D9); die Aktionen
/// `favoriteOn` und `favoriteOff` füllen und leeren den Stern über eine Favoritenzeile auf der zweiten Fassung.
///
/// Kein Produktionsschalter: Im Release-Build gibt es weder Argument noch Code.
enum TVVersionFixture {
    enum Case: String {
        /// Film mit zwei Fassungen.
        case film2
        /// Film mit 24 zweizeiligen Fassungen (Deckel der Fassungsliste).
        case film24
        /// Film mit nur einer Fassung: kein Knopf.
        case film1
        /// Film mit Fremdstand: Der Titelstand kommt aus der anderen Fassung (UF8).
        case filmFremdstand
        /// Xtream-Serie mit zwei Fassungen: A hat Staffel 1 und 2, B nur Staffel 1.
        case serie2
        /// Xtream-Serie, beide Fassungen haben Staffel 1 und 2 (UF9: Staffelübernahme).
        case serieStaffeln
        /// Xtream-Serie mit Weiterschauen-Einstieg auf Folge 3 von Staffel 1 (UF12).
        case serieWeiterschauen
        /// Xtream-Serie, Fassung A hat keine spielbaren Folgen, B vier.
        case serieOhneFolgen
        /// M3U-Serie mit zwei Fassungen (Verzeichnis).
        case m3u2
        /// Xtream-Serie, Fassung B lädt nicht: Fehlerseite mit Fassungsknopf.
        case serieFehlerB
        /// M3U-Serie, Fassung B ist leer: Leerseite mit Fassungsknopf.
        case m3uLeerB
        /// Xtream-Serie wie `serie2`, geöffnet über den echten Top-Shelf-Routingweg (UF14).
        case topShelfSerie
        /// Film wie `film2`, geöffnet über denselben echten Top-Shelf-Routingweg (derselbe Weg gilt für Filme).
        case topShelfFilm
        /// B-908 P4e-2: Film mit drei Fassungen und **echtem** Player. Er scheitert verlässlich ohne Netz (keine Adresse, keine
        /// Zugangsdaten): Die Fehleransicht mit „Andere Fassung wählen“ erscheint (UE1 bis UE3).
        case filmFehler
        /// B-908 P4e-2: Xtream-Serie mit zwei Fassungen und echtem, verlässlich scheiterndem Player (UE4).
        case serieFehler

        /// B-908 P6-3b-2 (UT4-F): der echte Favoriten-Tab (Film) mit einem Titel in zwei Fassungen und einer Einzelkarte. Das
        /// Lese-Tor ist über das Startargument offen, das Schreib-Tor bleibt zu: Das Entfernen läuft über das heutige `toggle`.
        case favoriten

        /// B-908 P6-4b (UT4-W): die echte Startseite mit der Weiterschauen-Reihe (Film): ein Titel in zwei Fassungen (je mit Stand) und
        /// eine Einzelkarte. Das Lese-Tor ist über das Startargument offen; das Entfernen schreibt über den heutigen Weg.
        case weiterschauen

        /// B-908 P6-7b-2 (UT7b): Film mit **einer** Fassung und echtem Katalog (Generation, Kennung); die Aktionen `goneOn` und `goneOff`
        /// säen beziehungsweise räumen einen Favoriten auf einer **entfernten** Fassung (Kennung des Titels, Anker ohne Katalogzeile).
        case filmEntfernt
        /// B-908 P6-7b-3 (UT7b): wie `filmEntfernt` für die Xtream-Serie (Art `series`, eine Fassung `serie-a`).
        case serieEntfernt
        /// B-908 P6-7b-3 (UT7b): wie `filmEntfernt` für die M3U-Serie (eine Verzeichniszeile `kaltenbach-de`, Ableitungsstempel).
        case m3uEntfernt

        /// B-908 P6-8b (UT8): das echte Film-Raster der Gruppe „DE | Filme 4K“ mit einem Titel in zwei Fassungen (`film-0`, `film-1`) und einer
        /// Einzelkarte (`film-c`); der Favorit liegt an `film-0`, das Lese-Tor ist über das Startargument offen. Das Schreib-Tor bleibt zu (der
        /// Simulator öffnet es nie): Das Kartenmenü ist der Basisweg, der Prüfstand belegt Fokus und Menü, nicht den titelweiten Schreibweg.
        case raster

        var isFilm: Bool {
            self == .raster || self == .film2 || self == .film24 || self == .film1 || self == .filmEntfernt || self == .filmFremdstand
                || self == .topShelfFilm || self == .filmFehler || self == .favoriten || self == .weiterschauen
        }
        /// Spielt wirklich ab (und scheitert): Die Prüfnaht öffnet den Player, statt den Start nur festzuhalten.
        var usesRealPlayback: Bool { self == .filmFehler || self == .serieFehler }
        var opensViaTopShelf: Bool { self == .topShelfSerie || self == .topShelfFilm }
        var isXtream: Bool {
            switch self {
            case .serie2, .serieStaffeln, .serieWeiterschauen, .serieOhneFolgen, .serieFehlerB, .topShelfSerie, .serieFehler, .serieEntfernt: true
            default: false
            }
        }
        var versionCount: Int {
            switch self {
            case .film24: 24
            case .film1, .filmEntfernt: 1
            case .filmFehler: 3
            default: 2
            }
        }
    }

    enum Action: String, CaseIterable {
        case devalue, catalogReplaced, restore, lockOther, lockCurrent, gateClosed, gateOpen, openSecondLink
        /// B-908 P5b-3c (Durchstich): legt eine Favoritenzeile auf der **zweiten** Fassung an (erfundene Daten) beziehungsweise räumt alle weg.
        case favoriteOn, favoriteOff
        /// B-908 P6-7b-2 (UT7b): legt einen Favoriten auf einer entfernten Fassung an (Kennung gesetzt) beziehungsweise räumt ihn weg.
        case goneOn, goneOff
    }

    static let argument = "-UITestTVVersion"
    static let devalueAfterArgument = "-UITestTVVersionDevalueAfter"
    static let actionArgument = "-UITestTVVersionAction"
    static let locksArgument = "-UITestTVVersionLocks"
    static let titleStarArgument = "-UITestTVVersionTitleStar"
    static let favoriteOtherArgument = "-UITestTVVersionFavoriteOther"
    static let episodeStandArgument = "-UITestTVVersionEpisodeStand"
    static let notificationPrefix = "de.lokalwerk.luminatv.uitest.tvversion."

    static func requestedCase(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Case? {
        value(of: argument, in: arguments).flatMap(Case.init(rawValue:))
    }

    static func devalueDelay(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Double? {
        value(of: devalueAfterArgument, in: arguments).flatMap(Double.init)
    }

    static func scheduledAction(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Action {
        value(of: actionArgument, in: arguments).flatMap(Action.init(rawValue:)) ?? .devalue
    }

    static func usesLocks(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let raw = value(of: locksArgument, in: arguments) else { return false }
        return raw == "YES" || raw == "1" || raw == "true"
    }

    /// B-908 P5b-3c (D9): Mit `-UITestTVVersionTitleStar YES` lesen die Prüfnähte der drei Seiten die **Auswahl** des Titel-Sterns als offen
    /// (`titleStarGate` = `{ true }`). Das echte Schreib-Gate bleibt zu; der Prüfstand belegt Anzeige und Fokus, keinen Schreibvorgang.
    static func opensTitleStar(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let raw = value(of: titleStarArgument, in: arguments) else { return false }
        return raw == "YES" || raw == "1" || raw == "true"
    }

    /// B-908 P5d-3b (UT3): Mit `-UITestTVVersionEpisodeStand YES` antwortet der Folgenstand-Leser der M3U-Seite fest (Folge 1 in der anderen
    /// Fassung fertig, Folge 2 mit Teilstand) — und `.own`, solange die andere Fassung gesperrt oder das Deck entwertet ist. Der Prüfstand
    /// darf keine gestempelten Zeilen erzeugen; er belegt die Verdrahtung der Seite, nicht das Sperrurteil des Lesers.
    static func usesEpisodeStand(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let raw = value(of: episodeStandArgument, in: arguments) else { return false }
        return raw == "YES" || raw == "1" || raw == "true"
    }

    /// B-908 P5b-3c (UT1d): Mit `-UITestTVVersionFavoriteOther YES` liegt gleich beim Start eine Favoritenzeile auf der zweiten Fassung.
    static func seedsOtherFavorite(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        guard let raw = value(of: favoriteOtherArgument, in: arguments) else { return false }
        return raw == "YES" || raw == "1" || raw == "true"
    }

    private static func value(of name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}

/// Was die netzfreien Leser des Prüfstands gerade antworten: Solange das Deck gilt, liefern sie die Fassungen (ohne die gesperrten);
/// nach dem Entwerten „keine Gruppierung“ (wie bei geschlossenem Tor oder ersetztem Katalog), ist der Einstieg selbst gesperrt,
/// „Einstieg ausgeschlossen“. Zugriff aus den Lesern (Hintergrund) und der Oberfläche, deshalb gesperrt.
final class TVVersionFixtureWorld: @unchecked Sendable {
    private let lock = NSLock()
    private var available = true
    private var lockedIDs: Set<String> = []
    var deckAvailable: Bool { lock.withLock { available } }
    func setDeckAvailable(_ value: Bool) { lock.withLock { available = value } }
    func isLocked(_ id: String) -> Bool { lock.withLock { lockedIDs.contains(id) } }
    func lockID(_ id: String) { lock.withLock { _ = lockedIDs.insert(id) } }
}

/// Die erfundenen Fassungen eines Falls (Namen, Gruppen, Folgen). Reine Werte, ohne Oberfläche.
struct TVVersionFixtureData {
    let fixture: TVVersionFixture.Case
    let sourceID: UUID

    /// UT7b: Generation des Katalogs von `filmEntfernt` (Deck und Katalog tragen sie) und der Anker ohne Katalogzeile.
    static let goneGeneration = UUID(uuidString: "5E7B0C1D-0000-4000-8000-00000000AB07")!
    static let goneAnchor = "film-entfernt"
    static let filmTitle = "Der Leuchtturm von Sankt Ödenwald"
    static let serieTitle = "Die Welle von Kaltenbach"
    static let titleKey = "t:fixture-fassung"
    static let directoryTitleKey = "n:welle-von-kaltenbach|2020"

    /// Sprache und Güte je Fassung: acht Sprachen mal drei Güten ergeben bis zu 24 verschiedene Zeilen.
    private static let languages = ["DE", "EN", "FR", "ES", "IT", "NL", "PL", "TR"]
    private static let qualities = ["4K", "FHD", "HD"]

    private func category(_ index: Int, noun: String) -> String {
        let language = Self.languages[index % Self.languages.count]
        let quality = Self.qualities[(index / Self.languages.count) % Self.qualities.count]
        return "\(language) | \(noun) \(quality)"
    }

    // MARK: Favoriten-Tab (UT4-F)

    /// Der Titel in zwei Fassungen (`film-0`, `film-1`) und die Einzelkarte (`film-c`): Favoriten `film-c` (300), `film-1` (200),
    /// `film-0` (100). In Betriebsart zeigt der Tab zwei Karten, die der Fassungen an der Stelle des frühesten Sterns (`film-0`).
    static let favoritesSingleTitle = "Der Nebel über Hohenmark"
    /// UT8: die Gruppe des Rasters.
    static let rasterGroup = "DE | Filme 4K"
    /// UT4-W: die M3U-Serie in zwei Fassungen (Weiterschauen).
    /// Ableitungsstempel des Serienverzeichnisses (folgt `SeriesGrouping.derivationVersion`, im App-Ziel nicht lesbar). Weicht er ab, baut
    /// der App-Start das Verzeichnis neu, und die Karten-Prüfung von UT4-W wird laut rot.
    static let seriesDerivationVersion = 5
    static let continueSeriesTitle = "Die Nachtfähre"

    // MARK: Film

    /// Der zweite Filmtitel (zweiter Top-Shelf-Link): eigener Name, Fassungen in Französisch und Italienisch.
    static let secondFilmTitle = "Der Nebel über Hohenmark"
    static let secondFilmIDs = ["film-c", "film-d"]

    var filmIDs: [String] { (0..<fixture.versionCount).map { "film-\($0)" } }

    private func filmGroup(of id: String) -> [String] { Self.secondFilmIDs.contains(id) ? Self.secondFilmIDs : filmIDs }

    func filmRow(_ id: String) -> CachedChannelSnapshot {
        let second = Self.secondFilmIDs.contains(id)
        let index = filmGroup(of: id).firstIndex(of: id) ?? 0
        let group = second ? "\(["FR", "IT"][index]) | Filme \(index == 0 ? "HD" : "FHD")" : category(index, noun: "Filme")
        return CachedChannelSnapshot(
            streamID: id, name: second ? Self.secondFilmTitle : Self.filmTitle, groupTitle: group, kind: .vod, sourceID: sourceID
        )
    }

    func filmDeck(entry: TitleEntryRef, world: TVVersionFixtureWorld) -> TitleVersionDeckResult {
        guard world.deckAvailable else { return .ungrouped }
        guard !world.isLocked(entry.channelStreamID ?? "") else { return .entryExcluded }
        let ids = filmGroup(of: entry.channelStreamID ?? "")
        return .deck(TitleVersionDeck(
            entry: entry, scope: TitleVersionLookup.Scope(sourceID: sourceID, kind: .vod, titleKey: Self.titleKey + (ids == filmIDs ? "" : "-2")),
            generation: fixture == .filmEntfernt ? Self.goneGeneration : nil, versions: ids.filter { !world.isLocked($0) }.map(filmRow)
        ))
    }

    // MARK: Xtream-Serie

    /// Der zweite Serientitel (UF14: zweiter Link): eigener Name, eigene Fassungen, eigene Gruppen.
    static let secondSeriesTitle = "Das Echo von Brunnenfeld"
    static let secondSeriesIDs = ["serie-c", "serie-d"]

    var seriesIDs: [String] { fixture == .serieEntfernt ? ["serie-a"] : ["serie-a", "serie-b"] }

    /// Die Fassungen, zu denen eine Serienkennung gehört (der erste oder der zweite Titel).
    private func seriesGroup(of id: String) -> [String] { Self.secondSeriesIDs.contains(id) ? Self.secondSeriesIDs : seriesIDs }

    func seriesRow(_ id: String) -> CachedChannelSnapshot {
        let second = Self.secondSeriesIDs.contains(id)
        let index = seriesGroup(of: id).firstIndex(of: id) ?? 0
        // Der zweite Titel steht in anderen Sprachen (Französisch, Italienisch), damit ein Menü des ersten nie mit dem des zweiten verwechselt wird.
        let language = second ? ["FR", "IT"][index] : nil
        let group = language.map { "\($0) | Serien \(index == 0 ? "HD" : "FHD")" } ?? category(index, noun: "Serien")
        return CachedChannelSnapshot(
            streamID: id, name: second ? Self.secondSeriesTitle : Self.serieTitle, groupTitle: group, kind: .series, sourceID: sourceID
        )
    }

    func seriesDeck(entry: TitleEntryRef, world: TVVersionFixtureWorld) -> TitleVersionDeckResult {
        guard world.deckAvailable else { return .ungrouped }
        guard !world.isLocked(entry.channelStreamID ?? "") else { return .entryExcluded }
        let ids = seriesGroup(of: entry.channelStreamID ?? "")
        return .deck(TitleVersionDeck(
            entry: entry, scope: TitleVersionLookup.Scope(sourceID: sourceID, kind: .series, titleKey: Self.titleKey + (ids == seriesIDs ? "" : "-2")),
            generation: fixture == .serieEntfernt ? Self.goneGeneration : nil, versions: ids.filter { !world.isLocked($0) }.map(seriesRow)
        ))
    }

    /// Staffeln mit Folgenzahl je Fassung: A hat Staffel 1 (vier Folgen) und 2 (drei), B nur Staffel 1 — außer in den Fällen, die es anders
    /// brauchen (`serieStaffeln`: beide haben beide; `serieOhneFolgen`: A hat keine).
    private func seasons(for id: String) -> [Int: Int] {
        switch fixture {
        case .serieStaffeln: return [1: 4, 2: 3]
        case .serieOhneFolgen: return id == "serie-a" ? [:] : [1: 4]
        default: return id == "serie-a" ? [1: 4, 2: 3] : [1: 4]
        }
    }

    func seriesInfo(for id: String) -> XtreamSeriesInfo {
        let base = ["serie-a": 1_000, "serie-b": 2_000, "serie-c": 3_000, "serie-d": 4_000][id] ?? 1_000
        let second = Self.secondSeriesIDs.contains(id)
        var episodes: [Int: [XtreamEpisode]] = [:]
        for (season, count) in seasons(for: id) {
            episodes[season] = (1...count).map {
                XtreamEpisode(
                    id: base + season * 10 + $0, episodeNum: $0, title: "Folge \($0)", containerExtension: "mp4", season: season
                )
            }
        }
        return XtreamSeriesInfo(
            info: XtreamSeriesDetail(
                name: second ? Self.secondSeriesTitle : Self.serieTitle, cover: nil,
                plot: second ? "Ein trockener Brunnen, ein Echo und die Frage, wer darin zuhört."
                    : "Ein Küstendorf, ein Rätsel und eine Welle, die jedes Jahr zur selben Stunde kommt.",
                cast: nil, genre: nil, categoryID: nil
            ),
            seasons: nil, episodesBySeasonNumber: episodes
        )
    }

    // MARK: M3U-Serie (Verzeichnis)

    var directoryKeys: [String] { fixture == .m3uEntfernt ? ["kaltenbach-de"] : ["kaltenbach-de", "kaltenbach-en"] }

    func directoryRow(_ key: String) -> CachedSeriesSnapshot {
        let index = directoryKeys.firstIndex(of: key) ?? 0
        return CachedSeriesSnapshot(
            sourceID: sourceID, groupTitle: category(index, noun: "Serien"), seriesKey: key, displayTitle: Self.serieTitle,
            logoURL: nil, episodeCount: 6, titleKey: Self.directoryTitleKey
        )
    }

    func directoryDeck(entry: SeriesDirectoryRef, world: TVVersionFixtureWorld) -> SeriesDirectoryDeckResult {
        guard world.deckAvailable else { return .ungrouped }
        guard !world.isLocked(entry.seriesKey) else { return .entryExcluded }
        return .deck(SeriesDirectoryDeck(
            entry: entry, titleKey: Self.directoryTitleKey, generation: fixture == .m3uEntfernt ? Self.goneGeneration : nil,
            versions: directoryKeys.filter { !world.isLocked($0) }.map(directoryRow)
        ))
    }

    /// Folgen einer Verzeichniszeile: A hat Staffel 1 (vier Folgen) und Staffel 2 (zwei), B (außer im Leerfall) nur Staffel 1;
    /// im Fall `m3uLeerB` hat B keine.
    func directoryEpisodes(key: String, group: String?) -> [CachedChannelSnapshot] {
        if key == "kaltenbach-en", fixture == .m3uLeerB { return [] }
        let seasons = key == "kaltenbach-de" ? [1: 4, 2: 2] : [1: 4]
        return seasons.keys.sorted().flatMap { season in
            (1...(seasons[season] ?? 1)).map { number in
                CachedChannelSnapshot(
                    streamID: "\(key)-\(season)-\(number)", name: "Folge \(number)", groupTitle: group,
                    streamURL: "http://127.0.0.1:9/\(key)-\(season)-\(number).mp4", kind: .series, sourceID: sourceID,
                    seriesKey: key, seasonNumber: season, episodeNumber: number
                )
            }
        }
    }
}
#endif
