import SwiftUI
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **Was die Hülle der Serienseite mitgibt, wenn die Fassungswahl arbeitet** (B-908 P4c-1, Plan §26.3). Ohne diesen
/// Wert (`nil`) ist die Seite wörtlich die Basisseite: kein Leser, kein Knopf, kein neuer Zustand in der Anzeige.
/// Muster `DetailVersionSwitch` der Filmseite; der Wechsel trägt zusätzlich die Übernahme (nur Zahlen).
struct SeriesVersionSwitch {
    /// Der Einstieg des Besuchs: Er steht im Menü zuerst, auch wenn die Seite eine andere Fassung zeigt.
    let entry: CachedChannelSnapshot
    /// Die Besuchsnummer, unter der diese Seite gebaut wurde.
    let visit: Int
    /// Die **empfangene** Übernahme dieser Seite: ein `let` der Seite, nie von ihr verändert. Sie gilt als Startstaffel
    /// und Knopfziel des ersten Ladelaufs (und beim Neuladen erneut).
    let carry: SeriesVersionCarry?
    var readDeck: DetailVersionSwitch.DeckRead = DetailVersionReading.liveDeck
    /// Der Wechsel (Schreibstelle S2): Fassung des gerade gezeigten Decks, Besuchsnummer des Tipps und die an der
    /// sichtbaren Seite erfasste Übernahme.
    /// Liefert, ob der Wechsel angenommen wurde.
    let switchTo: (CachedChannelSnapshot, Int, SeriesVersionCarry?) -> Bool
    /// Merken bei Wahl (S-M1): Vorgabe ist der echte Schreiber in einem eigenen Task.
    var remember: VersionRemember = VersionRemembering.live
    var memo = PlaybackMemoBox()
    /// Ob dieser Besuch noch der jetzige der Hülle ist: Die Antwort eines ersetzten Besuchs öffnet keinen Player
    /// und stößt keinen Download an (S4, D2-Serie).
    var isCurrentVisit: () -> Bool = { true }
    /// Ob der Einstieg dieser Hülle noch der jetzige der äußeren Hülle ist (B-908 P5b-3b, D2): Eine Stern-Aktion einer
    /// durch einen anderen Einstieg ersetzten Hülle eröffnet keine Runde. Ohne Hülle (Vorgabe) gilt jeder Einstieg.
    var entryLives: () -> Bool = { true }
    /// Der Leser der entfernten Anker für den Titel-Stern (B-908 P6-7b-1).
    var readGone: TitleFavoriteGoneReader = DetailVersionReading.liveGone
    /// **Auswahl-Naht des Titel-Sterns (B-908 P5b-3b, D9):** Ob der Schreib-Öffner offen ist, live gelesen; Vorgabe die
    /// echte Lesung. Sie steuert nur die Auswahl; Repository und Trichter prüfen weiter das echte Gate.
    var titleStarGate: () -> Bool = { TitleGroupingReleaseGate.snapshot.isOpen }
    /// Die Runden der Stern-Geste dieser Hülle: Ein Fassungswechsel zieht sie zurück (`switchTo` der Hülle).
    var favoriteRounds = TitleFavoriteRounds()
    /// Der Folgenstand-Leser (B-908 P5d-4): im Betrieb der echte, auf einem Hintergrund-Kontext; die Hülle prüft vor dem Aufruf
    /// den Einstieg (`ownership.holds`). Nicht `@Sendable`: Er entsteht auf dem Hauptakteur und liest dort die Prüfnaht.
    typealias StandRead = (ModelContainer, TitleEntryRef, String?, [String], ContentLockSnapshot, Bool) async throws -> TitleEpisodeStandReading
    var readEpisodeStand: StandRead = EpisodeStandReaders.live
    /// Die Ausblendungen der Quelle (Art Serie), **live** aus der Hülle gelesen (N3): nie aus einem Wert der Seitenstruktur.
    var hiddenGroupsNow: () -> Set<HiddenGroupKey> = { [] }
    /// Frischt die Ausblendungen **synchron** auf: läuft an den Wirkstellen unmittelbar vor dem Vergleich, nie beim Zeichnen.
    var refreshHiddenGroups: () -> Bool = { true }
    /// Die Revision der Ausblendungen, live.
    var hiddenRevisionNow: () -> Int = { 0 }
    /// Die Übergabe eines fremden Ziels samt seiner **ursprünglichen Erfassung**: Die Seite legt sie vor `switchTo` ab, die
    /// Hülle bindet sie an den neuen Besuch, die Zielseite bekommt sie als `receivedPin`.
    var pinHandoff = PinHandoff()
    /// Die empfangene Erfassung dieses Besuchs (`nil`: kein Ziel aus einem Titelstand).
    var receivedPin: PinCapture?
    /// Prüfnaht (nur Tests); in der App `nil`.
    var probe: SeriesVersionProbe?
}

