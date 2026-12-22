import Foundation
import SwiftData
import IPTVModels
import IPTVSync

// B-908 P6-8b (Plan §30.q.1 D „Kartenmenü“, §30.r.5.1 „P6-8b“): Das Kartenmenü der Poster-Raster wirkt auf den **Titel**. Der Menütext, das
// Symbol und die Aktion entscheiden aus derselben Quelle von jetzt wie der Stern (`GridTitleFavorites.resolve`); die Absicht ist der
// gezeigte Zustand („entfernen“, wo der Titel leuchtet, sonst „hinzufügen“). Der einzige neue Schreibaufrufer ist `menuTap`: Er ruft das
// unveränderte `setTitleFavorite` mit einer eigenen Runde. Das Repository bestimmt die Löschmenge beim Schreiben frisch unter seiner Prüfung,
// nie das Raster aus dem gelesenen Stand.

/// **Was das Kartenmenü einer Karte tut:** der Basisweg (heute: die eigene Zeile der Karte umschalten) oder der Titelweg.
enum GridMenu: Equatable {
    /// Keine Betriebsart, keine Kennung, keine geltende Lesung, Live oder die eigene Zeile außerhalb der Titel (F-7): wörtlich der heutige
    /// Weg. `removes` ist, ob die Karte eine eigene Zeile hat (Text „Aus Favoriten entfernen“).
    case base(removes: Bool, visit: Int? = nil)
    /// Der Titel der Karte, mit allem, unter dem dieser Zustand gezeigt wurde.
    case title(GridMenuTarget)

    var isTitleWide: Bool {
        if case .title = self { return true }
        return false
    }

    /// Der Besuch des Rasters, in dem das Menü gebaut wurde.
    var visit: Int? {
        switch self {
        case .base(_, let visit): visit
        case .title(let target): target.visit
        }
    }

    /// Zeigt das Menü „Aus Favoriten entfernen“?
    var removes: Bool {
        switch self {
        case .base(let removes, _): removes
        case .title(let target): target.removes
        }
    }
}

/// **Der gezeigte Titelzustand einer Karte samt dem Auftrag, unter dem er entschieden wurde.** Zwei Ziele sind gleich, wenn die Entscheidung
/// von jetzt dieselbe ist: derselbe Titel und dieselbe Form, derselbe gezeigte Zustand, dieselben Schlüssel der gehaltenen Werte (Auslöser,
/// Schreib-Tor, Sperrzähler, Favoriten-Signatur, Ausblendungs-Tick), dieselbe Generation und dieselbe Marke.
struct GridMenuTarget: Equatable {
    let card: GridCard
    let identity: TitleListIdentity
    /// Der gezeigte Zustand: `true` heißt „Aus Favoriten entfernen“ (Absicht `.off`), sonst „Zu Favoriten hinzufügen“ (`.on`).
    let removes: Bool
    let titlesKey: GridTitlesKey
    let cardsKey: GridCardsKey
    /// Katalog-Generation und Ausblendungsmarke der gehaltenen Lesung.
    let generation: UUID?
    let mark: Set<HiddenGroupKey>
    /// Der Besuch des Rasters, in dem das Menü gebaut wurde (`nil`: nicht sichtbar; so gebaut gilt die Aktion nie).
    let visit: Int?
    /// P7-4: die Wechsel-Epoche des Nutzerschalters zum Zeitpunkt der Anzeige. Sie gehört zur Entscheidung: Wechselt der Schalter (auch Aus
    /// und An), ist die Entscheidung von jetzt eine andere, der Tipp scheitert vor der Runde und nach dem Deck-Abruf, und das Ticket
    /// trägt genau diese gezeigte Epoche.
    var userGeneration: UInt64 = TitleGroupingUserSetting.generation

    /// Der Ursprung des Tickets: die Karte selbst, in ihrer Form (Film, Xtream-Serie oder Verzeichniszeile).
    var origin: TitleEntryRef {
        switch card {
        case .stream(let streamID):
            return Self.entry(streamID: streamID, identity: identity)
        case .directory(let ref):
            return .directory(ref)
        }
    }

