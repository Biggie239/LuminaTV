import SwiftUI
import IPTVModels
import IPTVSync

// MARK: - Auswahl auf der M3U-Serienseite

extension M3USeriesDetailScreen {
    /// **Welcher Stern in der Leiste steht** (B-908 P5b-3b, P6-7b-1, Plan §30.q.1 B). Der Stern-Wirt (`TitleFavoriteStar`) mit
    /// arbeitender Hülle, offener Auswahl-Naht (`M3UVersionSwitch.titleStarGate`), eingeschaltetem Nutzerschalter, offenem
    /// Lese-Tor und Verzeichnis-Deck unter dem Stempel von jetzt; er zeigt den Titel-Stern bei Fassungsdarstellung oder
    /// geltender Menge entfernter Fassungen. Sonst **wörtlich** der heutige `SeriesDetailFavoriteToggle` ohne zusätzliche
    /// Lesung; jeder Rückfall meldet `observeBaseStar()` an die Prüfnaht. Der Aufrufer ruft nur mit Quelle (die heutige äußere
    /// Bedingung bleibt). Der Ursprung ist die Verzeichniszeile dieser Seite, nie eine Folge.
    @ViewBuilder
    func favoriteStar(sourceID: UUID) -> some View {
        if let versionSwitch, versionSwitch.titleStarGate(), TitleGroupingUserSetting.isEnabled(), versionGateOpen,
           let deck = versionDeck.deck(now: deckStamp) {
            TitleFavoriteStar(
                deck: .directory(deck), token: titleFavoriteToken(versionSwitch),
                origin: .directory(directoryRef), offersChoice: versionPresentation != nil,
                now: titleFavoriteNow, rounds: versionSwitch.favoriteRounds, probe: versionSwitch.probe?.favorite,
                readGone: TitleFavoriteGoneSeam.reader(versionSwitch.readGone, probe: versionSwitch.probe?.favorite)
            ) { baseFavoriteStar(sourceID: sourceID) }
        } else {
            baseFavoriteStar(sourceID: sourceID)
        }
    }

    @ViewBuilder
    private func baseFavoriteStar(sourceID: UUID) -> some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = versionSwitch?.probe?.favorite.observeBaseStar()
        SeriesDetailFavoriteToggle(
            sourceID: sourceID, groupTitle: series.groupTitle, seriesKey: series.seriesKey, probe: versionSwitch?.probe?.favorite
        )
    }

    /// Das Token des Sterns unter dem Stempel von jetzt — eine Quelle für Anzeige und Tipp (gleicht dem Token der Darstellung).
    private func titleFavoriteToken(_ versionSwitch: M3UVersionSwitch) -> DetailVersionToken {
        DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: deckStamp)
    }

    /// Der Stand von jetzt für den Tipp (siehe `SeriesDetailScreen.titleFavoriteNow`): zuerst lebender Besuch und lebender
    /// Einstieg, dann Lese-Tor, Stempel und Deck.
    @MainActor
    private func titleFavoriteNow() -> TitleFavoriteNow? {
        guard let versionSwitch, versionSwitch.isCurrentVisit(), versionSwitch.entryLives(),
              TitleGroupingReadGate.snapshot.isOpen else { return nil }
        let stamp = deckStamp
        guard let deck = versionDeck.deck(now: stamp) else { return nil }
        return TitleFavoriteNow(deck: .directory(deck), token: titleFavoriteToken(versionSwitch), lockBox: parentalControl.snapshotBox)
    }
}

#if os(tvOS)
extension M3USeriesDetailScreen {
    /// Der Wert für den Stern-Platz der Apple-TV-Knopfreihe (B-908 P5b-3c): nur mit arbeitender Hülle, offener Auswahl-Naht und
    /// eingeschaltetem Nutzerschalter, **unabhängig vom Deck**; sonst `nil` (heutiger Stern).
    var tvTitleFavorite: TVTitleFavorite? {
        guard let versionSwitch, versionSwitch.titleStarGate(), TitleGroupingUserSetting.isEnabled(),
              let sourceID = series.sourceID else { return nil }
        return TVTitleFavorite(
            base: .series(sourceID: sourceID, groupTitle: series.groupTitle, seriesKey: series.seriesKey),
            current: { versionPresentation != nil ? titleFavoriteCurrent(versionSwitch) : nil },
            now: titleFavoriteNow, alive: { versionSwitch.isCurrentVisit() && versionSwitch.entryLives() },
            rounds: versionSwitch.favoriteRounds, probe: versionSwitch.probe?.favorite,
            single: { titleFavoriteCurrent(versionSwitch) },
            readGone: TitleFavoriteGoneSeam.reader(versionSwitch.readGone, probe: versionSwitch.probe?.favorite)
        )
    }

    /// **Das Deck für den Platz, in einem Baustein:** Deck unter dem Stempel von jetzt bei offenem Lese-Tor, mit dem Token des Sterns
    /// (`titleFavoriteToken`) und dem Ursprung der Seite. `current` (Fassungsdarstellung) und `single` (Einzel-Fall) geben es beide
    /// von hier weiter; sie unterscheiden sich nur darin, ob die Seite eine Darstellung zeigt.
    private func titleFavoriteCurrent(_ versionSwitch: M3UVersionSwitch) -> TVTitleFavorite.Current? {
        guard versionGateOpen, let deck = versionDeck.deck(now: deckStamp) else { return nil }
        return TVTitleFavorite.Current(
            deck: .directory(deck), token: titleFavoriteToken(versionSwitch), origin: .directory(directoryRef)
        )
    }
}
#endif