/// **Die Naht der Ladeabrufe einer Xtream-Serienseite** (B-908 P4c-1, Plan §26.3). Vorgabe: die heutigen Abrufe. Die
/// gehosteten Tests tauschen sie, um Antworten anzuhalten, zu vertauschen oder Fehler zu liefern.
struct SeriesDetailLoading: Sendable {
    /// Die Folgenliste einer Serie: Anbieter, bei Verbindungsfehlern der 30-Tage-Speicher.
    typealias LoadSeries = @Sendable (String, SourceSnapshot, ModelContainer) async throws -> SeriesInfoLoadResult
    /// Die Fortschrittsstände der Folgen (Kennungen, Quelle); ein Lesefehler ergibt einen leeren Stand.
    typealias ReadProgress = @Sendable (ModelContainer, [String], UUID) async -> [String: WatchProgressSnapshot]

    var loadSeries: LoadSeries = { seriesID, source, container in
        try await CachedSeriesEpisodeLoader(
            base: SeriesDetailScreen.sharedLoader, cache: .make(modelContainer: container)
        ).loadSeriesInfo(seriesID: seriesID, source: source)
    }
    var readProgress: ReadProgress = { container, streamIDs, sourceID in
        let repository = WatchProgressRepository.make(modelContainer: container)
        return (try? await repository.progressSnapshots(streamIDs: streamIDs, sourceID: sourceID, kind: .series)) ?? [:]
    }

    static let live = SeriesDetailLoading()
}

/// **Die Hülle der Xtream-Serienseite** (B-908 P4c-1, Plan §26.3): Sie steht an den Aufrufstellen statt
/// `SeriesDetailScreen` und friert die Betriebsart der Fassungswahl beim Erzeugen ein (D3; nur der Stern folgt dem Schalter sofort, P7-4).
///
/// - **Betriebsart aus** (Lese-Tor zu, Nutzerschalter aus, Nicht-Xtream-Quelle): **derselbe**
///   `SeriesDetailScreen`-Aufruf mit denselben Argumenten wie in der Basis — ohne `.id`, ohne Modifier, ohne Task (B6).
/// - **Betriebsart an:** `SeriesDetailVersionedEntry` mit `.id` auf der Einstiegsidentität. Der Besuch lebt in dieser
///   inneren Ansicht; wird die Hülle für einen anderen Einstieg wiederverwendet, entsteht ein neuer Besuch.
struct SeriesDetailEntry: View {
    let snapshot: CachedChannelSnapshot
    let source: SourceSnapshot
    /// Weiterschauen (B-495): gilt nur, solange der Besuch nicht gewechselt hat.
    var preferredEpisodeStreamID: String?
    var readDeck: DetailVersionSwitch.DeckRead = DetailVersionReading.liveDeck
    var makeTMDBAccess: @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess
    var loading: SeriesDetailLoading = .live
    /// Prüfnaht (nur Tests), in der App `nil`.
    var probe: SeriesVersionProbe?

    /// Die eingefrorene Betriebsart (Vorlage des Besuchs); nie verändert.
    @State private var mode: DetailVersionVisit
    /// B-908 P5b-3b (D2): wem der Einstieg gerade gehört; die innere Hülle fragt es vor jeder neuen Stern-Runde.
    @State private var ownership = DetailEntryOwnership()