    /// Der Ursprung einer Stream-Karte (Film oder Xtream-Serie).
    static func entry(streamID: String, identity: TitleListIdentity) -> TitleEntryRef {
        identity.kind == .vod
            ? .film(sourceID: identity.sourceID, streamID: streamID)
            : .series(sourceID: identity.sourceID, streamID: streamID)
    }

    var intent: TitleFavoriteTicket.Intent { removes ? .off : .on }
}

/// **Die Erfassung eines Menü-Tipps** (beim Tipp gelesen, danach nur noch getragen).
struct GridMenuStamp: Sendable {
    let rounds: TitleFavoriteRounds
    let round: TitleFavoriteRounds.Round
    let lockBox: ContentLockSnapshotBox
    let lockRevision: UInt64
    let gateGeneration: Int
    let resetEpoch: UInt64
}

/// Die Hände eines Menü-Tipps: alles, was er außerhalb seiner Entscheidung braucht. Die Raster bauen sie; Tests ersetzen einzelne.
struct GridMenuHands {
    /// Die Entscheidung der Karte **von jetzt**, synchron und frisch (Favoriten aus dem Speicher, Lauf von jetzt): dieselbe Funktion wie der
    /// Menütext. `nil`: Die Karte ist nicht mehr im Raster oder die Favoriten sind nicht lesbar.
    var decide: @MainActor () -> GridMenu?
    /// Die Ausblendungsmarke von jetzt; `nil` bei Abruffehler (nie „leere Menge“).
    var mark: @MainActor () -> Set<HiddenGroupKey>?
    var locks: @MainActor () -> ContentLockSnapshot
    var userEnabled: @MainActor () -> Bool
    /// Die Erfassung des Tipps, **synchron beim Tipp und vor dem `await`**: eigene Runde, Sperrkiste samt Zähler, Schreib-Tor-Generation und
    /// Reset-Epoche. An der Schreibstelle wird nie neu erfasst; das Repository vergleicht diese Werte mit dem Stand von dann.
    var stamp: @MainActor () -> GridMenuStamp
    /// Das Deck der Karte auf einem Hintergrund-Repository: ein Deck in der Form der Karte, `nil` ohne Deck, oder ein Lesefehler.
    var deck: (GridCard, TitleListIdentity, ContentLockSnapshot, Bool) async -> Result<TitleFavoriteDeck?, any Error>
    var ticket: @MainActor (GridMenuTarget, TitleFavoriteDeck, GridMenuStamp) -> TitleFavoriteTicket
    var write: (TitleFavoriteTicket) async throws -> TitleFavoriteOutcome
}

/// Die Hände des Basisweg-Tipps: der Besuch von jetzt samt seinem `Sendable`-Wert und das **Setzen** der eigenen Zeile (idempotent, unter dem
/// Schreib-Tor, mit dem Annahmepunkt als Parameter).
struct GridBaseHands {
    var visit: @MainActor () -> Int?
    var token: GridVisitToken
    var set: (_ favorite: Bool, _ accept: @escaping @Sendable () -> Bool) async throws -> FavoriteRepository.SetOutcome
}

extension GridTitleFavorites {
    /// Warum ein Menü-Tipp nichts geschrieben hat.
    enum MenuRejection: Equatable {
        /// Die Entscheidung von jetzt weicht von der gezeigten ab (Erfassung, Schlüssel, Karte, Favoriten, Basisweg).
        case state
        case cancelled
        /// Die Ausblendungsmarke weicht ab oder ist nicht lesbar.
        case mark
        /// Kein Deck, Lesefehler, andere Kennung, andere Form, andere Generation oder die Karte nicht im Deck.
        case deck
        /// `setTitleFavorite` warf einen Fehler.
        case writeFailed
    }

    enum MenuOutcome: Equatable {
        /// Das Repository hat entschieden (auch eine Ablehnung des Repositorys steht hier).
        case written(TitleFavoriteOutcome)
        case rejected(MenuRejection)
    }

