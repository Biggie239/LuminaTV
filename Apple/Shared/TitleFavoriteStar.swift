import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

// MARK: - Naht

/// Welcher Leser die entfernten Anker liest: der der Hülle, in Tests der der Prüfnaht (nur DEBUG).
@MainActor
enum TitleFavoriteGoneSeam {
    static func reader(_ live: @escaping TitleFavoriteGoneReader, probe: (any TitleFavoriteObserving)?) -> TitleFavoriteGoneReader {
        #if DEBUG
        if let replaced = probe?.goneReader { return replaced }
        #endif
        return live
    }
}

// MARK: - TitleFavoriteStar

/// **Der Stern-Wirt der Leiste (iPhone, iPad)** (B-908 P6-7b-1, Plan §30.q.1 B): Er hält alle Favoritenzeilen von Quelle und
/// Art (`@Query`, kein Kennungsprädikat), liest — **nur wenn eine Zeile außerhalb des Decks die Kennung des Titels trägt** —
/// die Menge der entfernten Fassungen und zeigt den Titel-Stern, wenn die Seite eine Fassungsdarstellung hat **oder** die
/// Menge für dieses Deck gilt. Sonst steht wörtlich der Basis-Stern der Seite (`base`).
///
/// - **Der Lauf** hängt am Schlüssel (`TitleFavoriteGoneKey`): Token (Besuch, Deck-Lauf, Stempel mit Sperrzähler), Generation,
///   Kennung, Signatur der fremden Zeilen, Nutzerschalter, Schreib-Tor-Generation. Jede Änderung startet einen neuen Lauf;
///   `begin` leert das Fach vor dem ersten `await`.
/// - **Übernahme** (`finish`): erste Anweisung nach dem `await`, gegen einen frisch gebauten Schlüssel (Token von jetzt,
///   Zeilen frisch aus dem Speicher). Ein Lesefehler lässt nur den eigenen Stand (`.none`).
/// - **Anzeige** (`applies`): Die Menge gilt nur beim ganzen gleichen Schlüssel. Nachleuchten ist zweistufig: erst Deck, dann
///   Menge (erwartetes Verhalten, `Design.md`).
struct TitleFavoriteStar<Base: View>: View {
    let deck: TitleFavoriteDeck
    let token: DetailVersionToken
    let origin: TitleEntryRef
    /// Ob die Seite eine Fassungsdarstellung (mindestens zwei freie Fassungen) zeigt.
    let offersChoice: Bool
    let now: @MainActor () -> TitleFavoriteNow?
    let rounds: TitleFavoriteRounds
    var probe: (any TitleFavoriteObserving)?
    let readGone: TitleFavoriteGoneReader
    @ViewBuilder let base: () -> Base

    @Environment(\.modelContext) private var modelContext
    @Query private var rows: [FavoriteChannel]
    @State private var hold = TitleFavoriteGoneHold()

    init(
        deck: TitleFavoriteDeck, token: DetailVersionToken, origin: TitleEntryRef, offersChoice: Bool,
        now: @escaping @MainActor () -> TitleFavoriteNow?, rounds: TitleFavoriteRounds, probe: (any TitleFavoriteObserving)? = nil,
        readGone: @escaping TitleFavoriteGoneReader, @ViewBuilder base: @escaping () -> Base
    ) {
        self.deck = deck
        self.token = token
        self.origin = origin
        self.offersChoice = offersChoice
        self.now = now
        self.rounds = rounds
        self.probe = probe
        self.readGone = readGone
        self.base = base
        let sourceID = deck.sourceID
        let kindRaw = deck.kind.rawValue
        _rows = Query(filter: #Predicate<FavoriteChannel> { $0.sourceID == sourceID && $0.kindRawValue == kindRaw })
    }

    private var key: TitleFavoriteGoneKey { TitleFavoriteGoneRunner.key(token: token, deck: deck, rows: rows) }

    var body: some View {
        let key = key
        let gone = hold.applies(now: key, deck: deck)
        // Der Lauf hängt an einer unsichtbaren Ansicht auf **fester Position** neben dem Zweig, nicht am Zweig: Wechselte der
        // Zweig (Basis-Stern, Titel-Stern) die Identität des Laufs, startete er neu, leerte das Fach, und der Zweig wechselte
        // zurück — eine Schleife (im gehosteten Test gemessen, auch mit `.background`).
        ZStack {
            content(gone: gone)
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true).restartingTask(id: key) { await load(key) }
        }
    }

    @ViewBuilder
    private func content(gone: TitleFavoriteGone) -> some View {
        if offersChoice || !gone.isEmpty {
            TitleFavoriteToggle(
                deck: deck, token: token, origin: origin, now: now, rounds: rounds, candidates: rows, gone: gone, probe: probe
            )
        } else {
            base()
        }
    }

    /// **Schreibstelle der Menge** (`TitleFavoriteGoneRunner.load`).
    @MainActor
    private func load(_ key: TitleFavoriteGoneKey) async {
        await TitleFavoriteGoneRunner.load(
            key, deck: deck, now: now, readGone: readGone, context: modelContext, hold: $hold, probe: probe
        )
    }
}