    init(
        snapshot: CachedChannelSnapshot, source: SourceSnapshot, preferredEpisodeStreamID: String? = nil,
        readDeck: @escaping DetailVersionSwitch.DeckRead = DetailVersionReading.liveDeck,
        makeTMDBAccess: @escaping @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess,
        loading: SeriesDetailLoading = .live, visit: DetailVersionVisit? = nil, probe: SeriesVersionProbe? = nil
    ) {
        self.snapshot = snapshot
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
        self.readDeck = readDeck
        self.makeTMDBAccess = makeTMDBAccess
        self.loading = loading
        self.probe = probe
        _mode = State(initialValue: visit ?? DetailVersionVisit.series(
            gateOpen: TitleGroupingReadGate.isOpen, userEnabled: TitleGroupingUserSetting.isEnabled(),
            isXtream: source.kind == .xtream && snapshot.kind == .series
        ))
    }

    var body: some View {
        if mode.isOperating {
            let entryGeneration = ownership.claim(snapshot.id)
            SeriesDetailVersionedEntry(
                snapshot: snapshot, source: source, preferredEpisodeStreamID: preferredEpisodeStreamID, readDeck: readDeck,
                makeTMDBAccess: makeTMDBAccess, loading: loading, mode: mode, probe: probe, ownership: ownership, entryGeneration: entryGeneration
            )
            .id(snapshot.id)
        } else {
            SeriesDetailScreen(
                seriesStreamID: snapshot.streamID,
                seriesTitle: snapshot.name,
                seriesLogoURL: snapshot.logoURL,
                source: source,
                preferredEpisodeStreamID: preferredEpisodeStreamID,
                listTMDBID: snapshot.providerTMDBID,
                groupTitle: snapshot.groupTitle,
                makeTMDBAccess: makeTMDBAccess,
                loading: loading,
                titleKey: snapshot.titleKey
            )
        }
    }
}

/// Die Serienseite mit arbeitender Fassungswahl: Der Besuch ist an den Einstieg gebunden; die Wahl ersetzt die Seite
/// durch die Basisseite der gewählten Fassung (`.id(Quelle, Art, Stream)`). Player, Dialoge, Stern und
/// Download-Abfrage leben im `SeriesDetailScreen` und damit unterhalb dieser Identität.
struct SeriesDetailVersionedEntry: View {
    let snapshot: CachedChannelSnapshot
    let source: SourceSnapshot
    let preferredEpisodeStreamID: String?
    let readDeck: DetailVersionSwitch.DeckRead
    let makeTMDBAccess: @Sendable () -> TMDBAccess?
    let loading: SeriesDetailLoading
    let probe: SeriesVersionProbe?
    let ownership: DetailEntryOwnership
    /// Die Generation des Einstiegs, unter der diese innere Hülle gebaut wurde (§29.24 D2).
    let entryGeneration: UInt64
    @State private var visit: DetailVersionVisit
    /// B-908 P4e-1: der Merk-Anspruch des laufenden Starts; die Hülle hält ihn einmal (nicht Seite, nicht Player).
    @State private var memo = PlaybackMemoBox()
    /// B-908 P5b-3b: die Runden der Stern-Geste (eine Zelle je Hülle); ein Fassungswechsel zieht sie synchron zurück.
    @State private var favoriteRounds = TitleFavoriteRounds()
    /// B-908 P5d-4: die Ausblendungen der Quelle, live gehalten; ihr Besitzer steht nur bei offenem Lese-Tor (N4).
    @State private var hiddenGroups = M3UHiddenGroupsCell()
    @State private var pinHandoff = PinHandoff()
    /// B-908 P7-4 (E37 c): Der Nutzerschalter wird **nur beobachtet, damit der Stern ihm folgt**. Ein Wechsel zeichnet die Hülle neu
    /// (die Stern-Auswahl liest ihn frisch) und zieht die laufende Stern-Runde im selben synchronen Zug zurück. Betriebsart, Besuch,
    /// Besitz, Fassungsknopf und Merken bleiben unberührt (D3).
    @AppStorage(TitleGroupingUserSetting.key) private var observedGroupingSwitch = TitleGroupingUserSetting.defaultValue
    @Environment(\.modelContext) private var modelContext
    #if DEBUG
    /// Beobachtet den Debug-Öffner des Lese-Tors, damit ein Schließen bei offener Seite den Besitzer der Abfrage entfernt.
    @AppStorage(TitleGroupingReadGate.debugKey) private var observedDebugGate: Bool?
    #endif