    /// **Der Tipp auf „Aus Favoriten entfernen“ bzw. „Zu Favoriten hinzufügen“ im Titelweg.** Reihenfolge:
    /// 1. Vor dem `await`: Die Entscheidung von jetzt muss die gezeigte sein (eine gemerkte alte Menüaktion wirkt nie unter einem neuen
    ///    Stand). Dann entsteht die Erfassung des Tipps (eigene Runde, Sperrzähler, Schreib-Tor-Generation, Reset-Epoche).
    /// 2. Das Deck der Karte im Hintergrund.
    /// 3. **Erste Anweisung nach dem `await`:** Abbruch, Erfassung und Karte (die Entscheidung von jetzt gleicht der gezeigten), Marke, dann
    ///    das Deck (gleiche Kennung, gleiche Form, gleiche Generation, die Karte im Deck). Jede Ablehnung schreibt nichts.
    /// 4. Das Ticket trägt die Erfassung **des Tipps** (nie neu erfasst); `setTitleFavorite` vergleicht sie mit dem Stand von dann und bestimmt
    ///    die Löschmenge beim Schreiben frisch.
    static func menuTap(_ shown: GridMenuTarget, hands: GridMenuHands) async -> MenuOutcome {
        // Ohne Besuch steht die Ablehnung fest; die frische Entscheidung (Favoriten-Lesung) entfällt dann wie bisher.
        guard shown.visit != nil else { return stateRejection(shown, now: nil, stage: .beforeDeck) }
        let before = hands.decide()
        guard before == .title(shown) else { return stateRejection(shown, now: before, stage: .beforeDeck) }
        let stamp = hands.stamp()
        let result = await hands.deck(shown.card, shown.identity, hands.locks(), hands.userEnabled())
        if Task.isCancelled { return .rejected(.cancelled) }
        let after = hands.decide()
        guard after == .title(shown) else { return stateRejection(shown, now: after, stage: .afterDeck) }
        guard let mark = hands.mark(), mark == shown.mark else { return .rejected(.mark) }
        guard case .success(let found) = result, let deck = found, matches(deck, shown) else { return .rejected(.deck) }
        let ticket = hands.ticket(shown, deck, stamp)
        do {
            return .written(try await hands.write(ticket))
        } catch {
            // Protokolliert nur Aktion, Fehlertyp, Domain und Code; keine Titel, Kennungen oder Anker.
            logQuietFailure(error, "GridTitleFavorites.menuTap")
            return .rejected(.writeFailed)
        }
    }

    /// **Der Tipp im Basisweg** (eigene Zeile der Karte). Das Menü hat „entfernen“ (`removes`) oder „hinzufügen“ beschriftet; **gesetzt** wird
    /// genau dieser Zustand der eigenen Zeile (`favorite: !removes`), idempotent und unter dem Schreib-Tor des Repositorys: Ist er schon
    /// erreicht (anderswo entfernt, überlappender zweiter Tipp), schreibt nichts. Den **Annahmepunkt** fragt das Repository unter dem Tor: Der
    /// Auftrag gilt nur im Besuch, in dem das Menü gebaut wurde, und nur ohne Abbruch; sonst `.declined`, nichts geschrieben.
    static func baseTap(removes: Bool, visit: Int?, hands: GridBaseHands) async -> MenuOutcome {
        guard visit != nil, hands.visit() == visit else { return .rejected(.state) }
        let token = hands.token
        let accept: @Sendable () -> Bool = { !Task.isCancelled && token.current == visit }
        do {
            switch try await hands.set(!removes, accept) {
            case .applied: return .written(.applied)
            case .unchanged: return .written(.unchanged)
            case .declined: return .rejected(Task.isCancelled ? .cancelled : .state)
            }
        } catch is CancellationError {
            return .rejected(.cancelled)
        } catch {
            logQuietFailure(error, "GridTitleFavorites.baseTap")
            return .rejected(.writeFailed)
        }
    }

