import SwiftUI
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **Was die Hülle der M3U-Serienseite mitgibt, wenn die Fassungswahl arbeitet** (B-908 P4c-2, Plan §26.3). Ohne
/// diesen Wert (`nil`) ist die Seite wörtlich die Basisseite: kein Leser, kein Knopf, kein neuer Zustand in der
/// Anzeige. Muster `SeriesVersionSwitch`; die Identität ist die Verzeichnisidentität, die Fassungen sind Zeilen des
/// Serienverzeichnisses.
struct M3UVersionSwitch {
    /// Der Verzeichnis-Deck-Leser (Naht für Tests): Speicher, Einstieg, Suchkennung, Sperrstand, Nutzerschalter.
    typealias DeckRead = @Sendable (ModelContainer, SeriesDirectoryRef, String, ContentLockSnapshot, Bool) async throws -> SeriesDirectoryDeckResult

    /// Der Einstieg des Besuchs: Er steht im Menü zuerst, auch wenn die Seite eine andere Fassung zeigt.
    let entry: CachedSeriesSnapshot
    /// Die Besuchsnummer, unter der diese Seite gebaut wurde.
    let visit: Int
    /// Die **empfangene** Übernahme dieser Seite: ein `let` der Seite, nie von ihr verändert.
    let carry: SeriesVersionCarry?
    var readDeck: DeckRead = M3UVersionReading.liveDeck
    /// Der Wechsel (Schreibstelle S2): Fassung des gerade gezeigten Decks, Besuchsnummer des Tipps und die an der
    /// sichtbaren Seite erfasste Übernahme.
    /// Liefert, ob der Wechsel angenommen wurde.
    let switchTo: (CachedSeriesSnapshot, Int, SeriesVersionCarry?) -> Bool
    /// Merken bei Wahl (S-M1): Vorgabe ist der echte Schreiber in einem eigenen Task.
    var remember: VersionRemember = VersionRemembering.live
    var memo = PlaybackMemoBox()
    /// Ob dieser Besuch noch der jetzige der Hülle ist: Die Antwort eines ersetzten Besuchs öffnet keinen Player und
    /// stößt keinen Download an (S4, D2-Serie).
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
    /// Der Folgenstand-Leser (B-908 P5d-3b): im Betrieb der echte, auf einem Hintergrund-Kontext; die Hülle prüft vor dem Aufruf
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
    var probe: M3UVersionProbe?
}

enum M3UVersionReading {
    /// Der Verzeichnis-Deck-Leser läuft auf einem Hintergrund-Kontext, nie auf dem Hauptakteur.
    static let liveDeck: M3UVersionSwitch.DeckRead = { container, entry, titleKey, locks, enabled in
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try await repository.seriesDirectoryDeck(entry: entry, titleKey: titleKey, locks: locks, userEnabled: enabled)
    }
}

/// **Die Naht der Ladeabrufe einer M3U-Serienseite** (B-908 P4c-2). Vorgabe: die heutigen Abrufe (lokale Folgen,
/// Fortschritt je Stream-Adresse). Die gehosteten Tests tauschen sie, um Antworten anzuhalten oder zu vertauschen.
struct M3USeriesDetailLoading: Sendable {
    /// Die lokalen Folgen einer Verzeichniszeile: Speicher, Quelle, `seriesKey`, Gruppe.
    typealias LoadEpisodes = @Sendable (ModelContainer, UUID, String, String?) async -> [CachedChannelSnapshot]
    /// Die Fortschrittsstände der Folgen (Stream-Adressen, Quelle); ein Lesefehler ergibt einen leeren Stand.
    typealias ReadProgress = @Sendable (ModelContainer, [String], UUID) async -> [String: WatchProgressSnapshot]

    var loadEpisodes: LoadEpisodes = { container, sourceID, seriesKey, groupTitle in
        let cache = ChannelCacheRepository.make(modelContainer: container)
        return (try? await cache.seriesEpisodes(
            sourceID: sourceID, seriesKey: seriesKey, groupTitle: groupTitle, seasonNumber: nil
        )) ?? []
    }
    var readProgress: ReadProgress = { container, streamIDs, sourceID in
        let repository = WatchProgressRepository.make(modelContainer: container)
        return (try? await repository.progressSnapshots(streamIDs: streamIDs, sourceID: sourceID, kind: .series)) ?? [:]
    }

    static let live = M3USeriesDetailLoading()
}

