import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

/// **Was die Hülle der Seite mitgibt, wenn die Fassungswahl arbeitet** (B-908 P4a-2, Plan §24.3). Ohne diesen
/// Wert (`nil`) ist die Seite wörtlich die Basisseite: kein Leser, kein Knopf, kein neuer Zustand in der Anzeige.
struct DetailVersionSwitch {
    /// Der Deck-Leser (Naht für Tests): Speicher, Einstieg, Sperrstand, Nutzerschalter.
    typealias DeckRead = @Sendable (ModelContainer, TitleEntryRef, ContentLockSnapshot, Bool) async throws -> TitleVersionDeckResult

    /// Der Titelstand-Leser (Naht für Tests): Speicher, Einstieg, Sperrstand, Nutzerschalter (B-908 P4b).
    typealias StandRead = @Sendable (ModelContainer, TitleEntryRef, ContentLockSnapshot, Bool) async throws -> TitleStandReading

    /// Der Einstieg des Besuchs: Er steht im Menü zuerst, auch wenn die Seite eine andere Fassung zeigt.
    let entry: CachedChannelSnapshot
    /// Die Besuchsnummer, unter der diese Seite gebaut wurde.
    let visit: Int
    var readDeck: DeckRead = DetailVersionReading.liveDeck
    var readStand: StandRead = DetailVersionReading.liveStand
    /// Der Leser der entfernten Anker für den Titel-Stern (B-908 P6-7b-1); Vorgabe läuft im Hintergrund-Kontext.
    var readGone: TitleFavoriteGoneReader = DetailVersionReading.liveGone
    /// Der Wechsel (Schreibstelle S2): Fassung des gerade gezeigten Decks und Besuchsnummer des Tipps.
    /// Liefert, ob der Wechsel angenommen wurde (S2 in der Hülle).
    let switchTo: (CachedChannelSnapshot, Int) -> Bool
    /// **Merken bei Wahl** (B-908 P4e-1, S-M1): Vorgabe ist der echte Schreiber in einem eigenen Task.
    var remember: VersionRemember = VersionRemembering.live
    /// Hält den Merk-Anspruch des Starts (B-908 P4e-1): Die Hülle erzeugt ihn einmal.
    var memo = PlaybackMemoBox()
    /// B-908 P4e-2: Weg des Autostart-Auftrags von der Seite zur Hülle (`switchTo` liest ihn).
    var handoff = DetailAutostartHandoff()
    /// Der offene Autostart-Auftrag dieser Seite (nur Anzeige), sein Verbrauch und das Festhalten ihres Standlaufs.
    var autostart: DetailAutostart?
    var takeAutostart: () -> DetailAutostart? = { nil }
    var pinAutostart: (Int) -> Void = { _ in }
    /// Ob dieser Besuch noch der jetzige der Hülle ist (B-908 P4b, T4): Die Antwort eines ersetzten Besuchs öffnet
    /// keinen Player. Ohne Hülle (Vorgabe) gilt jeder Besuch.
    var isCurrentVisit: () -> Bool = { true }
    /// Ob der Einstieg dieser Hülle noch der jetzige der äußeren Hülle ist (B-908 P5b-3b, D2): Eine Stern-Aktion einer
    /// durch einen anderen Einstieg **ersetzten** Hülle eröffnet keine Runde. Ohne Hülle (Vorgabe) gilt jeder Einstieg.
    var entryLives: () -> Bool = { true }
    /// **Auswahl-Naht des Titel-Sterns (B-908 P5b-2b F-12, P5b-3b D9):** Ob der Schreib-Öffner offen ist, **live bei jeder
    /// Zeichnung gelesen**; Vorgabe die echte Lesung. Sie steuert **nur die Auswahl des Titel-Sterns**; Repository und
    /// Trichter prüfen weiter das echte Gate. Eine gehostete Ansicht erbt keinen `@TaskLocal`, deshalb braucht die Auswahl
    /// eine eigene Naht; ein `Bool` genügt, weil der Prüfstand kein offenes `Snapshot` erzeugen kann.
    var titleStarGate: () -> Bool = { TitleGroupingReleaseGate.snapshot.isOpen }
    /// Die Runden der Stern-Geste dieser Hülle (B3): Ein Fassungswechsel zieht sie zurück (`switchTo` der Hülle).
    var favoriteRounds = TitleFavoriteRounds()
    /// Prüfnaht (nur Tests): hält die Darstellungen und Tipp-Wege, die die Seite gebaut hat. In der App `nil`.
    var probe: DetailVersionProbe?
}

