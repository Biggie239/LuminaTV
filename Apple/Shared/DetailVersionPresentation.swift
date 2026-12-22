import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync

/// **Das, was ein Menüeintrag bei seiner Entstehung erfasst** (B-908 P4a-2): den Besuch, den Deck-Lauf
/// und den Stempel. Ein Tipp gilt nur, wenn alle drei beim Tipp noch gelten — der gleiche Stream in einem
/// Ersatzdeck, A→B→A und ein alter Erfolg vor dem nächsten `begin` bestehen die Prüfung deshalb nicht.
struct DetailVersionToken: Equatable, Sendable {
    let visit: Int
    let run: Int
    let stamp: TitleDeckStamp
}

/// Ein Menütipp: die gewählte Fassung samt dem Token ihrer Entstehung.
struct DetailVersionChoice: Equatable, Sendable {
    let streamID: String
    let token: DetailVersionToken

    /// **Die Prüfung am Tipp (Schreibstelle S2, erster Teil)**: liefert die Fassung des Decks, wenn der Tipp noch
    /// gilt, sonst `nil`. Alle Werte stammen aus dem Moment des Tipps — frisch gelesen, nicht gemerkt.
    /// - Parameters:
    ///   - deck: `TitleDeckSlot.deck(now:)` unter dem Stempel von jetzt.
    ///   - current: Besuch, Deck-Lauf und Stempel **von jetzt**, frisch gelesen.
    ///   - shownStreamID: die Fassung der Seite, von der aus gewählt wird.
    ///   - gateOpen: das Lese-Tor von jetzt (B5).
    func resolve(
        deck: TitleVersionDeck?, current: DetailVersionToken, shownStreamID: String, gateOpen: Bool
    ) -> CachedChannelSnapshot? {
        guard gateOpen, token == current,
              streamID != shownStreamID, let deck, deck.entry == current.stamp.entry,
              deck.versions.contains(where: { $0.streamID == shownStreamID })
        else { return nil }
        return deck.versions.first { $0.streamID == streamID }
    }
}

extension DetailVersionChoice {
    /// **Die Prüfung am Tipp für das Serienverzeichnis (Schreibstelle S2, erster Teil)** — wie `resolve(deck:…)`, aber
    /// die Fassungen tragen eine Verzeichnisidentität (`DetailDirectoryVisit.menuID`). Liefert die Zeile des Decks,
    /// wenn der Tipp noch gilt: Besuch, Lauf und Stempel gleich, Lese-Tor offen, das Deck gehört zum Einstieg des
    /// Stempels und enthält die jetzt gezeigte Fassung.
    func resolve(
        directoryDeck deck: SeriesDirectoryDeck?, current: DetailVersionToken, shown: SeriesDirectoryRef, gateOpen: Bool
    ) -> CachedSeriesSnapshot? {
        guard gateOpen, token == current, streamID != DetailDirectoryVisit.menuID(shown), let deck,
              TitleEntryRef.directory(deck.entry) == current.stamp.entry,
              deck.versions.contains(where: { SeriesDirectoryRef($0) == shown })
        else { return nil }
        return deck.versions.first { SeriesDirectoryRef($0).map(DetailDirectoryVisit.menuID) == streamID }
    }
}

