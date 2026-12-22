import SwiftUI
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **Die Naht der Fortschrittslesung einer Filmseite** (B-908 P4d-1, B-937; Muster `SeriesDetailLoading`). Vorgabe: der
/// heutige Abruf. Die gehosteten Tests tauschen ihn, um Antworten anzuhalten, zu vertauschen oder Fehler zu liefern.
struct MovieDetailLoading: Sendable {
    /// Der Fortschrittsstand eines Films (Speicher, Stream, Quelle, Art); ein Lesefehler ergibt „kein Stand“.
    typealias ReadProgress = @Sendable (ModelContainer, String, UUID, ChannelKind) async -> WatchProgressSnapshot?

    var readProgress: ReadProgress = { container, streamID, sourceID, kind in
        let repository = WatchProgressRepository.make(modelContainer: container)
        return try? await repository.progress(streamID: streamID, sourceID: sourceID, kind: kind)
    }
    /// Prüfnaht (nur Tests) für eine Seite **ohne** Fassungswahl; mit ihr gilt die Naht von `DetailVersionSwitch`. In der App `nil`.
    var probe: DetailVersionProbe?

    static let live = MovieDetailLoading()
}

/// **Die Hülle der Filmseite** (B-908 P4a-2, Plan §24.3): Sie steht an den Aufrufstellen statt `MovieDetailScreen`
/// und friert die Betriebsart der Fassungswahl beim Erzeugen ein (D3: Der Nutzerschalter wirkt beim nächsten Öffnen; nur der
/// Stern folgt ihm sofort, P7-4).
///
/// - **Betriebsart aus** (Lese-Tor zu, Nutzerschalter aus): **derselbe** `MovieDetailScreen`-Aufruf mit
///   denselben Argumenten wie in der Basis — ohne `.id`, ohne zusätzlichen Modifier, ohne Task (B6).
/// - **Betriebsart an:** `MovieDetailVersionedEntry` mit `.id` auf der Einstiegsidentität. Der Besuch (Wahl,
///   Besuchsnummer) lebt in dieser inneren Ansicht; wird die Hülle für einen **anderen Einstieg** wiederverwendet,
///   entsteht eine neue Ansicht mit neuem Besuch, und jeder Rückruf der alten schreibt in einen verworfenen Zustand
///   (Ein Tipp wirkt nur unter der Identität, unter der er entstand).
struct MovieDetailEntry: View {
    let snapshot: CachedChannelSnapshot
    let source: SourceSnapshot
    var readDeck: DetailVersionSwitch.DeckRead = DetailVersionReading.liveDeck
    var readStand: DetailVersionSwitch.StandRead = DetailVersionReading.liveStand
    var loading: MovieDetailLoading = .live
    /// Zugangsfabrik der TMDB-Abrufe (Vorgabe wie in der Basis); eine Naht für den Prüfstand und die Tests.
    var makeTMDBAccess: @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess
    /// Prüfnaht (nur Tests), in der App `nil`.
    var probe: DetailVersionProbe?

    /// Die eingefrorene Betriebsart (Vorlage des Besuchs); nie verändert.
    @State private var mode: DetailVersionVisit
    /// B-908 P5b-3b (D2): wem der Einstieg gerade gehört; die innere Hülle fragt es vor jeder neuen Stern-Runde.
    @State private var ownership = DetailEntryOwnership()

    init(
        snapshot: CachedChannelSnapshot, source: SourceSnapshot,
        readDeck: @escaping DetailVersionSwitch.DeckRead = DetailVersionReading.liveDeck,
        readStand: @escaping DetailVersionSwitch.StandRead = DetailVersionReading.liveStand,
        loading: MovieDetailLoading = .live, makeTMDBAccess: @escaping @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess,
        visit: DetailVersionVisit? = nil, probe: DetailVersionProbe? = nil
    ) {
        self.snapshot = snapshot
        self.source = source
        self.readDeck = readDeck
        self.readStand = readStand
        self.loading = loading
        self.makeTMDBAccess = makeTMDBAccess
        self.probe = probe
        _mode = State(initialValue: visit ?? DetailVersionVisit(
            kind: snapshot.kind, gateOpen: TitleGroupingReadGate.isOpen, userEnabled: TitleGroupingUserSetting.isEnabled()
        ))
    }

    var body: some View {
        if mode.isOperating {
            let entryGeneration = ownership.claim(snapshot.id)
            MovieDetailVersionedEntry(
                snapshot: snapshot, source: source, readDeck: readDeck, readStand: readStand, loading: loading, makeTMDBAccess: makeTMDBAccess,
                mode: mode, probe: probe, ownership: ownership, entryGeneration: entryGeneration
            )
                .id(snapshot.id)
        } else {
            MovieDetailScreen(
                item: PlayableItem(channelSnapshot: snapshot, title: snapshot.name),
                fallbackLogoURL: snapshot.logoURL,
                source: source,
                listTMDBID: snapshot.providerTMDBID,
                makeTMDBAccess: makeTMDBAccess,
                loading: loading
            )
        }
    }
}