    init(
        snapshot: CachedChannelSnapshot, source: SourceSnapshot, preferredEpisodeStreamID: String?,
        readDeck: @escaping DetailVersionSwitch.DeckRead, makeTMDBAccess: @escaping @Sendable () -> TMDBAccess?,
        loading: SeriesDetailLoading, mode: DetailVersionVisit, probe: SeriesVersionProbe?, ownership: DetailEntryOwnership, entryGeneration: UInt64
    ) {
        self.ownership = ownership
        self.entryGeneration = entryGeneration
        self.snapshot = snapshot
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
        self.readDeck = readDeck
        self.makeTMDBAccess = makeTMDBAccess
        self.loading = loading
        self.probe = probe
        _visit = State(initialValue: mode.bound(to: snapshot))
    }

    var body: some View {
        let shown = visit.shown(for: snapshot)
        SeriesDetailScreen(
            seriesStreamID: shown.streamID,
            seriesTitle: shown.name,
            seriesLogoURL: shown.logoURL,
            source: source,
            // Die bevorzugte Folge gilt nur vor dem ersten Wechsel; danach gilt die Übernahme (VS5, A8).
            preferredEpisodeStreamID: visit.hasSwitched(for: snapshot) ? nil : preferredEpisodeStreamID,
            listTMDBID: shown.providerTMDBID,
            groupTitle: shown.groupTitle,
            makeTMDBAccess: makeTMDBAccess,
            loading: loading,
            versionSwitch: SeriesVersionSwitch(
                entry: snapshot, visit: visit.number, carry: visit.carry(for: snapshot), readDeck: readDeck,
                switchTo: { row, number, carry in
                    // §29.24 D2 (Klasse „ersetzte Hülle“): Eine Wahl der ersetzten Einstiegs-Hülle wechselt nichts und zieht die
                    // Runde eines nach E2 weiter gültigen Tipps nicht zurück; `false` lässt auch das Merken aus.
                    guard ownership.holds(entryGeneration) else { return false }
                    let capture = pinHandoff.takeNext()
                    let switched = visit.switchTo(row, entry: snapshot, visit: number, carry: carry)
                    if switched {
                        favoriteRounds.retire() // noch im selben synchronen Zug
                        pinHandoff.carry(capture, toVisit: visit.number)
                    }
                    return switched
                },
                remember: { container, scope, anchor, at, gate in
                    guard ownership.holds(entryGeneration) else { return } // ersetzte Hülle schreibt nichts mehr
                    (probe?.remember ?? VersionRemembering.live)(container, scope, anchor, at, gate)
                },
                memo: memo,
                isCurrentVisit: { [number = visit.number] in visit.number == number },
                entryLives: { [ownership, entryGeneration] in ownership.holds(entryGeneration) },
                titleStarGate: { probe?.favorite.titleStarGate?() ?? TitleGroupingReleaseGate.snapshot.isOpen },
                favoriteRounds: favoriteRounds,
                readEpisodeStand: { [ownership, entryGeneration, probe] container, entry, key, ids, locks, enabled in
                    // Die ersetzte Hülle beginnt keinen Leseraufruf mehr (R4, ES-H10).
                    guard ownership.holds(entryGeneration) else { throw CancellationError() }
                    return try await (probe?.stand.reader ?? EpisodeStandReaders.live)(container, entry, key, ids, locks, enabled)
                },
                hiddenGroupsNow: { [hiddenGroups] in hiddenGroups.keys },
                refreshHiddenGroups: { [hiddenGroups, modelContext, sourceID = source.id] in
                    hiddenGroups.refresh(sourceID: sourceID, in: modelContext)
                },
                hiddenRevisionNow: { [hiddenGroups] in hiddenGroups.revision },
                pinHandoff: pinHandoff, receivedPin: pinHandoff.received(forVisit: visit.number),
                probe: probe
            ),
            titleKey: shown.titleKey
        )
        .id(shown.id)
        // B-908 P7-4 (E37 c): nur der Stern folgt dem Schalter; die Runde der alten Auswahl endet im selben Zug.
        .onChange(of: observedGroupingSwitch) { favoriteRounds.retire() }
        .onAppear { probe?.hiddenGroups = hiddenGroups }
        // Der Besitzer der Abfrage auf `HiddenGroup` steht nur bei offenem Tor und außerhalb der Seitenidentität (N4).
        .background {
            if hiddenGroupsOwnerStands {
                M3UHiddenGroupsOwner(sourceID: source.id, cell: hiddenGroups)
            }
        }
    }

