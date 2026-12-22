import Foundation
import SwiftData
import IPTVModels
import IPTVSync

// MARK: - Schlüssel

/// **Aufgabenschlüssel und Erfassung der Gone-Lesung einer Detailseite zugleich** (B-908 P6-7b-1, Plan §30.q.1 B): Jede Größe,
/// die ein Ergebnis entwertet, steht hier, und jede Änderung startet einen neuen Lauf (`.task(id:)`). Das Token trägt Besuch,
/// Deck-Lauf und Stempel mit dem **Sperrzähler** (`revision`): Er ist der Schutz unter Sperre auf der Seite des Halters
/// (der Leser liefert unter Sperre ohnehin `.none`).
struct TitleFavoriteGoneKey: Equatable, Sendable {
    let token: DetailVersionToken
    let deckGeneration: UUID?
    let titleKey: String
    /// Je Zeile von Quelle und Art, die der Titel für eine entfernte Fassung beanspruchen könnte und die nicht im Deck liegt:
    /// ID, Anker und gespeicherte Kennung, sortiert. Leer heißt: Es gibt nichts zu lesen.
    let foreign: [String]
    let userEnabled: Bool
    let writeGateGeneration: Int

    init(
        token: DetailVersionToken, deck: TitleFavoriteDeck, rows: [FavoriteChannel], userEnabled: Bool, writeGateGeneration: Int
    ) {
        self.token = token
        self.deckGeneration = deck.generation
        self.titleKey = deck.titleKey
        self.foreign = Self.foreignSignature(rows: rows, deck: deck)
        self.userEnabled = userEnabled
        self.writeGateGeneration = writeGateGeneration
    }

    /// Zeilen, die die Kennung des Titels tragen (`storedKeyClaimsGone`, die eine Regel) und **kein** Mitglied des Decks sind;
    /// ein Anker im Deck mit gleicher Kennung wäre Mitglied. Nur öffentliche Regeln, keine zweite Zurechnung.
    private static func foreignSignature(rows: [FavoriteChannel], deck: TitleFavoriteDeck) -> [String] {
        let inDeck = Set(TitleFavoriteMembership.members(rows: rows, deck: deck).map(\.id))
        return rows.filter {
            !inDeck.contains($0.id) && TitleFavoriteMembership.storedKeyClaimsGone($0.titleKey, titleKey: deck.titleKey)
        }
        .map { "\($0.id.uuidString)|\($0.channelStreamID)|\($0.seriesGroupTitle ?? "")|\($0.seriesKey ?? "")|\($0.titleKey ?? "")" }
        .sorted()
    }
}

// MARK: - Fach

/// Wie ein Lauf der Gone-Lesung endete (Quittung der Prüfnaht, nur Tests).
enum TitleFavoriteGoneRunResult: Equatable, Sendable {
    case adopted, discarded, failed, skipped
}

/// **Das Fach der Gone-Menge einer Detailseite** (B-908 P6-7b-1; Muster `TitleDeckSlot`): ein reiner Werttyp. `begin` leert das
/// Fach **vor** dem ersten `await`; `finish` übernimmt nur für den jüngsten, nicht abgebrochenen Lauf unter dem Schlüssel von
/// jetzt; `applies` gibt die Menge nur zurück, wenn der **ganze** Schlüssel von jetzt dem des Laufs gleicht und die Menge zum
/// Deck gehört.
struct TitleFavoriteGoneHold: Equatable {
    private(set) var run = 0
    private var key: TitleFavoriteGoneKey?
    private var gone = TitleFavoriteGone.none

    mutating func begin(_ key: TitleFavoriteGoneKey) -> Int {
        run += 1
        self.key = key
        gone = .none
        return run
    }

    /// Erste Anweisung: Lauf, Abbruch und Schlüssel von jetzt (frisch gebaut). Ein Lesefehler (`result == nil`) ändert nichts.
    mutating func finish(
        run: Int, now: TitleFavoriteGoneKey?, result: TitleFavoriteGone?, isCancelled: Bool
    ) -> TitleFavoriteGoneRunResult {
        guard run == self.run, !isCancelled, let now, now == key else { return .discarded }
        guard let result else { return .failed }
        gone = result
        return .adopted
    }

    /// Die Gegenprüfung konnte den Schlüssel von jetzt nicht bauen, weil die Zeilen nicht lesbar waren (die Seite lebt noch). Das
    /// ist „nur der eigene Stand“: nichts wird übernommen, das Fach bleibt leer, und der Lauf meldet `.failed` — kein Nachfolger,
    /// der Stern fällt auf den Basis-Stern zurück, bis sich der Schlüssel ändert. Ein ersetzter oder abgebrochener Lauf bleibt
    /// `.discarded`.
    func finishUnreadable(run: Int, isCancelled: Bool) -> TitleFavoriteGoneRunResult {
        run == self.run && !isCancelled ? .failed : .discarded
    }

    func applies(now: TitleFavoriteGoneKey?, deck: TitleFavoriteDeck) -> TitleFavoriteGone {
        guard let now, now == key, gone.applies(to: deck) else { return .none }
        return gone
    }
}

// MARK: - Lese-Naht

/// Der Leser der entfernten Anker (Naht für Tests): Speicher, Deck, Sperrstand, Nutzerschalter.
typealias TitleFavoriteGoneReader = @Sendable (ModelContainer, TitleFavoriteDeck, ContentLockSnapshot, Bool) async throws -> TitleFavoriteGone