/// Die Filmseite mit arbeitender Fassungswahl: Der Besuch ist an den Einstieg gebunden; die Wahl ersetzt die Seite
/// durch die Basisseite der gewählten Fassung (`.id(Quelle, Art, Stream)`). Player, Film-Info und Dialoge leben im
/// `MovieDetailScreen` und damit unterhalb dieser Identität.
struct MovieDetailVersionedEntry: View {
    let snapshot: CachedChannelSnapshot
    let source: SourceSnapshot
    let readDeck: DetailVersionSwitch.DeckRead
    let readStand: DetailVersionSwitch.StandRead
    let loading: MovieDetailLoading
    let makeTMDBAccess: @Sendable () -> TMDBAccess?
    let probe: DetailVersionProbe?
    let ownership: DetailEntryOwnership
    /// Die Generation des Einstiegs, unter der diese innere Hülle gebaut wurde (§29.24 D2).
    let entryGeneration: UInt64
    @State private var visit: DetailVersionVisit
    /// B-908 P4e-1: der Merk-Anspruch des laufenden Starts; die Hülle hält ihn einmal (nicht Seite, nicht Player).
    @State private var memo = PlaybackMemoBox()
    /// B-908 P4e-2: reicht den Autostart-Auftrag synchron von der alten Seite an `switchTo` (S2 bleibt unverändert).
    @State private var handoff = DetailAutostartHandoff()
    /// B-908 P5b-2b: die Runden der Stern-Geste (eine Zelle je Hülle); ein Fassungswechsel zieht sie synchron zurück.
    @State private var favoriteRounds = TitleFavoriteRounds()
    /// B-908 P7-4 (E37 c): Der Nutzerschalter wird **nur beobachtet, damit der Stern ihm folgt**. Ein Wechsel zeichnet die Hülle neu
    /// (die Stern-Auswahl liest ihn frisch) und zieht die laufende Stern-Runde im selben synchronen Zug zurück. Betriebsart, Besuch,
    /// Besitz, Fassungsknopf und Merken bleiben unberührt (D3).
    @AppStorage(TitleGroupingUserSetting.key) private var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue

    init(
        snapshot: CachedChannelSnapshot, source: SourceSnapshot, readDeck: @escaping DetailVersionSwitch.DeckRead,
        readStand: @escaping DetailVersionSwitch.StandRead, loading: MovieDetailLoading,
        makeTMDBAccess: @escaping @Sendable () -> TMDBAccess?, mode: DetailVersionVisit, probe: DetailVersionProbe?,
        ownership: DetailEntryOwnership, entryGeneration: UInt64
    ) {
        self.ownership = ownership
        self.entryGeneration = entryGeneration
        self.snapshot = snapshot
        self.source = source
        self.readDeck = readDeck
        self.readStand = readStand
        self.loading = loading
        self.makeTMDBAccess = makeTMDBAccess
        self.probe = probe
        _visit = State(initialValue: mode.bound(to: snapshot))
    }

    var body: some View {
        let shown = visit.shown(for: snapshot)
        MovieDetailScreen(
            item: PlayableItem(channelSnapshot: shown, title: shown.name),
            fallbackLogoURL: shown.logoURL,
            source: source,
            listTMDBID: shown.providerTMDBID,
            makeTMDBAccess: makeTMDBAccess,
            versionSwitch: DetailVersionSwitch(
                entry: snapshot, visit: visit.number, readDeck: readDeck, readStand: readStand,
                switchTo: { row, number in
                    defer { handoff.next = nil }
                    // §29.24 D2 (Klasse „ersetzte Hülle“): Eine Wahl der ersetzten Einstiegs-Hülle wechselt nichts und zieht die
                    // Runde eines nach E2 weiter gültigen Tipps nicht zurück; `false` lässt auch das Merken aus.
                    guard ownership.holds(entryGeneration) else { return false }
                    let switched = visit.switchTo(row, entry: snapshot, visit: number, autostart: handoff.next)
                    if switched { favoriteRounds.retire() } // B3: noch im selben synchronen Zug
                    return switched
                },
                remember: { container, scope, anchor, at, gate in
                    guard ownership.holds(entryGeneration) else { return } // ersetzte Hülle schreibt nichts mehr
                    (probe?.remember ?? VersionRemembering.live)(container, scope, anchor, at, gate)
                },
                memo: memo, handoff: handoff,
                autostart: visit.autostart(visit: visit.number),
                takeAutostart: { [number = visit.number] in visit.takeAutostart(visit: number) },
                pinAutostart: { [number = visit.number] run in visit.pinAutostart(run: run, visit: number) },
                isCurrentVisit: { [number = visit.number] in visit.number == number },
                entryLives: { [ownership, entryGeneration] in ownership.holds(entryGeneration) },
                titleStarGate: { probe?.titleStarGate?() ?? TitleGroupingReleaseGate.snapshot.isOpen }, favoriteRounds: favoriteRounds, probe: probe
            ),
            loading: loading
        )
        .id(shown.id)
        // B-908 P7-4 (E37 c): nur der Stern folgt dem Schalter; die Runde der alten Auswahl endet im selben Zug.
        .onChange(of: observedGroupingSwitch) { favoriteRounds.retire() }
    }
}