/// **Die Hülle der M3U-Serienseite** (B-908 P4c-2, Plan §26.3): Sie steht an den fünf Aufrufstellen statt
/// `M3USeriesDetailScreen` und friert die Betriebsart der Fassungswahl beim Erzeugen ein (D3; nur der Stern folgt dem Schalter sofort, P7-4).
///
/// - **Betriebsart aus** (Lese-Tor zu, Nutzerschalter aus, keine M3U-Quelle): **derselbe**
///   `M3USeriesDetailScreen`-Aufruf mit denselben Argumenten wie in der Basis — ohne `.id`, ohne Modifier, ohne Task (B6).
/// - **Betriebsart an:** `M3USeriesDetailVersionedEntry` mit `.id` auf der Einstiegsidentität. Der Besuch lebt in
///   dieser inneren Ansicht; wird die Hülle für einen anderen Einstieg wiederverwendet, entsteht ein neuer Besuch.
struct M3USeriesDetailEntry: View {
    let series: CachedSeriesSnapshot
    let source: SourceSnapshot?
    /// Weiterschauen (B-495): gilt nur, solange der Besuch nicht gewechselt hat.
    var preferredEpisodeStreamID: String?
    var readDeck: M3UVersionSwitch.DeckRead = M3UVersionReading.liveDeck
    var makeTMDBAccess: @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess
    var loading: M3USeriesDetailLoading = .live
    /// Prüfnaht (nur Tests), in der App `nil`.
    var probe: M3UVersionProbe?

    /// Die eingefrorene Betriebsart (Vorlage des Besuchs); nie verändert.
    @State private var mode: DetailDirectoryVisit
    /// B-908 P5b-3b (D2): wem der Einstieg gerade gehört; die innere Hülle fragt es vor jeder neuen Stern-Runde.
    @State private var ownership = DetailEntryOwnership()

    init(
        series: CachedSeriesSnapshot, source: SourceSnapshot?, preferredEpisodeStreamID: String? = nil,
        readDeck: @escaping M3UVersionSwitch.DeckRead = M3UVersionReading.liveDeck,
        makeTMDBAccess: @escaping @Sendable () -> TMDBAccess? = TMDBAccessFactory.makeAccess,
        loading: M3USeriesDetailLoading = .live, visit: DetailDirectoryVisit? = nil, probe: M3UVersionProbe? = nil
    ) {
        self.series = series
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
        self.readDeck = readDeck
        self.makeTMDBAccess = makeTMDBAccess
        self.loading = loading
        self.probe = probe
        _mode = State(initialValue: visit ?? DetailDirectoryVisit(
            gateOpen: TitleGroupingReadGate.isOpen, userEnabled: TitleGroupingUserSetting.isEnabled(),
            isM3U: source?.kind == .m3uURL && SeriesDirectoryRef(series) != nil && !series.titleKey.isEmpty
        ))
    }

    var body: some View {
        if mode.isOperating {
            let entryGeneration = ownership.claim(series.id)
            M3USeriesDetailVersionedEntry(
                series: series, source: source, preferredEpisodeStreamID: preferredEpisodeStreamID, readDeck: readDeck,
                makeTMDBAccess: makeTMDBAccess, loading: loading, mode: mode, probe: probe, ownership: ownership, entryGeneration: entryGeneration
            )
            .id(series.id)
        } else {
            M3USeriesDetailScreen(
                series: series, source: source, preferredEpisodeStreamID: preferredEpisodeStreamID,
                makeTMDBAccess: makeTMDBAccess, loading: loading
            )
        }
    }
}