/// **Prüfnaht der Fassungswahl** (nur gehostete Tests): Ein offenes Systemmenü hält die Wege seiner Entstehung; ein
/// Test kann sie nicht antippen. Die Seite meldet deshalb jede neue Darstellung samt ihrem Tipp-Weg — auch die
/// „keine Darstellung“ —, und der Test ruft einen **alten** Weg wie ein veraltetes Menü auf.
@MainActor
final class DetailVersionProbe {
    /// Tauscht den Schreiber „Fassung merken“ (B-908 P4e-1): Tests fangen den Aufruf ab, statt zu speichern.
    var remember: VersionRemember?
    struct Frame {
        let presentation: DetailVersionPresentation?
        let choose: (DetailVersionChoice) -> Void
    }

    private(set) var frames: [Frame] = []
    /// B-908 P4e-2: die Prüfnaht der Fehleransicht-Wahl.
    let otherVersion = OtherVersionProbe()

    /// Was der Abspielen-Knopf zeigt (B-908 P4b): Beschriftung, VoiceOver-Satz, Aktivierung, Startwahl, Restzeit.
    struct Start: Equatable {
        let label: String
        let accessibilityLabel: String
        let enabled: Bool
        let requiresChoice: Bool
        let remaining: Double?
    }

    /// Ein Start, den die Seite angenommen hat (nur mit `recordsOnly`; dann öffnet sie keinen Player).
    struct Opened: Equatable {
        let streamID: String
        let policy: PlaybackResumePolicy
        let titleResume: Bool
    }

    private(set) var starts: [Start] = []
    private(set) var opened: [Opened] = []
    /// Der Weg des jüngsten Abspielen-Knopfes (wie ein Dialog, der seine Antwort hält).
    private(set) var play: ((PlaybackResumePolicy) -> Void)?
    /// Öffnet einen Dialog: hält den Stand von jetzt fest und liefert die Antwort, die später (auch nach einem
    /// Wechsel) bestätigt werden kann — genau wie `DetailPlayButton`.
    private(set) var openChoice: (() -> (PlaybackResumePolicy) -> Void)?
    /// Hält nur fest, was die Seite öffnen würde, statt einen echten Player zu präsentieren.
    var recordsOnly = false
    /// Meldet den Wiedergabebeginn, wie es der Player täte (nur mit `recordsOnly`, B-908 P4e-1): Der Test ruft ihn auf.
    /// `nil` als Inhalt heißt: der Startinhalt.
    var began: ((PlayableItem?) -> Void)?

    /// Die Wege der jüngsten Seite (B-908 P4d-1): Rückkehr aus dem Player und Neuladen — wie Rückrufe, die später kommen.
    private(set) var playerDismissed: (() -> Void)?
    private(set) var reload: (() -> Void)?
    /// Der Tipp auf „Abspielen“ der Seite (der tvOS-Weg, hier ohne Layout auslösbar).
    private(set) var primaryTap: (() -> Void)?
    /// Hält die eingeplanten Tasks der Player-Rückkehr beziehungsweise des Tipps an ihrem Anfang an (nur Tests) und
    /// quittiert ihr Ende.
    let returnGate = DetailTaskGate()
    let tapGate = DetailTaskGate()
    /// Quittung (nur Tests): Ein Standlauf ist zu Ende — erledigt, verworfen oder gar nicht erst gelesen.
    private(set) var standRunEnds = 0
    func ackStandRun() { standRunEnds += 1 }

    /// Eine Schreibentscheidung der Fortschrittsstelle (B-937): Nummer der Anforderung und ob sie übernommen wurde.
    struct ProgressWrite: Equatable {
        let request: Int
        let accepted: Bool
    }