    /// Die Ablehnung „Entscheidung weicht ab“; in Debug-Builds meldet die Prüfnaht dazu, an welcher Prüfung und in welchen Feldern.
    private static func stateRejection(_ shown: GridMenuTarget, now: GridMenu?, stage: MenuStateStage) -> MenuOutcome {
        #if DEBUG
        GridTitleFavoritesProbe.hooks[shown.identity.sourceID]?.menuStateRejected?(stage, stateDifference(shown, now: now))
        #endif
        return .rejected(.state)
    }

    /// An welcher Prüfung ein Tipp an der Entscheidung von jetzt scheiterte.
    enum MenuStateStage: String, Sendable {
        /// Vor dem Deck-Abruf (die gemerkte Menüaktion war schon beim Tipp überholt).
        case beforeDeck
        /// Erste Anweisung nach dem Deck-Abruf (der Stand wechselte während des Abrufs).
        case afterDeck
    }

    #if DEBUG
    /// Die Namen der Felder, in denen die Entscheidung von jetzt von der gezeigten abweicht (nur Feldnamen, keine Werte).
    static func stateDifference(_ shown: GridMenuTarget, now: GridMenu?) -> [String] {
        guard shown.visit != nil else { return ["visit=nil"] }
        switch now {
        case nil: return ["keine Entscheidung"]
        case .base: return ["Basisweg"]
        case .title(let current):
            let checks: [(String, Bool)] = [
                ("card", current.card == shown.card), ("identity", current.identity == shown.identity),
                ("removes", current.removes == shown.removes), ("titlesKey.basis", current.titlesKey.basis == shown.titlesKey.basis),
                ("titlesKey.favorites", current.titlesKey.favorites == shown.titlesKey.favorites),
                ("titlesKey.hiddenTick", current.titlesKey.hiddenTick == shown.titlesKey.hiddenTick),
                ("cardsKey", current.cardsKey == shown.cardsKey), ("generation", current.generation == shown.generation),
                ("mark", current.mark == shown.mark), ("visit", current.visit == shown.visit),
                ("userGeneration", current.userGeneration == shown.userGeneration)
            ]
            return checks.filter { !$0.1 }.map(\.0)
        }
    }
    #endif

    /// Das Deck gehört zur Karte: gleiche Quelle, Art, Kennung, Form und Generation, und die Karte steht darin.
    private static func matches(_ deck: TitleFavoriteDeck, _ shown: GridMenuTarget) -> Bool {
        switch (deck, shown.card) {
        case (.stream, .stream), (.directory, .directory): break
        default: return false
        }
        return deck.sourceID == shown.identity.sourceID && deck.kind == shown.identity.kind
            && deck.titleKey == shown.identity.titleKey && deck.generation == shown.generation
            && deck.contains(shown.origin)
    }

    /// Das echte Deck der Karte auf einem Hintergrund-Repository, in der Form der Karte. Ein Deck gibt es nur frei und gelistet; sonst `nil`.
    static func liveDeck(
        _ card: GridCard, identity: TitleListIdentity, locks: ContentLockSnapshot, userEnabled: Bool, container: ModelContainer
    ) async -> Result<TitleFavoriteDeck?, any Error> {
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        do {
            switch card {
            case .stream(let streamID):
                let entry = GridMenuTarget.entry(streamID: streamID, identity: identity)
                let result = try await repository.titleVersionDeck(entry: entry, locks: locks, userEnabled: userEnabled)
                return .success(result.deck.map(TitleFavoriteDeck.stream))
            case .directory(let ref):
                let result = try await repository.seriesDirectoryDeck(
                    entry: ref, titleKey: identity.titleKey, locks: locks, userEnabled: userEnabled
                )
                return .success(result.deck.map(TitleFavoriteDeck.directory))
            }
        } catch {
            return .failure(error)
        }
    }
}

