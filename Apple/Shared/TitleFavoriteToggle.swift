import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

// MARK: - TitleFavoriteToggle

/// Was die Seite dem Stern beim Tipp als „jetzt“ gibt: das Deck unter dem Stempel von jetzt (in der Form ihrer Seite),
/// das Token der Darstellung von jetzt und die Sperrkiste. Die Seite liest es frisch (nie gemerkt) und synchron.
struct TitleFavoriteNow {
    let deck: TitleFavoriteDeck
    let token: DetailVersionToken
    let lockBox: ContentLockSnapshotBox
}

/// **Die fünf Meldungen des Titel-Sterns an eine Prüfnaht** (B-908 P5b-3b): Film, Xtream- und M3U-Seite melden gleich.
/// `DetailVersionProbe` erfüllt das Protokoll unverändert; die Serienseiten halten je einen `TitleFavoriteRecorder`.
@MainActor
protocol TitleFavoriteObserving: AnyObject {
    func observeFavorite(isFavorite: Bool, tap: @escaping @MainActor () -> Void)
    func observeBaseStar()
    /// Der Favoritenzustand, den der sichtbare Basis-Stern zeigt (P7-4).
    func observeBaseState(isFavorite: Bool)
    func noteFavoriteTap(accepted: Bool)
    func noteFavoriteOutcome(_ outcome: TitleFavoriteOutcome)
    func noteFavoriteFailure()
    #if DEBUG
    /// Ersetzt den Leser der entfernten Anker, hält die Lesung an ihrem Anfang an und quittiert ihr Ende (nur Tests, P6-7b-1).
    var goneReader: TitleFavoriteGoneReader? { get }
    var goneGate: DetailTaskGate { get }
    /// Lässt die frische Zeilenlesung der Gegenprüfung scheitern (nur Tests).
    var goneFreshFetchFails: Bool { get }
    func noteGoneRun(_ result: TitleFavoriteGoneRunResult)
    #endif
}

extension DetailVersionProbe: TitleFavoriteObserving {}

/// **Die Prüfnaht des Titel-Sterns einer Serienseite** (nur Tests; B-908 P5b-3b): dieselben Felder wie die Film-Prüfnaht.
@MainActor
final class TitleFavoriteRecorder: TitleFavoriteObserving {
    struct Frame {
        let isFavorite: Bool
        let tap: @MainActor () -> Void
    }

    /// Ersetzt die Lesung des Schreib-Öffners **nur für die Auswahl des Sterns** (nur Tests).
    var titleStarGate: (() -> Bool)?
    private(set) var favoriteFrames: [Frame] = []
    private(set) var favoriteTaps: [Bool] = []
    private(set) var favoriteOutcomes: [TitleFavoriteOutcome] = []
    private(set) var favoriteFailures = 0
    private(set) var baseStarFrames = 0

    func observeFavorite(isFavorite: Bool, tap: @escaping @MainActor () -> Void) {
        favoriteFrames.append(Frame(isFavorite: isFavorite, tap: tap))
    }

    func observeBaseStar() { baseStarFrames += 1 }
    private(set) var baseStates: [Bool] = []
    func observeBaseState(isFavorite: Bool) { baseStates.append(isFavorite) }
    func noteFavoriteTap(accepted: Bool) { favoriteTaps.append(accepted) }
    func noteFavoriteOutcome(_ outcome: TitleFavoriteOutcome) { favoriteOutcomes.append(outcome) }
    func noteFavoriteFailure() { favoriteFailures += 1 }

    #if DEBUG
    var goneReader: TitleFavoriteGoneReader?
    let goneGate = DetailTaskGate()
    var goneFreshFetchFails = false
    private(set) var goneRuns: [TitleFavoriteGoneRunResult] = []
    func noteGoneRun(_ result: TitleFavoriteGoneRunResult) { goneRuns.append(result) }
    #endif
}