    private(set) var progressWrites: [ProgressWrite] = []
    /// Die reservierten Anforderungsnummern in der Reihenfolge ihrer Reservierung (beim Auslöser, synchron).
    private(set) var reservations: [Int] = []
    func noteReservation(_ request: Int) { reservations.append(request) }
    func noteProgressWrite(request: Int, accepted: Bool) {
        progressWrites.append(ProgressWrite(request: request, accepted: accepted))
    }

    /// Der Weg von „Neu starten“ der Seite (nur Tests).
    private(set) var restartTap: (() -> Void)?
    /// Wie oft der Tipp-Weg der Seite gerufen wurde (Quittung des Tastendrucks, auch für den Prüfstand).
    private(set) var tapCount = 0
    func noteTap() { tapCount += 1 }
    /// Quittung (nur Tests): Ein Ladelauf der Seite ist zu Ende (auch abgebrochen).
    private(set) var loadRunEnds = 0
    func ackLoadRun() { loadRunEnds += 1 }

    func observePage(
        tap: (() -> Void)? = nil, restart: (() -> Void)? = nil, dismissed: @escaping () -> Void, reload: @escaping () -> Void
    ) {
        primaryTap = tap
        restartTap = restart
        playerDismissed = dismissed
        self.reload = reload
    }

    func observeStart(
        _ start: Start, play: @escaping (PlaybackResumePolicy) -> Void,
        openChoice: @escaping () -> (PlaybackResumePolicy) -> Void
    ) {
        self.play = play
        self.openChoice = openChoice
        if starts.last != start { starts.append(start) }
    }

    func noteOpened(item: PlayableItem, policy: PlaybackResumePolicy, titleResume: Bool) {
        opened.append(Opened(streamID: item.streamID, policy: policy, titleResume: titleResume))
    }

    /// Der jüngste Titel-Stern (B-908 P5b-2b): Zustand und Tipp-Weg, wie ein Menü, das seinen Weg hält.
    struct FavoriteFrame {
        let isFavorite: Bool
        let tap: @MainActor () -> Void
    }

    /// Ersetzt die Lesung des Schreib-Öffners **nur für die Auswahl des Sterns** (nur Tests).
    var titleStarGate: (() -> Bool)?
    private(set) var favoriteFrames: [FavoriteFrame] = []
    /// Je Tipp: ob er die Prüfung am Tipp (S-S1) bestand.
    private(set) var favoriteTaps: [Bool] = []
    /// Je abgeschlossenem Schreibvorgang das Ergebnis (Wurf: `favoriteFailures`).
    private(set) var favoriteOutcomes: [TitleFavoriteOutcome] = []
    private(set) var favoriteFailures = 0

    #if DEBUG
    /// Ersetzt den Leser der entfernten Anker (nur Tests).
    var goneReader: TitleFavoriteGoneReader?
    /// Hält die Gone-Lesung an ihrem Anfang an und quittiert ihr Ende (nur Tests).
    let goneGate = DetailTaskGate()
    var goneFreshFetchFails = false
    private(set) var goneRuns: [TitleFavoriteGoneRunResult] = []
    func noteGoneRun(_ result: TitleFavoriteGoneRunResult) { goneRuns.append(result) }
    #endif

    func observeFavorite(isFavorite: Bool, tap: @escaping @MainActor () -> Void) {
        favoriteFrames.append(FavoriteFrame(isFavorite: isFavorite, tap: tap))
    }

    /// Zahl der Zeichnungen, in denen die Filmseite trotz Fassungswahl den Basis-Stern (`DetailFavoriteToggle`) wählte.
    private(set) var baseStarFrames = 0
    func observeBaseStar() { baseStarFrames += 1 }
    /// Der Favoritenzustand, den der sichtbare Basis-Stern jeweils zeigte (P7-4).
    private(set) var baseStates: [Bool] = []
    func observeBaseState(isFavorite: Bool) { baseStates.append(isFavorite) }

