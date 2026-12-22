import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Wiedergabe von der Start-Bühne — Apple TV (B-533 ①) und seit B-974 auch iPhone und iPad.
extension HomeContent {
    /// Der Wertungsdienst für die gespeicherten Kapseln der Bühne; der Apple TV zeigt dort keine.
    var stageRatingsService: MDBListService? {
        #if os(tvOS)
        nil
        #else
        mdblistService
        #endif
    }

    /// Hero-„Fortsetzen"/„Abspielen" (Bühnen-CTA, B-533 ①): Die Folien der Kategorie-Bühne sind VOD (B-497/B-503) —
    /// Direct-Play über den bestehenden `channelPlayerPresenter` (`selectedChannel`) ist dort die richtige Route.
    ///
    /// **Serien-Folien (B-979 PR 3, Favoriten-Bühne)** spielen eine Folge — nie `selectedChannel = <Serien-Container>`:
    /// Der Kanal einer Xtream-Serie ist nur der Behälter, keine abspielbare Folge, und eine M3U-Serie hat gar keinen.
    /// `playStageSeries` löst asynchron auf, welche Folge (`StageSeriesPlayRule`), und fällt bei jedem Fehler auf das
    /// Seriendetail zurück. `hold` hält dabei die Rotation der Bühne.
    ///
    /// „Neu starten" (B-510-Mechanik, Dialog aus `TVHomeHeroStage` beziehungsweise `HomeStagePlayButton`) nutzt seit
    /// B-533-1 den bestehenden `resumePolicy`-Mechanismus des Players statt eines
    /// Vorab-Resets: dieselbe `EpisodeResumeTarget`/`episodeResumeTarget`-Präsentation, die Home
    /// bereits für den Episoden-Weiterschauen-Tap nutzt (`HomeScreen.swift`,
    /// `.fullScreenCover(item: $episodeResumeTarget)`), reicht `resumePolicy: .fromStart` direkt
    /// an `PlayerScreen` durch. `PlayerScreen` unterdrückt den Resume-Sprung dort selbst
    /// (`resumePolicy == .automatic`-Gates in `resolveAndLoad`/`savedResumePosition`) und
    /// persistiert einen Reset (`shouldPersistProgress`) erst NACHDEM die Wiedergabe wirklich
    /// begonnen hat (`didBeginPlayback`) — bricht die Nutzerin während Auflösen/Puffern ab, bleibt
    /// der vorherige Fortschritt unangetastet.
    ///
    /// Vorher schrieb dieser Pfad `record(position: 0, …)` VOR der Präsentation (Task-1-Notlösung,
    /// weil Direct-Play-Kanäle keinen Restart-Parameter kannten) — schlug die URL-Auflösung fehl
    /// oder brach die Nutzerin währenddessen ab, war der alte Fortschritt bereits überschrieben,
    /// obwohl nie abgespielt wurde. Der Vorab-Schreibpfad UND der zugehörige
    /// T1-M1-Dauer-Erhalt-Fix entfallen damit ersatzlos — kein Reset-Write mehr, den es zu
    /// schützen gäbe.
    ///
    /// Ohne auflösbare Quelle (`sourceForChannel` liefert `nil`) fällt der Aufruf auf den normalen
    /// Direct-Play-Pfad zurück — denselben Fallback, den `channelPlayerPresenter` selbst über den
    /// „Quelle nicht gefunden"-Hinweis abfängt.
    func playHeroSlide(
        _ slide: HeroSlide, resumePolicy: PlaybackResumePolicy, hold: @escaping (UUID, Bool) -> Void = { _, _ in }
    ) {
        if slide.content.isSeries {
            playStageSeries(slide, hold: hold)
            return
        }
        guard case .playMovie(let channel) = slide.content.playRoute else {
            open(slide.content.playRoute)
            return
        }
        guard resumePolicy == .fromStart, let source = sourceForChannel(channel) else {
            selectedChannel = channel
            return
        }
        episodeResumeTarget = EpisodeResumeTarget(
            item: PlayableItem(
                channelSnapshot: CachedChannelSnapshot(copying: channel),
                title: channel.name
            ),
            source: SourceSnapshot(copying: source),
            resumePolicy: .fromStart
        )
    }
}

#if !os(tvOS)
extension HomeContent.HeroSlide {
    /// Die Angaben des Infoblocks — dieselbe Zeile wie im Detailkopf.
    var stageMeta: DetailMetaRow.Content {
        DetailMetaRow.Content(
            year: yearText.flatMap { Int($0) }, runtimeMinutes: runtimeMinutes, ageRating: ageRatingText, genre: genreText
        )
    }

