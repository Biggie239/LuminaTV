import SwiftUI
import IPTVDesignSystem
import IPTVPlayerSession
import IPTVModels
import IPTVSync

/// Geteilte Routing-Wahrheit für Kanal-Taps (Task 3, Design-Finish): Serie → `SeriesDetailScreen`,
/// Xtream-VOD → `MovieDetailScreen`, alles andere Direct-Play. Aus `SourceChannelListView
/// .channelRow(for:now:)` extrahiert (reine Verschiebung, kein Verhaltensunterschied) — jetzt
/// wiederverwendbar für Home/Grids/Live-Liste (Task 5/6), die dieselbe Verzweigung brauchen.
enum ChannelRoute: Equatable {
    case seriesDetail
    case movieDetail
    case directPlay
}

enum ChannelRouting {
    /// Reine Entscheidung ohne View-Bau (Muster wie zuvor inline in `SourceChannelListView`):
    /// VOD navigiert zur Detail-Seite — seit B-421 auch für M3U (`MovieDetailScreen` hat einen
    /// Playlist-Pfad; zuvor Xtream-only). Serien navigieren weiterhin NUR bei Xtream-Quellen
    /// zu `SeriesDetailScreen` (B-410 Teil 2): `SeriesEpisodeLoader
    /// .load` wirft für Nicht-Xtream-Quellen `invalidSource`; ein M3U-`.series`-Eintrag ist
    /// technisch eine einzelne, direkt abspielbare EPISODEN-Datei — die Serien-EBENE erreicht
    /// man bei M3U über die Verzeichnis-Karten (B-425, `SeriesGroupGridScreen` →
    /// `M3USeriesDetailScreen`), nicht über den Tap auf eine Episode (Suche/Favoriten zeigen
    /// Episoden weiterhin einzeln, Direct-Play).
    static func route(for channel: CachedChannel, source: Source?) -> ChannelRoute {
        route(kind: channel.kind, source: source)
    }

    /// Snapshot-Fassung (B-410 Teil 2, `ChannelGroupScreen`): dieselbe Entscheidung, nur ohne
    /// `@Model`-Zugriff — Snapshot-basierte Listen (gedeckelte Kanal-Fenster) tragen `kind` direkt.
    static func route(for snapshot: CachedChannelSnapshot, source: Source?) -> ChannelRoute {
        route(kind: snapshot.kind, source: source)
    }

    private static func route(kind: ChannelKind, source: Source?) -> ChannelRoute {
        if kind == .series, let source, source.kind == .xtream {
            return .seriesDetail
        } else if kind == .vod, source != nil {
            // B-421: auch M3U-Filme navigieren zur Detailseite — `MovieDetailScreen` kennt
            // seit diesem Branch einen Playlist-Pfad (Basis aus Titel/Logo + TMDB-Titel-
            // Matching) statt des Xtream-`vodInfo`. Nur ohne auflösbare Quelle bleibt
            // Direct-Play (Playback scheitert dort ohnehin kontrolliert).
            return .movieDetail
        } else {
            return .directPlay
        }
    }
}

/// Baut die geroutete Zeile: `label` bekommt den Tap-Handler NUR im Direct-Play-Fall (`nil` bei
/// Serie/Film, da dort der `NavigationLink` selbst den Tap übernimmt — ein zusätzlicher Handler
/// auf der Zeile käme dem NavigationLink ins Gehege). Aus der ehemals doppelt vorhandenen
/// `Group { if … }`-Verzweigung in `SourceChannelListView.channelRow` extrahiert.
@MainActor
@ViewBuilder
func routedChannelRow<Label: View>(
    channel: CachedChannel,
    source: Source?,
    selectedChannel: Binding<CachedChannel?>,
    @ViewBuilder label: @escaping (_ onTap: (() -> Void)?) -> Label
) -> some View {
    switch ChannelRouting.route(for: channel, source: source) {
    case .seriesDetail:
        if let source {
            NavigationLink {
                SeriesDetailEntry(snapshot: CachedChannelSnapshot(copying: channel), source: SourceSnapshot(copying: source))
            } label: { label(nil) }
        } else {
            // Unerreichbar: `.seriesDetail` liefert `route(for:)` nur, wenn `source` nicht `nil`
            // ist — zweiter Gurt gegen einen künftigen Refactor statt Force-Unwrap.
            label { selectedChannel.wrappedValue = channel }
        }
    case .movieDetail:
        if let source {
            NavigationLink {
                MovieDetailEntry(
                    snapshot: CachedChannelSnapshot(copying: channel), source: SourceSnapshot(copying: source)
                )
            } label: { label(nil) }
        } else {
            label { selectedChannel.wrappedValue = channel }
        }
    case .directPlay:
        label { selectedChannel.wrappedValue = channel }
    }
}