    /// Das Lese-Tor von jetzt (in Debug-Builds mit Beobachtung des Öffners, damit ein Schließen sofort zeichnet).
    private var hiddenGroupsOwnerStands: Bool {
        #if DEBUG
        _ = observedDebugGate
        #endif
        return TitleGroupingReadGate.snapshot.isOpen
    }
}

/// **Prüfnaht der Serienseite** (nur gehostete Tests): Ein offenes Systemmenü hält die Wege seiner Entstehung; ein
/// Test kann sie nicht antippen. Die Seite meldet deshalb jede neue Darstellung samt Tipp-Weg, ihre sichtbaren
/// Tatsachen (`Page`) und — mit `recordsOnly` — jeden Start, den sie öffnen würde, statt einen Player zu präsentieren.
enum SeriesProbePhase: Equatable { case loading, loaded, error, offline }

@MainActor
final class SeriesVersionProbe {
    /// Tauscht den Schreiber „Fassung merken“ (B-908 P4e-1): Tests fangen den Aufruf ab, statt zu speichern.
    var remember: VersionRemember?
    /// Eine Darstellung der Fassungswahl samt Tipp-Weg (Muster `DetailVersionProbe.Frame`).
    struct Frame {
        let presentation: DetailVersionPresentation?
        let choose: (DetailVersionChoice) -> Void
    }

    /// Was die Seite gerade zeigt und worauf ihre Aktionen zielen.
    struct Page: Equatable {
        var seriesStreamID: String
        var groupTitle: String?
        var phase: SeriesProbePhase
        var selectedSeason: String?
        var visibleEpisodes: [String]
        var buttonEpisode: String?
        var buttonAction: SeriesEpisodeProgressResolver.Action?
        /// Steht der Fassungsknopf in der Werkzeugleiste (Darstellung vorhanden)? In jedem Zustand der Seite.
        var versionMenuShown: Bool
        /// Elternserie, die ein Abspielen, die Autoplay-Liste und der Download-Seed der ersten Folge tragen.
        var playParent: String?
        var autoplayParents: Set<String>
        var seedParent: String?
        var seedGroupTitle: String?
        var favoriteStreamID: String
        /// Zeigt die Seite gerade Fremdwertungen (MDBList)? Nur für die Prüfung der Rücklauf-Wächter.
        var externalRatingsShown: Bool
    }

    /// Ein Start, den die Seite angenommen hat (nur mit `recordsOnly`).
    struct Opened: Equatable {
        let streamID: String
        let parent: String?
        let policy: PlaybackResumePolicy
        let autoplayEpisodes: [String]
    }