    func noteFavoriteTap(accepted: Bool) { favoriteTaps.append(accepted) }
    func noteFavoriteOutcome(_ outcome: TitleFavoriteOutcome) { favoriteOutcomes.append(outcome) }
    func noteFavoriteFailure() { favoriteFailures += 1 }

    func observe(_ presentation: DetailVersionPresentation?, choose: @escaping (DetailVersionChoice) -> Void) {
        if let last = frames.last, last.presentation == presentation { return }
        frames.append(Frame(presentation: presentation, choose: choose))
    }
}

/// **Prüfnaht für einen Task, der an seinem Anfang angehalten werden kann** (nur Tests, B-908 P4d-1; Muster der
/// Serienseiten): So lässt sich der Fall erzwingen, dass er erst nach einem Neuladen oder Wechsel anläuft. Die
/// Quittung (`ends`) kommt am Ende der Operation in der Seite, damit Tests nicht auf feste Wartezeiten bauen.
@MainActor
final class DetailTaskGate {
    var holds = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var ends = 0
    var heldCount: Int { held.count }

    func pass() async {
        guard holds else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func release() {
        holds = false
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }

    func ack() { ends += 1 }
}

/// Die echten Leser der Fassungswahl.
enum DetailVersionReading {
    /// Der Deck-Leser läuft auf einem Hintergrund-Kontext, nie auf dem Hauptakteur.
    static let liveDeck: DetailVersionSwitch.DeckRead = { container, entry, locks, enabled in
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try await repository.titleVersionDeck(entry: entry, locks: locks, userEnabled: enabled)
    }

    /// Der Titelstand-Leser läuft ebenfalls auf einem Hintergrund-Kontext (B-908 P4b).
    static let liveStand: DetailVersionSwitch.StandRead = { container, entry, locks, enabled in
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try await repository.titleStand(entry: entry, locks: locks, userEnabled: enabled)
    }

    /// Der Leser der entfernten Anker läuft ebenfalls auf einem Hintergrund-Kontext (B-908 P6-7b-1).
    static let liveGone: TitleFavoriteGoneReader = { container, deck, locks, enabled in
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try await repository.titleFavoriteGone(deck: deck, locks: locks, userEnabled: enabled)
    }
}

/// **Der Stand, den ein Startdialog beim Öffnen anbot** (B-908 P4b): Besuchsnummer, Stempel und
/// Laufnummer des Standlaufs. Die Bestätigung gilt nur, solange alle drei noch die von jetzt sind — sonst startet der
/// Player beim eigenen Stand (T4), nie mit dem Titelstand eines späteren Laufs.
struct DetailStartOffer: Equatable, Sendable {
    let visit: Int
    let stamp: TitleDeckStamp
    let standRun: Int
}

/// Was den Standlauf einer Seite auslöst (B-908 P4b): der Stempel, das Lese-Tor und ob der Player zu ist. Ein anderer
/// Wert startet einen neuen Lauf; dessen `begin` leert das Fach vor dem ersten `await`.
struct DetailStandTaskKey: Equatable, Sendable {
    let stamp: TitleDeckStamp
    let gateOpen: Bool
    let playerClosed: Bool
}

/// Was den Deck-Lauf einer Seite auslöst: der Stempel (Einstieg dieser Seite, Sperr- und Katalogzähler) und das
/// Lese-Tor. Ein anderer Wert startet einen neuen Lauf; dessen `begin` leert das Fach vor dem ersten `await`.
struct DetailVersionDeckTaskKey: Equatable, Sendable {
    let stamp: TitleDeckStamp
    let gateOpen: Bool
}

/// **Die Fassungswahl der Filmseite** (B-908 P4a-2, Plan §24.3). Jede Seite hat genau ein unveränderliches Ziel
/// (`item`); die Wahl ersetzt die Seite durch die Basisseite der gewählten Fassung (Hülle `MovieDetailEntry`, `.id`
/// je Fassung) und lenkt keine Aktion um. Dieser Teil liest nur das Deck und bietet die Wahl an.
extension MovieDetailScreen {
    /// Das Lese-Tor von jetzt. In Debug-Builds beobachtet die Seite den Schlüssel des Debug-Öffners, damit ein
    /// Schließen Knopf und offenes Menü sofort entfernt (B5); ohne diese Beobachtung zeichnete sich die Seite erst
    /// beim nächsten, anderen Anlass neu.
    var versionGateOpen: Bool {
        #if DEBUG
        _ = observedDebugGate
        #endif
        return TitleGroupingReadGate.snapshot.isOpen
    }