/// Snapshot-Fassung von `routedChannelRow` (B-410 Teil 2, `ChannelGroupScreen`): identische
/// Verzweigung, nur gegen `CachedChannelSnapshot` statt `@Model` gebunden — `SeriesDetailScreen`/
/// `MovieDetailScreen` brauchen ohnehin nur Primitive/`PlayableItem`, kein `@Model`-Zugriff nötig.
@MainActor
@ViewBuilder
func routedChannelRow<Label: View>(
    snapshot: CachedChannelSnapshot,
    source: Source?,
    selectedChannel: Binding<CachedChannelSnapshot?>,
    @ViewBuilder label: @escaping (_ onTap: (() -> Void)?) -> Label
) -> some View {
    switch ChannelRouting.route(for: snapshot, source: source) {
    case .seriesDetail:
        if let source {
            NavigationLink {
                SeriesDetailEntry(snapshot: snapshot, source: SourceSnapshot(copying: source))
            } label: { label(nil) }
        } else {
            label { selectedChannel.wrappedValue = snapshot }
        }
    case .movieDetail:
        if let source {
            NavigationLink {
                MovieDetailEntry(snapshot: snapshot, source: SourceSnapshot(copying: source))
            } label: { label(nil) }
        } else {
            label { selectedChannel.wrappedValue = snapshot }
        }
    case .directPlay:
        label { selectedChannel.wrappedValue = snapshot }
    }
}

/// Direct-Play-Präsentation + Quelle-nicht-gefunden-Fallback (aus `SourceChannelListView`s
/// `fullScreenCover(item: $selectedChannel)` extrahiert — reine Verschiebung). `source` löst die
/// Quelle je Kanal auf: eine Quellen-Detailansicht (eine Quelle) liefert immer dieselbe, Home/
/// Grids/Live (mehrere sichtbare Quellen) schlagen über die `sourceID` des Kanals nach.
private struct ChannelPlayerPresenter: ViewModifier {
    @Binding var selectedChannel: CachedChannel?
    let source: (CachedChannel) -> Source?
    /// B-533④ Task 2: optionaler Overlay-Kontext-Builder (Poster/Kategorie/Kurzbeschreibung) —
    /// Default `nil` hält alle bestehenden Aufrufer unverändert kompilierend.
    let context: ((CachedChannel) -> PlayerOverlayContext?)?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $selectedChannel) { channel in
            if let source = source(channel) {
                PlayerScreen(
                    item: PlayableItem(channelSnapshot: CachedChannelSnapshot(copying: channel), title: channel.name),
                    source: SourceSnapshot(copying: source),
                    context: resolvedOverlayContext(for: channel, supplied: context?(channel))
                )
            } else {
                missingSourcePlayerNotice { selectedChannel = nil }
            }
        }
    }
}

/// Snapshot-Fassung von `ChannelPlayerPresenter` (B-410 Teil 2, `ChannelGroupScreen`): identisches
/// Verhalten, nur gegen `CachedChannelSnapshot` statt `@Model` gebunden — gedeckelte, paginierte
/// Kanal-Fenster halten nie ein `CachedChannel`-`@Model` im View-State (siehe Design-Doc-Entscheid).
private struct SnapshotChannelPlayerPresenter: ViewModifier {
    @Binding var selectedChannel: CachedChannelSnapshot?
    let source: (CachedChannelSnapshot) -> Source?
    /// B-533④ Task 2: optionaler Overlay-Kontext-Builder (Poster/Kategorie/Kurzbeschreibung) —
    /// Default `nil` hält alle bestehenden Aufrufer unverändert kompilierend; Raster und
    /// Favoriten nutzen diese Überladung ohne Overlay-Kontext.
    let context: ((CachedChannelSnapshot) -> PlayerOverlayContext?)?

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $selectedChannel) { channel in
            if let source = source(channel) {
                PlayerScreen(
                    item: PlayableItem(channelSnapshot: channel, title: channel.name),
                    source: SourceSnapshot(copying: source),
                    context: resolvedOverlayContext(for: channel, supplied: context?(channel))
                )
            } else {
                missingSourcePlayerNotice { selectedChannel = nil }
            }
        }
    }
}