/// **Die Geste des Titel-Sterns (S-S1) — ihr einziger Ort** (B-908 P5b-3b): Film-, Xtream- und M3U-Stern rufen genau diese
/// Funktion. Sie liest synchron: erst „jetzt“ von der Seite, dann das Token der gezeigten Darstellung gegen das von jetzt,
/// dann die Absicht, dann das Ticket mit einer neuen Runde — und **erst danach** startet der Task. Das Repository
/// entsteht im Task und liest vor dem Tor nichts. Ein Tipp auf einer veralteten Darstellung schreibt nichts und setzt nichts.
enum TitleFavoriteGesture {
    @MainActor
    // swiftlint:disable:next function_parameter_count
    static func fire(
        token: DetailVersionToken, origin: TitleEntryRef, now: @MainActor () -> TitleFavoriteNow?,
        candidates: [FavoriteChannel], gone: TitleFavoriteGone = .none, rounds: TitleFavoriteRounds, container: ModelContainer,
        probe: (any TitleFavoriteObserving)?, switchGeneration: UInt64
    ) {
        guard let current = now(), current.token == token else {
            probe?.noteFavoriteTap(accepted: false)
            return
        }
        // P7-4: Eine Aktion, die unter einer älteren Wechsel-Epoche des Nutzerschalters gebaut wurde, eröffnet keine Runde.
        guard TitleGroupingUserSetting.isEnabled(), switchGeneration == TitleGroupingUserSetting.generation else {
            probe?.noteFavoriteTap(accepted: false)
            return
        }
        // Die Menge gilt nur für das Deck von jetzt (Kennung, Generation): Das prüft die Regel selbst (`members(rows:deck:gone:)`).
        let members = TitleFavoriteMembership.members(rows: candidates, deck: current.deck, gone: gone)
        let gate = TitleGroupingReleaseGate.snapshot
        let box = current.lockBox
        let ticket = TitleFavoriteTicket(
            origin: origin, titleKey: current.deck.titleKey,
            deckGeneration: current.deck.generation, intent: members.isEmpty ? .on : .off,
            lockBox: box, lockRevision: box.reading.revision, gateGeneration: gate.generation,
            resetEpoch: ActivityQuiesce.current.epoch, rounds: rounds, round: rounds.begin(), userGeneration: switchGeneration
        )
        probe?.noteFavoriteTap(accepted: true)
        Task {
            do {
                let outcome = try await FavoriteRepository.make(modelContainer: container).setTitleFavorite(ticket)
                probe?.noteFavoriteOutcome(outcome)
            } catch {
                // Protokolliert nur Aktion, Fehlertyp, Domain und Code; keine Titel, Kennungen oder Anker.
                logQuietFailure(error, "TitleFavoriteToggle.tap")
                probe?.noteFavoriteFailure()
            }
        }
    }
}

/// **Der Titel-Stern** (B-908 P5b-2b Film, P5b-3b Serien, Plan §29.17.3): Der Stern gilt für den **Titel**, nicht für eine
/// Fassung. Gefüllt ist er, wenn irgendeine Mitgliedszeile des freien Decks existiert (`TitleFavoriteMembership`, dieselbe
/// Regel wie im Repository). Der Tipp ist eine **Absicht** („setzen“ oder „entfernen“, aus den Mitgliedern von jetzt),
/// kein Umschalten; die Prüfung am Tipp liegt in `TitleFavoriteGesture`.
///
/// Dieselbe Optik und dieselben Texte wie `DetailFavoriteToggle` (keine neuen Texte). Die Datei kompiliert für beide
/// Plattformen; der Apple-TV-Zweig (`.tvRoundButton`) hat seit P5b-3c keinen Aufrufer: Die Knopfreihe nutzt `TitleFavoriteSlot`
/// (eine Ansicht mit stabiler Identität, damit der Fokus bleibt).
struct TitleFavoriteToggle: View {
    let deck: TitleFavoriteDeck
    /// Das Token der Darstellung, unter der dieser Stern gebaut wurde.
    let token: DetailVersionToken
    /// Der Ursprung: die gezeigte Fassung der Seite (Film-Stream, Xtream-Serie oder Verzeichniszeile), nie eine Folge.
    let origin: TitleEntryRef
    let now: @MainActor () -> TitleFavoriteNow?
    let rounds: TitleFavoriteRounds
    /// Die Menge der entfernten Anker, die für dieses Deck gilt (B-908 P6-7b-1); sonst `.none`.
    var gone: TitleFavoriteGone = .none
    var style: DetailFavoriteToggle.Style = .star
    /// Prüfnaht (nur Tests), in der App `nil`.
    var probe: (any TitleFavoriteObserving)?
    /// Alle Favoritenzeilen von Quelle und Art (kein Kennungsprädikat); die Regel wählt (`TitleFavoriteMembership`).
    let candidates: [FavoriteChannel]