    private(set) var frames: [Frame] = []
    /// B-908 P4e-2: die Prüfnaht der Fehleransicht-Wahl.
    let otherVersion = OtherVersionProbe()
    /// B-908 P5b-3b: die Prüfnaht des Titel-Sterns.
    let favorite = TitleFavoriteRecorder()
    /// B-908 P5d-4: die Prüfnaht des Folgenstands (Leser, Halter, Zähler, Bilder).
    let stand = EpisodeStandRecorder()
    /// Die Zelle der Ausblendungen der Hülle (gesetzt von der Hülle, nur Tests lesen sie).
    var hiddenGroups: M3UHiddenGroupsCell?
    private(set) var pages: [Page] = []
    private(set) var opened: [Opened] = []
    /// Die Wege der jüngsten Seite: Abspielen-Knopf, Wiederholen, Rückkehr aus dem Player (wie ein Rückruf, der später kommt).
    private(set) var playButton: (() -> Void)?
    private(set) var reload: (() -> Void)?
    private(set) var playerDismissed: (() -> Void)?
    /// Wie der Wechsel-Weg einer Darstellung, aber für den Einzelstart einer Folge (alter Dialog, HS20).
    private(set) var playEpisode: ((String, PlaybackResumePolicy) -> Void)?
    var recordsOnly = false
    /// Meldet den Wiedergabebeginn, wie es der Player täte (nur mit `recordsOnly`, B-908 P4e-1): Der Test ruft ihn auf.
    /// `nil` als Inhalt heißt: der Startinhalt.
    var began: ((PlayableItem?) -> Void)?

    /// Quittung (nur Tests): Der Task der Player-Rückkehr ist zu Ende — nach Übernahme oder Verwerfen.
    private(set) var returnTaskEnds = 0
    func ackReturnTask() { returnTaskEnds += 1 }

    /// Hält den eingeplanten Task der Player-Rückkehr an seinem Anfang an (nur Tests): So lässt sich der Fall erzwingen,
    /// dass er erst nach dem Beginn eines neuen Ladelaufs startet.
    var holdsReturnTask = false
    private var heldReturnTasks: [CheckedContinuation<Void, Never>] = []
    var heldReturnTaskCount: Int { heldReturnTasks.count }

    func gateReturnTask() async {
        guard holdsReturnTask else { return }
        await withCheckedContinuation { heldReturnTasks.append($0) }
    }

    func releaseReturnTasks() {
        holdsReturnTask = false
        let waiting = heldReturnTasks
        heldReturnTasks = []
        waiting.forEach { $0.resume() }
    }

    /// Die Download-Wege der jüngsten Seite (D2-Serie, HS21): ihre beiden Dialogzustände und die Aktionen, die einen
    /// Dialog vorbereiten — wie ein Tipp auf die Zeile oder das Staffelmenü.
    struct DownloadHooks {
        let prompt: DownloadPromptState
        let season: SeasonDownloadPromptState
        let startEpisode: (String) -> Void
        let retryEpisode: (String) -> Void
        let seasonStart: () -> Void
        let seasonRemove: () -> Void
    }

    private(set) var downloads: DownloadHooks?

    func observe(downloads: DownloadHooks) { self.downloads = downloads }

    /// Der Setter der Staffelbindung der jüngsten Seite — wie ein Tipp des Nutzers auf die Staffelleiste (B-908 P5d-4).
    private(set) var selectSeason: ((String?) -> Void)?
    func observe(seasonSetter: @escaping (String?) -> Void) { selectSeason = seasonSetter }

    func observe(_ presentation: DetailVersionPresentation?, choose: @escaping (DetailVersionChoice) -> Void) {
        if let last = frames.last, last.presentation == presentation { return }
        frames.append(Frame(presentation: presentation, choose: choose))
    }

    func observe(
        page: Page, playButton: @escaping () -> Void, reload: @escaping () -> Void,
        playerDismissed: @escaping () -> Void, playEpisode: @escaping (String, PlaybackResumePolicy) -> Void
    ) {
        self.playButton = playButton
        self.reload = reload
        self.playerDismissed = playerDismissed
        self.playEpisode = playEpisode
        if pages.last != page { pages.append(page) }
    }

    func noteOpened(_ start: Opened) { opened.append(start) }

    /// Wie viele Ladeläufe der Folgenliste begonnen haben (nur Tests): Ein Neuladen zählt einen zusätzlichen Lauf, auch wenn der
    /// Serienstand der Sitzung den Abruf beim Anbieter erübrigt.
    private(set) var loadRuns = 0
    func noteLoadRun() { loadRuns += 1 }
}