    /// Der Stempel von jetzt — an jeder Stelle frisch gelesen, nie gemerkt.
    var deckStamp: TitleDeckStamp {
        TitleDeckStamp(
            entry: .film(sourceID: source.id, streamID: item.streamID),
            revision: parentalControl.revision, catalogEpoch: parentalControl.catalogEpoch,
            gateGeneration: TitleGroupingReadGate.snapshot.generation
        )
    }

    var deckTaskKey: DetailVersionDeckTaskKey {
        DetailVersionDeckTaskKey(stamp: deckStamp, gateOpen: versionGateOpen)
    }

    /// **Schreibstelle S1.** `begin` steht vor dem ersten `await`: Ab dem Stempelwechsel zeigt das Fach nichts mehr.
    /// Ein geschlossenes Tor liest nie. Ein Lesefehler ist „kein Deck“, nie eine Freigabe; das Seiten-Tor
    /// entscheidet über den Einstieg unabhängig vom Deck.
    func loadDeck() async {
        guard let versionSwitch else { return }
        let stamp = deckStamp
        let run = versionDeck.begin(stamp)
        guard versionGateOpen else { return }
        let locks = parentalControl.lockSnapshot
        let result: TitleVersionDeckResult?
        do {
            result = try await versionSwitch.readDeck(modelContext.container, stamp.entry, locks, true)
        } catch {
            // Ein Fehler (auch ein unsteter Marker) ergibt kein Deck: Die Seite bleibt ohne Knopf, ohne Freigabe.
            result = nil
        }
        // Der Stempel von jetzt, nicht der des Starts: Hat er sich geändert, schreibt `finish` nichts.
        versionDeck.finish(run: run, now: deckStamp, result: result, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun)
    }

    /// **Schreibstelle S-D** (B-908 P4b): Wie `loadDeck` — `begin` vor dem ersten `await`, ein geschlossenes Tor oder
    /// ein offener Player liest nie, und `finish` schreibt nur für den jüngsten, nicht abgebrochenen Lauf unter dem
    /// Stempel von jetzt. Ein Lesefehler ist erledigt ohne Wert: Die Seite zeigt ihren eigenen Stand.
    func loadTitleStand(readsNow: Bool) async {
        guard let versionSwitch else { return }
        let stamp = deckStamp
        let run = titleStand.begin(stamp)
        versionSwitch.pinAutostart(run) // A7: Der erste Standlauf der neuen Seite gehört dem Auftrag.
        defer { versionSwitch.probe?.ackStandRun() }
        guard readsNow, versionGateOpen else { return }
        let interval = TitleStandSignpost.begin("TitleStandPage")
        defer { TitleStandSignpost.end(interval) }
        let locks = parentalControl.lockSnapshot
        let result: TitleStandReading?
        do {
            result = try await versionSwitch.readStand(modelContext.container, stamp.entry, locks, true)
        } catch {
            result = nil
        }
        titleStand.finish(run: run, now: deckStamp, result: result, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun)
    }

    /// Der Stand, den Knopf, Dialog, Restzeit und VoiceOver gemeinsam zeigen (B-908 P4b, T5): der Titelstand unter
    /// gültigem Stempel, sonst — wörtlich wie in der Basis — der eigene Fortschritt.
    var shownResume: WatchProgressSnapshot? {
        guard standApplies, let reading = titleStand.reading(now: deckStamp) else { return resumeSnapshot }
        return TitleStandResolution.shown(reading, own: resumeSnapshot)
    }