    @Environment(\.modelContext) private var modelContext
    /// P7-4: die Wechsel-Epoche des Nutzerschalters beim Bauen dieses Sterns; der Tipp trägt sie bis zur Annahme.
    private let switchGeneration = TitleGroupingUserSetting.generation

    init(
        deck: TitleFavoriteDeck, token: DetailVersionToken, origin: TitleEntryRef, now: @escaping @MainActor () -> TitleFavoriteNow?,
        rounds: TitleFavoriteRounds, candidates: [FavoriteChannel], gone: TitleFavoriteGone = .none,
        style: DetailFavoriteToggle.Style = .star, probe: (any TitleFavoriteObserving)? = nil
    ) {
        self.deck = deck
        self.token = token
        self.origin = origin
        self.now = now
        self.rounds = rounds
        self.candidates = candidates
        self.gone = gone
        self.style = style
        self.probe = probe
    }

    private var isFavorite: Bool { TitleFavoriteMembership.isFavorite(rows: candidates, deck: deck, gone: gone) }

    @ViewBuilder
    var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = probe?.observeFavorite(isFavorite: isFavorite, tap: tap)
        switch style {
        case .star: starButton
        case .tvRoundButton: tvRoundButton
        }
    }

    private var starButton: some View {
        Button(action: tap) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? .yellow : .primary)
        }
        .accessibilityLabel(Text(axLabel))
    }

    @ViewBuilder
    private var tvRoundButton: some View {
        #if os(tvOS)
        Button(action: tap) {
            Image(systemName: isFavorite ? "star.fill" : "star")
        }
        .buttonStyle(.leinwandSecondary(controls: .tv))
        .accessibilityLabel(Text(axLabel))
        #else
        starButton
        #endif
    }

    private var axLabel: LocalizedStringKey {
        isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen"
    }

    @MainActor
    private func tap() {
        TitleFavoriteGesture.fire(
            token: token, origin: origin, now: now, candidates: candidates, gone: gone, rounds: rounds,
            container: modelContext.container, probe: probe, switchGeneration: switchGeneration
        )
    }
}

// MARK: - Auswahl auf der Filmseite

extension MovieDetailScreen {
    /// **Welcher Stern in der Leiste steht.** Der Stern-Wirt (`TitleFavoriteStar`) mit offenem Schreib-Gate (Prüfnaht
    /// `DetailVersionSwitch.titleStarGate`), eingeschaltetem Nutzerschalter, offenem Lese-Tor und Deck unter dem Stempel von
    /// jetzt; er zeigt den Titel-Stern bei Fassungsdarstellung **oder** geltender Menge entfernter Fassungen. Sonst — und im
    /// Einzel-Fall ohne Gone — **wörtlich** der heutige `DetailFavoriteToggle`, ohne zusätzliche Lesung. Die Auswahl steuert nur
    /// die Anzeige; Repository und Trichter prüfen weiter das echte Gate.
    @ViewBuilder
    var favoriteStar: some View {
        if let versionSwitch, versionSwitch.titleStarGate(), TitleGroupingUserSetting.isEnabled(), versionGateOpen,
           let deck = versionDeck.deck(now: deckStamp) {
            TitleFavoriteStar(
                deck: .stream(deck), token: titleFavoriteToken(versionSwitch),
                origin: .film(sourceID: source.id, streamID: item.streamID), offersChoice: versionPresentation != nil,
                now: titleFavoriteNow, rounds: versionSwitch.favoriteRounds, probe: versionSwitch.probe,
                readGone: TitleFavoriteGoneSeam.reader(versionSwitch.readGone, probe: versionSwitch.probe)
            ) { baseFavoriteStar }
        } else {
            baseFavoriteStar
        }
    }

