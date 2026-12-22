import SwiftUI
import IPTVModels
import IPTVSync

/// **Der Inhaltsträger einer Bühnen-Folie** (B-979 PR 2): was an einer Folie hängt, ohne dass die Aufrufer die drei
/// Fälle einzeln auspacken müssen — und die eine Stelle, die entscheidet, was auf die Bühne darf.
extension HomeContent.HeroContent {
    /// Die Kanalzeile bei Film und Xtream-Serie, sonst `nil`.
    var channel: CachedChannel? {
        switch self {
        case .movie(let channel), .xtreamSeries(let channel): channel
        case .m3uSeries: nil
        }
    }

    /// Nur der Film: Anbieter-Nachladen und Anreicherung der Bühne sind Film-Wege (`get_vod_info`,
    /// `MovieEnrichmentFlow`) — für Serien gibt es dort bewusst nichts zu tun (B-979 PR 2: kein neuer Netzweg).
    var movieChannel: CachedChannel? {
        if case .movie(let channel) = self { channel } else { nil }
    }

    var isSeries: Bool {
        if case .movie = self { false } else { true }
    }

    var sourceID: UUID? {
        switch self {
        case .movie(let channel), .xtreamSeries(let channel): channel.sourceID
        case .m3uSeries(let series): series.sourceID
        }
    }

    /// Das Datum des „NEU"-Abzeichens (Anbieterdatum bei Xtream, „zuletzt neue Episode" bei M3U-Serien).
    var newBadgeDate: Date? {
        switch self {
        case .movie(let channel), .xtreamSeries(let channel): channel.newBadgeDate
        case .m3uSeries(let series): series.newBadgeDate
        }
    }

    /// Der Katalogname (roh) bzw. Verzeichnistitel.
    var catalogName: String {
        switch self {
        case .movie(let channel), .xtreamSeries(let channel): channel.name
        case .m3uSeries(let series): series.displayTitle
        }
    }

    /// Ein Favoriten-Eintrag als Bühnen-Inhalt — Film, Xtream-Serie und M3U-Serie; Sender gehören nie auf die Bühne (E4).
    ///
    /// **Eine Serien-Kanalzeile wird nur bei einer Xtream-Quelle zur Serie**: Bei M3U-Quellen ist eine
    /// `.series`-Kanalzeile eine einzelne Episode (`ChannelRouting`), bei unbekannter Quelle gibt es kein Seriendetail.
    /// `sourceKind` ist die Art der Quelle der Zeile, `nil` wenn sie nicht mehr auflösbar ist.
    init?(_ entry: HomeContent.HomeFavoriteEntry, sourceKind: SourceKind?) {
        switch entry {
        case .channel(let channel):
            switch channel.kind {
            case .vod: self = .movie(channel)
            case .series:
                guard sourceKind == .xtream else { return nil }
                self = .xtreamSeries(channel)
            case .live: return nil
            }
        case .series(let series):
            self = .m3uSeries(series)
        }
    }
}

/// **Wohin ein Tipp auf eine Bühnen-Folie führt** (B-979 PR 2) — als Wert, damit die Zuordnung prüfbar ist, ohne die
/// Zustände der Startseite zu berühren. **Eine Route startet bei einer Serie nie den Player:** Sie öffnet das Seriendetail
/// oder tut (ohne auflösbare Quelle) nichts (`HeroNavigation.open`). Die Folge einer Serien-Folie startet
/// `playStageSeries` (B-979 PR 3), das bei jedem Fehler auf diese Route zurückfällt.
enum HeroSlideRoute {
    /// Direkt abspielen — nur der Film.
    case playMovie(CachedChannel)
    /// Detailseite eines Films (über das gemeinsame Kanal-Routing).
    case openMovie(CachedChannel)
    /// Seriendetail einer Xtream-Serie — nur mit auflösbarer Xtream-Quelle.
    case openXtreamSeries(CachedChannel)
    /// Seriendetail einer M3U-Serie — nur mit auflösbarer Quelle.
    case openSeriesDirectory(CachedSeriesSnapshot)

    /// Die Quelle, gegen die die Route aufgelöst wird.
    var sourceID: UUID? {
        switch self {
        case .playMovie(let channel), .openMovie(let channel), .openXtreamSeries(let channel): channel.sourceID
        case .openSeriesDirectory(let series): series.sourceID
        }
    }
}

