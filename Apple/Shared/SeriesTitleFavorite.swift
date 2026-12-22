import SwiftUI
import IPTVModels
import IPTVSync

// MARK: - Auswahl auf der Xtream-Serienseite

extension SeriesDetailScreen {
    /// **Welcher Stern in der Leiste steht** (B-908 P5b-3b, P6-7b-1, Plan §30.q.1 B). Der Stern-Wirt (`TitleFavoriteStar`) mit
    /// arbeitender Hülle, offener Auswahl-Naht (`SeriesVersionSwitch.titleStarGate`), eingeschaltetem Nutzerschalter, offenem
    /// Lese-Tor und Deck unter dem Stempel von jetzt; er zeigt den Titel-Stern bei Fassungsdarstellung (mindestens zwei freie
    /// Fassungen) oder geltender Menge entfernter Fassungen. Sonst **wörtlich** der heutige `DetailFavoriteToggle` ohne
    /// zusätzliche Lesung; jeder Rückfall meldet `observeBaseStar()` an die Prüfnaht. Der Ursprung ist die Serien-Kennung
    /// dieser Seite, nie eine Folge.
    @ViewBuilder
    var favoriteStar: some View {
        if let versionSwitch, versionSwitch.titleStarGate(), TitleGroupingUserSetting.isEnabled(), versionGateOpen,
           let deck = versionDeck.deck(now: deckStamp) {
            TitleFavoriteStar(
                deck: .stream(deck), token: titleFavoriteToken(versionSwitch),
                origin: .series(sourceID: source.id, streamID: seriesStreamID), offersChoice: versionPresentation != nil,
                now: titleFavoriteNow, rounds: versionSwitch.favoriteRounds, probe: versionSwitch.probe?.favorite,
                readGone: TitleFavoriteGoneSeam.reader(versionSwitch.readGone, probe: versionSwitch.probe?.favorite)
            ) { baseFavoriteStar }
        } else {
            baseFavoriteStar
        }
    }

    @ViewBuilder
    private var baseFavoriteStar: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = versionSwitch?.probe?.favorite.observeBaseStar()
        DetailFavoriteToggle(channelStreamID: seriesStreamID, sourceID: source.id, kind: .series, probe: versionSwitch?.probe?.favorite)
    }

    /// Das Token des Sterns unter dem Stempel von jetzt — eine Quelle für Anzeige und Tipp (gleicht dem Token der Darstellung).
    private func titleFavoriteToken(_ versionSwitch: SeriesVersionSwitch) -> DetailVersionToken {
        DetailVersionToken(visit: versionSwitch.visit, run: versionDeck.run, stamp: deckStamp)
    }

    /// Der Stand von jetzt für den Tipp: Deck und Token unter dem Stempel von jetzt, nur bei offenem Lese-Tor und **nur
    /// im lebenden Besuch und lebenden Einstieg** — erst `isCurrentVisit()` und `entryLives()` fragen die Hülle, bevor eine
    /// Runde entsteht (D2).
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
extension SeriesDetailScreen {
    /// Der Wert für den Stern-Platz der Apple-TV-Knopfreihe (B-908 P5b-3c): nur mit arbeitender Hülle, offener Auswahl-Naht und
    /// eingeschaltetem Nutzerschalter, **unabhängig vom Deck**; sonst `nil` (heutiger Stern).
    var tvTitleFavorite: TVTitleFavorite? {
        guard let versionSwitch, versionSwitch.titleStarGate(), TitleGroupingUserSetting.isEnabled() else { return nil }
        return TVTitleFavorite(
            base: .channel(streamID: seriesStreamID, sourceID: source.id, kind: .series),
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
    private func titleFavoriteCurrent(_ versionSwitch: SeriesVersionSwitch) -> TVTitleFavorite.Current? {
        guard versionGateOpen, let deck = versionDeck.deck(now: deckStamp) else { return nil }
        return TVTitleFavorite.Current(
            deck: .stream(deck), token: titleFavoriteToken(versionSwitch), origin: .series(sourceID: source.id, streamID: seriesStreamID)
        )
    }
}
#endif