    /// Der heutige Stern der Fassung: meldet den Rückfall an die Prüfnaht.
    @ViewBuilder
    private var baseFavoriteStar: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = versionSwitch?.probe?.observeBaseStar()
        DetailFavoriteToggle(channelStreamID: item.streamID, sourceID: source.id, kind: item.kind, probe: versionSwitch?.probe)
    }

    /// **Das Token des Sterns** unter dem Stempel von jetzt — eine Quelle für Anzeige und Tipp: Die Gleichheit, auf der `finish` und
    /// `fire` beruhen, ist so Konstruktion statt Absprache. Es gleicht dem Token der Darstellung.
    private func titleFavoriteToken(_ versionSwitch: DetailVersionSwitch) -> DetailVersionToken {
        DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: deckStamp)
    }

    /// Der Stand von jetzt für den Tipp: Deck und Token unter dem Stempel von jetzt, nur bei offenem Lese-Tor und **nur
    /// im lebenden Besuch**. Die Besuchsnummer im Token stammt aus der Kopie dieser Seite; nach einem Fassungswechsel im
    /// selben Hauptakteur-Zug ist sie noch die alte. Erst `isCurrentVisit()` fragt die Hülle, sonst eröffnete die Aktion
    /// der alten Fassung nach `retire()` eine neue, gültige Runde.
    @MainActor
    private func titleFavoriteNow() -> TitleFavoriteNow? {
        guard let versionSwitch, versionSwitch.isCurrentVisit(), versionSwitch.entryLives(),
              TitleGroupingReadGate.snapshot.isOpen else { return nil }
        let stamp = deckStamp
        guard let deck = versionDeck.deck(now: stamp) else { return nil }
        return TitleFavoriteNow(deck: .stream(deck), token: titleFavoriteToken(versionSwitch), lockBox: parentalControl.snapshotBox)
    }
}

#if os(tvOS)
extension MovieDetailScreen {
    /// Der Wert für den Stern-Platz der Apple-TV-Knopfreihe (B-908 P5b-3c): nur mit arbeitender Hülle, offener Auswahl-Naht und
    /// eingeschaltetem Nutzerschalter, **unabhängig vom Deck** (es kommt und geht in `current`); sonst `nil` (heutiger Stern).
    var tvTitleFavorite: TVTitleFavorite? {
        guard let versionSwitch, versionSwitch.titleStarGate(), TitleGroupingUserSetting.isEnabled() else { return nil }
        return TVTitleFavorite(
            base: .channel(streamID: item.streamID, sourceID: source.id, kind: item.kind),
            current: { versionPresentation != nil ? titleFavoriteCurrent(versionSwitch) : nil },
            now: titleFavoriteNow, alive: { versionSwitch.isCurrentVisit() && versionSwitch.entryLives() },
            rounds: versionSwitch.favoriteRounds, probe: versionSwitch.probe,
            single: { titleFavoriteCurrent(versionSwitch) },
            readGone: TitleFavoriteGoneSeam.reader(versionSwitch.readGone, probe: versionSwitch.probe)
        )
    }

    /// **Das Deck für den Platz, in einem Baustein:** Deck unter dem Stempel von jetzt bei offenem Lese-Tor, mit dem Token des Sterns
    /// (`titleFavoriteToken`) und dem Ursprung der Seite. `current` (Fassungsdarstellung) und `single` (Einzel-Fall) geben es beide
    /// von hier weiter; sie unterscheiden sich nur darin, ob die Seite eine Darstellung zeigt.
    private func titleFavoriteCurrent(_ versionSwitch: DetailVersionSwitch) -> TVTitleFavorite.Current? {
        guard versionGateOpen, let deck = versionDeck.deck(now: deckStamp) else { return nil }
        return TVTitleFavorite.Current(
            deck: .stream(deck), token: titleFavoriteToken(versionSwitch), origin: .film(sourceID: source.id, streamID: item.streamID)
        )
    }
}
#endif