/// Die M3U-Serienseite mit arbeitender Fassungswahl: Der Besuch ist an den Einstieg gebunden; die Wahl ersetzt die
/// Seite durch die Basisseite der gewählten Fassung (`.id` je Verzeichnisidentität). Player, Dialoge, Stern und
/// Download-Abfrage leben im `M3USeriesDetailScreen` und damit unterhalb dieser Identität.
struct M3USeriesDetailVersionedEntry: View {
    let series: CachedSeriesSnapshot
    let source: SourceSnapshot?
    let preferredEpisodeStreamID: String?
    let readDeck: M3UVersionSwitch.DeckRead
    let makeTMDBAccess: @Sendable () -> TMDBAccess?
    let loading: M3USeriesDetailLoading
    let probe: M3UVersionProbe?
    let ownership: DetailEntryOwnership
    /// Die Generation des Einstiegs, unter der diese innere Hülle gebaut wurde (§29.24 D2).
    let entryGeneration: UInt64
    @State private var visit: DetailDirectoryVisit
    /// B-908 P4e-1: der Merk-Anspruch des laufenden Starts; die Hülle hält ihn einmal (nicht Seite, nicht Player).
    @State private var memo = PlaybackMemoBox()
    /// B-908 P5b-3b: die Runden der Stern-Geste (eine Zelle je Hülle); ein Fassungswechsel zieht sie synchron zurück.
    @State private var favoriteRounds = TitleFavoriteRounds()
    /// B-908 P5d-3b: die Ausblendungen der Quelle, live gehalten; ihr Besitzer steht nur bei offenem Lese-Tor (N4).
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
        series: CachedSeriesSnapshot, source: SourceSnapshot?, preferredEpisodeStreamID: String?,
        readDeck: @escaping M3UVersionSwitch.DeckRead, makeTMDBAccess: @escaping @Sendable () -> TMDBAccess?,
        loading: M3USeriesDetailLoading, mode: DetailDirectoryVisit, probe: M3UVersionProbe?, ownership: DetailEntryOwnership, entryGeneration: UInt64
    ) {
        self.ownership = ownership
        self.entryGeneration = entryGeneration
        self.series = series
        self.source = source
        self.preferredEpisodeStreamID = preferredEpisodeStreamID
        self.readDeck = readDeck
        self.makeTMDBAccess = makeTMDBAccess
        self.loading = loading
        self.probe = probe
        _visit = State(initialValue: mode.bound(to: series))
    }

    var body: some View {
        let shown = visit.shown(for: series)
        M3USeriesDetailScreen(
            series: shown, source: source,
            // Die bevorzugte Folge gilt nur vor dem ersten Wechsel; danach gilt die Übernahme (VS5, A8).
            preferredEpisodeStreamID: visit.hasSwitched(for: series) ? nil : preferredEpisodeStreamID,
            makeTMDBAccess: makeTMDBAccess, loading: loading,
            versionSwitch: M3UVersionSwitch(
                entry: series, visit: visit.number, carry: visit.carry(for: series), readDeck: readDeck,
                switchTo: { row, number, carry in
                    // §29.24 D2 (Klasse „ersetzte Hülle“): Eine Wahl der ersetzten Einstiegs-Hülle wechselt nichts und zieht die
                    // Runde eines nach E2 weiter gültigen Tipps nicht zurück; `false` lässt auch das Merken aus.
                    guard ownership.holds(entryGeneration) else { return false }
                    let capture = pinHandoff.takeNext()
                    let switched = visit.switchTo(row, entry: series, visit: number, carry: carry)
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
                refreshHiddenGroups: { [hiddenGroups, modelContext, sourceID = series.sourceID] in
                    guard let sourceID else { return true }
                    return hiddenGroups.refresh(sourceID: sourceID, in: modelContext)
                },
                hiddenRevisionNow: { [hiddenGroups] in hiddenGroups.revision },
                pinHandoff: pinHandoff, receivedPin: pinHandoff.received(forVisit: visit.number),
                probe: probe
            )
        )
        .id(shown.id)
        // B-908 P7-4 (E37 c): nur der Stern folgt dem Schalter; die Runde der alten Auswahl endet im selben Zug.
        .onChange(of: observedGroupingSwitch) { favoriteRounds.retire() }
        .onAppear { probe?.hiddenGroups = hiddenGroups }
        // Der Besitzer der Abfrage auf `HiddenGroup` steht nur bei offenem Tor und außerhalb der Seitenidentität (N4).
        .background {
            if hiddenGroupsOwnerStands, let sourceID = series.sourceID {
                M3UHiddenGroupsOwner(sourceID: sourceID, cell: hiddenGroups)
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

/// **Prüfnaht der M3U-Serienseite** (nur gehostete Tests): Ein offenes Systemmenü hält die Wege seiner Entstehung;
/// ein Test kann sie nicht antippen. Die Seite meldet deshalb jede neue Darstellung samt Tipp-Weg, ihre sichtbaren
/// Tatsachen (`Page`) und — mit `recordsOnly` — jeden Start, den sie öffnen würde, statt einen Player zu präsentieren.
enum M3UProbePhase: Equatable { case loading, loaded, empty }

@MainActor
final class M3UVersionProbe {
    /// Tauscht den Schreiber „Fassung merken“ (B-908 P4e-1): Tests fangen den Aufruf ab, statt zu speichern.
    var remember: VersionRemember?
    struct Frame {
        let presentation: DetailVersionPresentation?
        let choose: (DetailVersionChoice) -> Void
    }

    /// Was die Seite gerade zeigt und worauf ihre Aktionen zielen.
    struct Page: Equatable {
        var series: SeriesDirectoryRef?
        var phase: M3UProbePhase
        var selectedSeason: String?
        var visibleEpisodes: [String]
        var buttonEpisode: String?
        var buttonAction: SeriesEpisodeProgressResolver.Action?
        /// Steht der Fassungsknopf in der Werkzeugleiste (Darstellung vorhanden)? In jedem Zustand der Seite.
        var versionMenuShown: Bool
        var seedGroupTitle: String?
        var favoriteGroupTitle: String?
        var favoriteSeriesKey: String
        var externalRatingsShown: Bool
    }

    /// Ein Start, den die Seite angenommen hat (nur mit `recordsOnly`).
    struct Opened: Equatable {
        let streamID: String
        let policy: PlaybackResumePolicy
        let autoplayEpisodes: [String]
    }

    /// Die Download-Wege der jüngsten Seite (D2-Serie): ihre beiden Dialogzustände und die Aktionen, die einen Dialog
    /// vorbereiten — wie ein Tipp auf die Zeile oder das Staffelmenü.
    struct DownloadHooks {
        let prompt: DownloadPromptState
        let season: SeasonDownloadPromptState
        let startEpisode: (String) -> Void
        let retryEpisode: (String) -> Void
        let seasonStart: () -> Void
        let seasonRemove: () -> Void
    }

    private(set) var frames: [Frame] = []
    /// B-908 P4e-2: die Prüfnaht der Fehleransicht-Wahl.
    let otherVersion = OtherVersionProbe()
    /// B-908 P5b-3b: die Prüfnaht des Titel-Sterns.
    let favorite = TitleFavoriteRecorder()
    /// B-908 P5d-3b: die Prüfnaht des Folgenstands (Leser, Halter, Zähler, Bilder).
    let stand = EpisodeStandRecorder()
    /// Die Zelle der Ausblendungen der Hülle (gesetzt von der Hülle, nur Tests lesen sie).
    var hiddenGroups: M3UHiddenGroupsCell?
    private(set) var pages: [Page] = []
    private(set) var opened: [Opened] = []
    private(set) var playButton: (() -> Void)?
    private(set) var reload: (() -> Void)?
    private(set) var playerDismissed: (() -> Void)?
    private(set) var playEpisode: ((String, PlaybackResumePolicy) -> Void)?
    private(set) var downloads: DownloadHooks?
    var recordsOnly = false
    /// Meldet den Wiedergabebeginn, wie es der Player täte (nur mit `recordsOnly`, B-908 P4e-1): Der Test ruft ihn auf.
    /// `nil` als Inhalt heißt: der Startinhalt.
    var began: ((PlayableItem?) -> Void)?

    /// **Quittungen der Seite (nur Tests, wirkungslos ohne Probe):** Die Seite meldet das Ende einer Operation an der Stelle, die
    /// über Übernahme oder Verwerfen entschieden hat — nicht die Attrappe vor ihrer Rückgabe.
    enum Ack: Hashable { case returnTask, download, tmdbRun, plotsRun, coverRun }
    private var ackCounts: [Ack: Int] = [:]
    func ack(_ kind: Ack) { ackCounts[kind, default: 0] += 1 }
    func acks(_ kind: Ack) -> Int { ackCounts[kind, default: 0] }
    /// Begonnene, noch nicht quittierte Läufe (`tmdbRun`, `plotsRun`). Wer auf das Ende eines angehaltenen Laufs wartet,
    /// wartet auf null: Eine einzelne Quittung sagt nicht, welcher Lauf zu Ende ist.
    private var begunCounts: [Ack: Int] = [:]
    func begin(_ kind: Ack) { begunCounts[kind, default: 0] += 1 }
    func openRuns(_ kind: Ack) -> Int { begunCounts[kind, default: 0] - acks(kind) }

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

    func observe(downloads: DownloadHooks) { self.downloads = downloads }

    /// Der Setter der Staffelbindung der jüngsten Seite — wie ein Tipp des Nutzers auf die Staffelleiste (B-908 P5d-3b).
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
}

/// **Die Übergabe der Erfassung eines fremden Ziels beim Fassungswechsel**: Fremdes Ziel und die Erfassung, unter der es
/// entstand, bilden einen Wert. Die abgebende Seite legt ihn vor dem Wechsel in `next`; die Hülle bindet ihn an den neuen Besuch
/// (`carry`); die Zielseite liest ihn nur (`received`) und erfasst nie neu.
final class PinHandoff {
    private var next: PinCapture?
    private var carried: PinCapture?
    private var carriedVisit: Int?

    func setNext(_ capture: PinCapture?) { next = capture }

    func takeNext() -> PinCapture? {
        defer { next = nil }
        return next
    }

    func carry(_ capture: PinCapture?, toVisit visit: Int) {
        carried = capture
        carriedVisit = visit
    }

    func received(forVisit visit: Int) -> PinCapture? { carriedVisit == visit ? carried : nil }
}