    /// Die Wertungskapseln aus demselben Zusammensetzer wie im Detailkopf. **Die eine Prüfstelle der Fremdwertungen**:
    /// Sie gelten nur unter der Schlüsselgeneration, unter der sie gelesen wurden. Jeder Weg, auf dem eine
    /// Folie veröffentlicht wird (Aufbau, zweiter Durchgang, Nachtrag), endet hier; nach dem Trennen oder einem
    /// Schlüsselwechsel bleibt nur die eigene Wertung stehen.
    func stageRatings(currentGeneration: Int) -> [DetailRating] {
        let external = externalRatingsGeneration == currentGeneration ? externalRatings : nil
        return DetailRatingComposer.ratings(ratingText: ratingText, origin: ratingOrigin, external: external)
    }
}

/// **„Abspielen“ auf der Start-Bühne** (B-974). Die Beschriftung („Abspielen“/„Fortsetzen“) kommt aus einem im Voraus
/// gelesenen Stand aller Folien, damit sie beim Folienwechsel sofort stimmt. **Ob gefragt oder gestartet wird, entscheidet
/// dagegen erst der Tipp, nach einem frischen Lesen** (Nutzerentscheid 2026-12-17):
/// Ein gemerkter Stand kann veraltet sein — gespielt auf der Detailseite, in einem anderen Player, auf einem anderen Gerät.
/// Dialog und Lesen beim Tipp folgen dem Muster des Apple TV (`TVHomeHeroStage.handlePlayTap`, dort nur solange dessen
/// Vorablauf aussteht). Scheitert das Lesen, startet nichts.
struct HomeStagePlayButton: View {
    let slide: HomeContent.HeroSlide
    let slides: [HomeContent.HeroSlide]
    let controls: ControlMetrics
    let isPlayerClosed: Bool
    let onPlay: (HomeContent.HeroSlide, PlaybackResumePolicy) -> Void
    /// Hält die Rotation der Bühne synchron an oder gibt sie frei (`HeroSlideshowContext.hold`), je Besitzer.
    var onHold: (UUID, Bool) -> Void = { _, _ in }
    /// Liest den Fortschritt einer Folie; wirft bei einem Lesefehler. Vorgabe: das Archiv der App (nur Tests ersetzen ihn).
    var readProgress: (@MainActor (HomeContent.HeroSlide, ModelContainer) async throws -> WatchProgressSnapshot?)?

    @Environment(\.modelContext) private var modelContext
    /// Im Voraus gelesener Stand je Folie — **nur für die Beschriftung**, nie für die Entscheidung beim Tipp.
    @State private var labels: [String: WatchProgressSnapshot?] = [:]

    private struct ReadID: Equatable {
        let slideIDs: [String]
        let isPlayerClosed: Bool
    }

    var body: some View {
        StagePlayControl(
            slide: slide,
            showsResume: PlaybackStartDecision.requiresChoice(for: labels[slide.id] ?? nil),
            controls: controls,
            read: { try await reader(slide, modelContext.container) },
            onRead: { labels.updateValue($0, forKey: slide.id) },
            onPlay: { onPlay(slide, $0) },
            onHold: onHold
        )
        // Jede Folie hat ihre eigene Bedienung: Verschwindet sie, während gelesen wird oder der Dialog offen ist, endet
        // beides ohne Start, und eine Antwort kann nie eine andere Folie treffen. Ohne Übergang, damit der Knopf steht.
        .id(slide.id)
        .transition(.identity)
        .task(id: ReadID(slideIDs: slides.map(\.id), isPlayerClosed: isPlayerClosed)) {
            guard isPlayerClosed else { return }
            await readLabels()
        }
    }

    private var reader: @MainActor (HomeContent.HeroSlide, ModelContainer) async throws -> WatchProgressSnapshot? {
        readProgress ?? Self.archiveProgress
    }

    /// Beschriftungen aller Folien, die gezeigte zuerst. Ein Lesefehler lässt die bisherige Beschriftung stehen; ein
    /// erfolgreicher Leerstand ersetzt sie (sonst bliebe „Fortsetzen“ nach gelöschtem Fortschritt stehen).
    private func readLabels() async {
        let container = modelContext.container
        for candidate in [slide] + slides.filter({ $0.id != slide.id }) {
            // Ein abgebrochener Durchgang endet sofort: kein Schreiben und kein weiteres Lesen.
            guard !Task.isCancelled else { return }
            let snapshot: WatchProgressSnapshot?
            do { snapshot = try await reader(candidate, container) } catch { continue }
            guard !Task.isCancelled else { return }
            labels.updateValue(snapshot, forKey: candidate.id)
        }
    }

    /// Das Archiv der App: ohne Quelle gibt es keinen Fortschritt.
    @MainActor
    private static func archiveProgress(
        _ slide: HomeContent.HeroSlide, _ container: ModelContainer
    ) async throws -> WatchProgressSnapshot? {
        // Serien-Folien (B-979 PR 3): der Stand der Folge, die „Abspielen“ fortsetzen würde — nur lokal, nie mit Netz.
        if slide.content.isSeries {
            guard let sourceID = slide.content.sourceID else { return nil }
            return await StageSeriesPlayCoordinator.labelSnapshot(
                for: StageSeriesPlayCoordinator.Request(content: slide.content, sourceID: sourceID, source: nil),
                dependencies: .live(container: container)
            )
        }
        guard let channel = slide.content.movieChannel else { return nil }
        // Nur Werte verlassen den Hauptakteur, nie die Katalogzeile selbst.
        let (streamID, kind) = (channel.streamID, channel.kind)
        guard let sourceID = channel.sourceID else { return nil }
        return try await WatchProgressRepository.make(modelContainer: container).progress(
            streamID: streamID, sourceID: sourceID, kind: kind
        )
    }
}