/// **Was die Detailseite aus dem Deck der Fassungen macht** (B-908 P4a-2, Plan §24.3): reine Rechnung ohne
/// Oberfläche — Deck → Kandidaten → `TitleVersionPlan`. Alle Texte stammen aus dem Deck (Namen und Kategorien
/// seiner Zeilen); sonst kennt die Darstellung nichts.
struct DetailVersionPresentation: Equatable {
    /// Ein Eintrag des Menüs: Hauptzeile (Kurzform) und Kategorie darunter.
    struct Option: Equatable, Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let isSelected: Bool
    }

    /// Das Menü in stabiler Reihenfolge: der Einstieg des Besuchs zuerst, die übrigen in Playlist-Reihenfolge.
    let options: [Option]
    /// Die Kurzform der gezeigten Fassung für den Knopf („Deutsch · 4K“).
    let activeTitle: String
    let token: DetailVersionToken

    /// Erst das führende Tag des Eintrags, dann die Kategorie (Plan 5.1, K12).
    static func languageCode(of row: CachedChannelSnapshot) -> String? {
        TitleSanitizer.prefixLanguageCode(row.name)
            ?? row.groupTitle.flatMap(CategoryLanguageTagger.code(forGroupName:))
    }

    /// - Parameters:
    ///   - entryStreamID: der Einstieg des **Besuchs** (nicht der Seite): Er steht zuerst und bleibt über Wechsel
    ///     hinweg an derselben Stelle.
    ///   - shownStreamID: die Fassung der Seite; sie ist die gewählte.
    /// - Returns: `nil`, solange es nicht mehr als eine Fassung gibt oder die gezeigte nicht im Deck steht.
    static func make(
        deck: TitleVersionDeck, entryStreamID: String, shownStreamID: String, token: DetailVersionToken,
        preferredLanguages: [String] = Locale.preferredLanguages, locale: Locale = .current
    ) -> DetailVersionPresentation? {
        guard deck.versions.contains(where: { $0.streamID == shownStreamID }) else { return nil }
        let candidates = deck.versions.enumerated().map { index, row in
            TitleVersionCandidate(
                id: row.streamID, name: row.name, categoryName: row.groupTitle,
                languageCode: languageCode(of: row), playlistPosition: index
            )
        }
        // Keine Offline-Vorauswahl (D4): Die Fassung der Seite ist die gewählte.
        let plan = TitleVersionPlan.make(
            candidates: candidates, entryID: entryStreamID, selectedID: shownStreamID,
            preferredLanguages: preferredLanguages, locale: locale
        )
        guard plan.offersChoice, plan.activeID == shownStreamID,
              let active = plan.options.first(where: \.isActive)
        else { return nil }
        return DetailVersionPresentation(
            options: plan.options.map { Option(id: $0.id, title: $0.title, subtitle: $0.subtitle, isSelected: $0.isActive) },
            activeTitle: active.title, token: token
        )
    }
}

extension DetailVersionPresentation {
    /// Die Sprache einer Verzeichniszeile: erst das führende Tag des Titels, dann die Gruppe (K12).
    static func languageCode(ofDirectory row: CachedSeriesSnapshot) -> String? {
        TitleSanitizer.prefixLanguageCode(row.displayTitle)
            ?? row.groupTitle.flatMap(CategoryLanguageTagger.code(forGroupName:))
    }

    /// **Das Menü für eine M3U-Serie** (B-908 P4c-2): wie `make(deck:…)`, aber aus dem Verzeichnis-Deck. Jeder Eintrag
    /// trägt die volle Verzeichnisidentität als Kennung. Alle Texte stammen aus den Zeilen des Decks.
    /// - Returns: `nil`, solange es nicht mehr als eine Fassung gibt oder die gezeigte nicht im Deck steht.
    static func make(
        directoryDeck deck: SeriesDirectoryDeck, entry: SeriesDirectoryRef, shown: SeriesDirectoryRef,
        token: DetailVersionToken, preferredLanguages: [String] = Locale.preferredLanguages, locale: Locale = .current
    ) -> DetailVersionPresentation? {
        guard deck.versions.contains(where: { SeriesDirectoryRef($0) == shown }) else { return nil }
        let candidates = deck.versions.enumerated().compactMap { index, row -> TitleVersionCandidate? in
            guard let ref = SeriesDirectoryRef(row) else { return nil }
            return TitleVersionCandidate(
                id: DetailDirectoryVisit.menuID(ref), name: row.displayTitle, categoryName: row.groupTitle,
                languageCode: languageCode(ofDirectory: row), playlistPosition: index
            )
        }
        let shownID = DetailDirectoryVisit.menuID(shown)
        let plan = TitleVersionPlan.make(
            candidates: candidates, entryID: DetailDirectoryVisit.menuID(entry), selectedID: shownID,
            preferredLanguages: preferredLanguages, locale: locale
        )
        guard plan.offersChoice, plan.activeID == shownID, let active = plan.options.first(where: \.isActive)
        else { return nil }
        return DetailVersionPresentation(
            options: plan.options.map { Option(id: $0.id, title: $0.title, subtitle: $0.subtitle, isSelected: $0.isActive) },
            activeTitle: active.title, token: token
        )
    }
}