extension GridTitleFavoritesModel {
    /// **Der Menü-Tipp des Rasters:** `menuTap` und danach der Ladezähler, wenn nichts oder nicht alles geschrieben wurde (Ablehnung,
    /// Repository-Ablehnung, `.unchanged`): Die Seite liest ausdrücklich neu. Ein Abbruch setzt nichts, ein Erfolg kommt über die
    /// Favoriten-Signatur.
    @discardableResult
    func menuTap(_ shown: GridMenuTarget, hands: GridMenuHands) async -> GridTitleFavorites.MenuOutcome {
        let outcome = await GridTitleFavorites.menuTap(shown, hands: hands)
        switch outcome {
        case .written(.applied), .rejected(.cancelled): break
        default: if shown.visit == visit { noteMenuNotApplied() }
        }
        #if DEBUG
        GridTitleFavoritesProbe.hooks[shown.identity.sourceID]?.menuDone?(outcome)
        #endif
        return outcome
    }

    /// Der Basisweg-Tipp mit Ladezähler bei jeder Ablehnung (Abbruch ausgenommen); Quittung für die Prüfnaht.
    @discardableResult
    func baseTap(sourceID: UUID, removes: Bool, visit: Int?, hands: GridBaseHands) async -> GridTitleFavorites.MenuOutcome {
        var hands = hands
        #if DEBUG
        let write = hands.set
        hands.set = { favorite, accept in
            await GridTitleFavoritesProbe.hooks[sourceID]?.baseRead?()
            return try await write(favorite, accept)
        }
        #endif
        let outcome = await GridTitleFavorites.baseTap(removes: removes, visit: visit, hands: hands)
        // Ein Neulesen nur für den Besuch, dem der Tipp gehörte; ein Abbruch (Verlassen) setzt nichts.
        switch outcome {
        case .written(.applied), .rejected(.cancelled): break
        default: if visit == self.visit { noteMenuNotApplied() }
        }
        #if DEBUG
        GridTitleFavoritesProbe.hooks[sourceID]?.menuDone?(outcome)
        #endif
        return outcome
    }

    /// Die Hände eines Menü-Tipps für `input`: die frische Entscheidung der Fläche (`decide`), Marke, Sperrstand, Runde und der echte Weg
    /// über Deck-Leser und Repository.
    func menuHands(
        input: GridTitleFavoritesInput, context: ModelContext, parental: ParentalControlModel,
        decide: @escaping @MainActor () -> GridMenu?
    ) -> GridMenuHands {
        let (modelContainer, sourceID) = (context.container, input.sourceID)
        let rounds = rounds
        return GridMenuHands(
            decide: decide,
            mark: { Self.freshMark(sourceID: sourceID, in: context) },
            locks: { parental.lockEpoch.snapshot },
            userEnabled: { TitleGroupingUserSetting.isEnabled() },
            stamp: {
                let gate = TitleGroupingReleaseGate.snapshot
                let box = parental.snapshotBox
                return GridMenuStamp(
                    rounds: rounds, round: rounds.begin(), lockBox: box, lockRevision: box.reading.revision,
                    gateGeneration: gate.generation, resetEpoch: ActivityQuiesce.current.epoch
                )
            },
            deck: { card, identity, locks, enabled in
                #if DEBUG
                if let hook = GridTitleFavoritesProbe.hooks[sourceID]?.deckRead, let replaced = await hook(card) { return replaced }
                #endif
                return await GridTitleFavorites.liveDeck(card, identity: identity, locks: locks, userEnabled: enabled, container: modelContainer)
            },
            ticket: { shown, deck, stamp in
                TitleFavoriteTicket(
                    origin: shown.origin, titleKey: shown.identity.titleKey, deckGeneration: deck.generation, intent: shown.intent,
                    lockBox: stamp.lockBox, lockRevision: stamp.lockRevision, gateGeneration: stamp.gateGeneration,
                    resetEpoch: stamp.resetEpoch, rounds: stamp.rounds, round: stamp.round,
                    userGeneration: shown.userGeneration
                )
            },
            write: { ticket in try await FavoriteRepository.make(modelContainer: modelContainer).setTitleFavorite(ticket) }
        )
    }
}