/// Quelle-nicht-gefunden-Fallback für das Direct-Play-`fullScreenCover` (gemeinsam für die
/// `@Model`- und Snapshot-Fassung von `ChannelPlayerPresenter`): NIE ein leeres schwarzes Vollbild
/// ohne Ausweg präsentieren — `fullScreenCover` kennt kein Swipe-to-Dismiss.
@ViewBuilder
func missingSourcePlayerNotice(dismiss: @escaping () -> Void) -> some View {
    ZStack {
        Color.black.ignoresSafeArea()
        VStack(spacing: Spacing.s16) {
            Text("Die Quelle dieses Kanals ist nicht mehr verfügbar.")
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.s32)
            Button(action: dismiss) {
                Text("Schließen")
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

extension View {
    /// Registriert den Direct-Play-`fullScreenCover` für `selectedChannel` — Aufrufer setzen den
    /// Binding aus `routedChannelRow`s Direct-Play-Zweig, `source` löst die Quelle je Kanal auf.
    func channelPlayerPresenter(
        selectedChannel: Binding<CachedChannel?>,
        source: @escaping (CachedChannel) -> Source?,
        context: ((CachedChannel) -> PlayerOverlayContext?)? = nil
    ) -> some View {
        modifier(ChannelPlayerPresenter(selectedChannel: selectedChannel, source: source, context: context))
    }

    /// Snapshot-Fassung (siehe `SnapshotChannelPlayerPresenter`) — Raster und Favoriten nutzen
    /// diese Überladung; die Sendergruppe trägt die Tap-Position über `ChannelPlaybackSelection`.
    func channelPlayerPresenter(
        selectedChannel: Binding<CachedChannelSnapshot?>,
        source: @escaping (CachedChannelSnapshot) -> Source?,
        context: ((CachedChannelSnapshot) -> PlayerOverlayContext?)? = nil
    ) -> some View {
        modifier(SnapshotChannelPlayerPresenter(selectedChannel: selectedChannel, source: source, context: context))
    }

    /// Sendergruppe: Direct-Play mit der Tap-Position als Teil des Präsentationswerts (B-741).
    func channelPlayerPresenter(
        selection: Binding<ChannelPlaybackSelection?>,
        source: @escaping (CachedChannelSnapshot) -> Source?,
        context: ((ChannelPlaybackSelection) -> PlayerOverlayContext?)? = nil
    ) -> some View {
        modifier(ChannelPlaybackSelectionPresenter(selection: selection, source: source, context: context))
    }
}

// MARK: - Karten-Kontext (Task 5/6: Home-Rails, Grids)

/// Design-System-Karten (`ContentPosterCard`/`ContentRailStrip`) sind selbst schon ein `Button` —
/// sie lassen sich NICHT gefahrlos in einen `NavigationLink` verschachteln (verschachtelte
/// interaktive Controls sind außerhalb von `List` unzuverlässig: der innere Button verschluckt
/// den Tap, der NavigationLink feuert nie). Deshalb hier state-getriebene Navigation statt
/// `routedChannelRow`s `NavigationLink`-Verschachtelung: `routedCardSelection` wertet die Route
/// aus und setzt eines von drei Bindings; `seriesDestination`/`movieDestination`/
/// `channelPlayerPresenter` präsentieren daraus.
/// B-432: Serien-/Film-Ziele sind WERT-Ziele (`ChannelDetailTarget`) — der Quellen-Snapshot
/// entsteht HIER im Event-Handler, nie in der Destination-Closure. Eine Destination, die
/// `@Query`/`@Model` liest, treibt eine endlose Invalidierungs-Schleife (Body-Eval →
/// Source-Zugriff → SwiftData-Invalidierung → `@self changed` → Body-Eval; empirisch via
/// `_printChanges`: 50k Evals, 100 % CPU, UI eingefroren — PR-#54-Fund, dort zuerst in den
/// Grid-Screens gefixt, hier klassenweise für Home/Suche/Favoriten ausgebaut).
@MainActor
func routedCardSelection(
    channel: CachedChannel,
    source: Source?,
    seriesTarget: Binding<ChannelDetailTarget?>,
    movieTarget: Binding<ChannelDetailTarget?>,
    selectedChannel: Binding<CachedChannel?>
) {
    switch ChannelRouting.route(for: channel, source: source) {
    case .seriesDetail:
        seriesTarget.wrappedValue = ChannelDetailTarget(
            channel: CachedChannelSnapshot(copying: channel),
            source: source.map { SourceSnapshot(copying: $0) }
        )
    case .movieDetail:
        movieTarget.wrappedValue = ChannelDetailTarget(
            channel: CachedChannelSnapshot(copying: channel),
            source: source.map { SourceSnapshot(copying: $0) }
        )
    case .directPlay:
        selectedChannel.wrappedValue = channel
    }
}

/// Snapshot-Fassung von `routedCardSelection` (B-410 Teil 2 —
/// `CatalogGroupGridScreen`): identische Verzweigung, nur gegen `CachedChannelSnapshot` statt
/// `@Model` gebunden — dasselbe Snapshot-first-Prinzip wie `routedChannelRow`/
/// `channelPlayerPresenter` oben, für die paginierten Poster-Grids der Filme-/Serien-Tabs.
@MainActor
func routedCardSelection(
    snapshot: CachedChannelSnapshot,
    source: Source?,
    seriesTarget: Binding<ChannelDetailTarget?>,
    movieTarget: Binding<ChannelDetailTarget?>,
    selectedChannel: Binding<CachedChannelSnapshot?>
) {
    switch ChannelRouting.route(for: snapshot, source: source) {
    case .seriesDetail:
        seriesTarget.wrappedValue = ChannelDetailTarget(
            channel: snapshot, source: source.map { SourceSnapshot(copying: $0) }
        )
    case .movieDetail:
        movieTarget.wrappedValue = ChannelDetailTarget(
            channel: snapshot, source: source.map { SourceSnapshot(copying: $0) }
        )
    case .directPlay:
        selectedChannel.wrappedValue = snapshot
    }
}

/// Push-Kontext-Fallback (analog zum schwarzen `fullScreenCover`-Hinweis, aber ohne dessen
/// Vollbild-Optik — hier reicht ein normaler Bildschirminhalt, da `NavigationStack` selbst schon
/// einen Zurück-Weg bietet). In der Praxis unerreichbar: die Quelle stammt aus derselben
/// sichtbaren Liste, aus der die Karte gebaut wurde — auch `HomeScreen` M3U-Destination.
var missingSourceNotice: some View {
    ContentUnavailableView {
        Label("Quelle nicht gefunden", systemImage: "questionmark.folder")
    } description: {
        Text("Die Quelle dieses Titels ist nicht mehr verfügbar.")
    }
}

/// Wert-Ziel für Serien-/Film-Pushes (B-432, zuvor lokal in `CatalogGroupGridScreen`):
/// Kanal-Snapshot + Quellen-Snapshot zusammen, damit die `navigationDestination`-Closure ohne
/// Query-/Model-Zugriff auskommt — siehe Schleifen-Doku an `routedCardSelection`.
struct ChannelDetailTarget: Identifiable, Hashable {
    let channel: CachedChannelSnapshot
    let source: SourceSnapshot?
    /// Weiterschauen-Rail (B-495): Detailseite öffnet auf dieser Episode mit Fortsetzen-CTA.
    let preferredEpisodeStreamID: String?

    init(
        channel: CachedChannelSnapshot,
        source: SourceSnapshot?,
        preferredEpisodeStreamID: String? = nil
    ) {
        self.channel = channel
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
    }

    var id: String { channel.id }
}

/// M3U-Serien-Detail aus Weiterschauen (B-495).
struct M3USeriesDetailTarget: Identifiable, Hashable {
    let series: CachedSeriesSnapshot
    let source: SourceSnapshot?
    let preferredEpisodeStreamID: String?

    init(
        series: CachedSeriesSnapshot,
        source: SourceSnapshot?,
        preferredEpisodeStreamID: String? = nil
    ) {
        self.series = series
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
    }

    var id: String { series.id }
}

extension View {
    /// Serien-Detail-Push aus einem Wert-Ziel — reine Wert-Reads in der Destination (B-432).
    func seriesDetailDestination(target: Binding<ChannelDetailTarget?>) -> some View {
        navigationDestination(item: target) { target in
            if let sourceSnapshot = target.source {
                SeriesDetailEntry(
                    snapshot: target.channel, source: sourceSnapshot, preferredEpisodeStreamID: target.preferredEpisodeStreamID
                )
            } else {
                missingSourceNotice
            }
        }
    }

    /// Film-Detail-Push aus einem Wert-Ziel — reine Wert-Reads in der Destination (B-432).
    func movieDetailDestination(target: Binding<ChannelDetailTarget?>) -> some View {
        navigationDestination(item: target) { target in
            if let sourceSnapshot = target.source {
                MovieDetailEntry(snapshot: target.channel, source: sourceSnapshot)
            } else {
                missingSourceNotice
            }
        }
    }
}