extension HomeContent.HeroContent {
    /// „Abspielen": der Film spielt; bei **Serien ist es der Rückfall** (das Seriendetail) — die Folge selbst bestimmt und
    /// startet `playStageSeries`.
    var playRoute: HeroSlideRoute {
        switch self {
        case .movie(let channel): .playMovie(channel)
        case .xtreamSeries(let channel): .openXtreamSeries(channel)
        case .m3uSeries(let series): .openSeriesDirectory(series)
        }
    }

    /// Antippen und „Mehr Infos": immer die Detailseite.
    var detailsRoute: HeroSlideRoute {
        switch self {
        case .movie(let channel): .openMovie(channel)
        case .xtreamSeries(let channel): .openXtreamSeries(channel)
        case .m3uSeries(let series): .openSeriesDirectory(series)
        }
    }
}

/// **Die Ausführung einer Bühnen-Route** (B-979 PR 2) — frei von der Ansicht, damit die tatsächliche
/// Navigation prüfbar ist. Serienziele werden **nur nach erfolgreicher Quellenauflösung** gesetzt; sonst bricht die
/// Route ab. Anders als das allgemeine Kanal-Routing (`routedCardSelection`) fällt eine Serie nie in den Direct-Play-Zweig.
enum HeroNavigation {
    /// Die Ziele der Startseite, an die eine Route schreibt.
    struct Targets {
        let series: Binding<ChannelDetailTarget?>
        let movie: Binding<ChannelDetailTarget?>
        let m3uSeries: Binding<M3USeriesDetailTarget?>
        let player: Binding<CachedChannel?>
    }

    @MainActor
    static func open(_ route: HeroSlideRoute, source: Source?, targets: Targets) {
        let (seriesTarget, movieTarget, m3uSeriesTarget, selectedChannel) = (
            targets.series, targets.movie, targets.m3uSeries, targets.player
        )
        switch route {
        case .playMovie(let channel):
            selectedChannel.wrappedValue = channel
        case .openMovie(let channel):
            routedCardSelection(
                channel: channel, source: source,
                seriesTarget: seriesTarget, movieTarget: movieTarget, selectedChannel: selectedChannel
            )
        case .openXtreamSeries(let channel):
            guard let source, source.kind == .xtream else { return }
            seriesTarget.wrappedValue = ChannelDetailTarget(
                channel: CachedChannelSnapshot(copying: channel), source: SourceSnapshot(copying: source)
            )
        case .openSeriesDirectory(let series):
            guard let source else { return }
            m3uSeriesTarget.wrappedValue = M3USeriesDetailTarget(
                series: series, source: SourceSnapshot(copying: source), preferredEpisodeStreamID: nil
            )
        }
    }
}

extension HomeContent {
    /// Die Kennung einer Folie: bei Kanälen die Karten-Kennung (Quelle, Art, Stream), bei M3U-Serien die der
    /// Favoriten-Karte (`favoriteCardID`) — die Kennungen kollidieren nicht, und Mischung, Filter und Folien-ID sind
    /// dieselbe Zeichenkette.
    func heroIdentity(_ content: HeroContent) -> String {
        switch content {
        case .movie(let channel), .xtreamSeries(let channel): cardIdentity(channel)
        case .m3uSeries(let series): favoriteCardID(for: .series(series))
        }
    }

    /// **Antippen und „Mehr Infos"** (iOS und Apple TV): Film und Xtream-Serie über `select` (die Xtream-Serie führt
    /// dort ins Seriendetail), M3U-Serie ins Seriendetail des Verzeichnisses.
    func openHeroSlideDetails(_ slide: HeroSlide) {
        open(slide.content.detailsRoute)
    }

    /// Führt eine Route aus (`HeroNavigation.open`): Serien nur mit auflösbarer Quelle, nie über den Player.
    func open(_ route: HeroSlideRoute) {
        HeroNavigation.open(
            route, source: route.sourceID.flatMap { sourcesByID[$0] },
            targets: HeroNavigation.Targets(
                series: $seriesTarget, movie: $movieTarget, m3uSeries: $m3uSeriesTarget, player: $selectedChannel
            )
        )
    }
}

extension HomeContent.HomeFavoriteEntry {
    /// Die Quelle des Eintrags (Kanalzeile bzw. Verzeichnis-Serie).
    var sourceID: UUID? {
        switch self {
        case .channel(let channel): channel.sourceID
        case .series(let series): series.sourceID
        }
    }
}