    /// Die Darstellung unter dem Stempel von jetzt; ohne Deck, mit geschlossenem Tor oder mit nur einer Fassung `nil`.
    var versionPresentation: DetailVersionPresentation? {
        guard let versionSwitch else { return nil }
        var presentation: DetailVersionPresentation?
        if versionGateOpen, let deck = versionDeck.deck(now: deckStamp) {
            presentation = DetailVersionPresentation.make(
                deck: deck, entryStreamID: versionSwitch.entry.streamID, shownStreamID: item.streamID,
                token: DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: deckStamp)
            )
        }
        versionSwitch.probe?.observe(presentation, choose: chooseVersion)
        return presentation
    }

    /// **Schreibstelle S2, erster Teil:** Der Tipp wird gegen den Stand von jetzt aufgelöst — Besuch, Deck-Lauf,
    /// Stempel, Lese-Tor und Mitgliedschaft im jetzt gezeigten Deck —, ohne `await` bis zur Übergabe an die Hülle.
    func chooseVersion(_ choice: DetailVersionChoice) {
        guard let versionSwitch else { return }
        let stamp = deckStamp
        let deck = versionDeck.deck(now: stamp)
        guard let row = choice.resolve(
            deck: deck,
            current: DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: stamp),
            shownStreamID: item.streamID, gateOpen: TitleGroupingReadGate.snapshot.isOpen
        ), versionSwitch.switchTo(row, versionSwitch.visit), let deck else { return }
        // S-M1: nur im Erfolgszweig von S2, im selben synchronen Zug, mit dem Scope des gerade geprüften Decks.
        VersionRemembering.afterChoice(versionSwitch.remember, container: modelContext.container, deck: deck, chosen: row)
    }

    /// Der Merk-Anspruch lebt in der Hülle (`PlaybackMemoBox`), nicht in der Seite und nicht im Player-Inhalt (A3).
    var memoClaim: PlaybackMemoClaim? {
        get { versionSwitch?.memo.claim }
        nonmutating set { versionSwitch?.memo.claim = newValue }
    }

    /// Der Player ist geschlossen: der Anspruch verfällt, dann wie bisher.
    func playerDismissed() {
        memoClaim = nil
        refreshProgress()
        notePlayerDismissed()
    }

    /// **Der Merk-Anspruch beim Tipp** (B-908 P4e-1, A3): nur mit arbeitender Fassungswahl und offenem Lese-Tor.
    func makeMemoClaim(startItemID: String) -> UUID? {
        guard let versionSwitch, versionGateOpen else { memoClaim = nil; return nil }
        let claim = PlaybackMemoClaim(
            presentation: UUID(), startItemID: startItemID, visit: versionSwitch.visit,
            release: PlaybackMemoRelease(stamp: deckStamp, gate: parentalControl.contentGate), chosenAt: Date()
        )
        memoClaim = claim
        return claim.presentation
    }

    /// **S-M2, synchron:** Der Player meldet den Wiedergabebeginn; gemerkt wird nur, wenn Präsentation, Startfolge,
    /// Besuch, Freigabe, Tor und das Deck von jetzt (die Fassung der Seite, mehr als eine Fassung) noch stimmen.
    func playbackBegan(_ began: PlayableItem, memoID: UUID) {
        guard let versionSwitch else { return }
        let deck = versionDeck.deck(now: deckStamp)
        let shown = deck?.versions.first { $0.streamID == item.streamID }
        let decision = PlaybackMemoRouting.decide(claim: memoClaim, facts: .init(
            memoID: memoID, itemID: began.id, visitIsCurrent: versionSwitch.isCurrentVisit(),
            release: PlaybackMemoRelease(stamp: deckStamp, gate: parentalControl.contentGate),
            deckHoldsShown: (deck?.versions.count ?? 0) > 1 && shown != nil, gateOpen: versionGateOpen
        ))
        guard decision != .ignore, let claim = memoClaim else { return }
        memoClaim = nil // einmaliger Verbrauch
        guard decision == .remember, let deck, let shown else { return }
        VersionRemembering.afterChoice(
            versionSwitch.remember, container: modelContext.container, deck: deck, chosen: shown, at: claim.chosenAt
        )
    }
}