/// Die Bedienung einer Folie: Tipp → frisches Lesen → Startwahl oder Start. Lebt so lange wie ihre Folie.
private struct StagePlayControl: View {
    let slide: HomeContent.HeroSlide
    let showsResume: Bool
    let controls: ControlMetrics
    let read: @MainActor () async throws -> WatchProgressSnapshot?
    let onRead: (WatchProgressSnapshot?) -> Void
    let onPlay: (PlaybackResumePolicy) -> Void
    let onHold: (UUID, Bool) -> Void

    @State private var isShowingChoice = false
    /// **Besitzmarke der Rotationssperre**: je Tipp neu. Freigeben kann nur, wer gesperrt hat — ein
    /// verspäteter Rücklauf eines abgebrochenen Tipps löst nie die Sperre eines neueren.
    @State private var holdToken: UUID?
    /// Der laufende Lesevorgang eines Tipps; ein zweiter Tipp währenddessen tut nichts.
    @State private var pending: Task<Void, Never>?
    @Environment(\.startChoiceProbe) private var choiceProbe

    private var title: String {
        showsResume ? String(localized: "Fortsetzen") : String(localized: "Abspielen")
    }
    private var spoken: String {
        showsResume
            ? String(localized: "Fortsetzen, \(String(slide.item.title))")
            : String(localized: "Abspielen, \(String(slide.item.title))")
    }

    var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = reportToProbe()
        Button(action: tap) {
            CTAButtonLabel(text: title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.leinwandPrimary(controls: controls))
        .accessibilityLabel(Text(spoken))
        .accessibilityHint(Text("Startet die Wiedergabe"))
        .playbackStartConfirmation(
            isPresented: $isShowingChoice,
            onContinue: { answer(.automatic) },
            onRestart: { answer(.fromStart) }
        )
        // Ab dem Tipp bis zur Entscheidung und solange der Dialog offen ist, steht die Rotation (`HomeHeroSlideshow`) —
        // sonst wechselte sie die Folie, und der Tipp verpuffte. Gesperrt wird synchron im
        // Tipp; freigegeben, sobald weder gelesen wird noch der Dialog offen ist (auch nach Wegwischen des Dialogs).
        .onChange(of: isShowingChoice || pending != nil) { _, busy in
            if !busy { release() }
        }
        .onDisappear {
            pending?.cancel()
            release()
        }
    }

    /// **Die Entscheidung fällt nach dem Lesen von jetzt** — nie aus einem gemerkten Stand. Abbruch (Folie weg, Seite
    /// verlassen) und Lesefehler starten nichts.
    private func tap() {
        guard pending == nil, !isShowingChoice else { return }
        // Serien-Folien (B-979 PR 3): Welche Folge gespielt wird, steht erst nach der Auflösung fest — die Startseite löst auf,
        // hält dabei die Rotation und fragt bei einem offenen Fortschritt selbst („Fortsetzen“/„Neu beginnen“).
        if slide.content.isSeries {
            onPlay(.automatic)
            return
        }
        let token = UUID()
        holdToken = token
        onHold(token, true)
        pending = Task { @MainActor in
            defer { pending = nil }
            let snapshot: WatchProgressSnapshot?
            do {
                snapshot = try await read()
            } catch {
                release(token)
                return
            }
            guard !Task.isCancelled else { return }
            onRead(snapshot)
            if PlaybackStartDecision.requiresChoice(for: snapshot) {
                isShowingChoice = true
            } else {
                release(token)
                onPlay(.automatic)
            }
        }
    }

    private func answer(_ policy: PlaybackResumePolicy) {
        isShowingChoice = false
        release()
        onPlay(policy)
    }

    /// Gibt die eigene Sperre frei, idempotent; mit `token` nur, solange es noch die aktuelle Marke ist.
    private func release(_ token: UUID? = nil) {
        guard let current = holdToken, token == nil || token == current else { return }
        holdToken = nil
        onHold(current, false)
    }

    /// Prüfnaht (nur Tests): Tipp, Antwort, Abbruch und „ist offen“; `isEnabled` heißt hier „kein Lesevorgang offen“.
    private func reportToProbe() {
        choiceProbe?.observe(
            StartChoiceProbe.Frame(
                place: .playButton, announcement: spoken, requiresChoice: showsResume,
                tap: tap, answer: answer, cancel: { isShowingChoice = false },
                isOpen: { isShowingChoice }, isEnabled: pending == nil
            )
        )
    }
}
#endif
