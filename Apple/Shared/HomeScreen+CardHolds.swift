import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftUI

// **Was die Startseite einmal zeigt, bleibt stehen, solange man sie sieht** (B-972, Nutzerentscheid E2).
//
// Anders als ein Raster ist die Startseite immer montiert und baut ihre Reihen mehrmals neu. Der gehaltene Wert ist
// deshalb kein eigener Speicher, sondern der gezeigte Schnappschuss selbst (`railData`): Ein neuer Aufbau übernimmt die
// Bilder und Wertungen der Karten, die schon dastehen, und ein später Treffer füllt nur leere Stellen. Ist die
// Startseite verdeckt, gilt der jeweils beste Stand; sie zeigt ihn beim nächsten Hinsehen.

extension HomeCard: CardFaceDescribing {
    var cardSubject: CardSubject {
        switch target {
        case .channel(let channel): return .channel(channel, id: id)
        case .series(let series): return .series(series, id: id)
        case .episode(let row):
            // B-584: derselbe Titel wie beim Laden; M3U-Folgen bringen ihn über den Verzeichnis-Nachschlag mit.
            let title = posterSeriesTitle ?? row.episodeSeriesTitle
            let shown = item.posterURLString
            return CardSubject(
                id: id, identity: title.flatMap { EnrichmentIdentity(title: $0, mediaType: .tv) },
                face: { store in
                    CardFace(poster: title.flatMap { store.posterURL(seriesTitle: $0) } ?? store.effectiveProviderPosterURL(shown))
                }
            )
        case .trending:
            let shown = item.posterURLString
            return CardSubject(id: id, identity: nil, face: { _ in CardFace(poster: shown) })
        }
    }

    /// Steht auf dieser Karte schon ein Bild? Die Querkarte zeigt Szenenbild vor Plakat.
    var showsImage: Bool {
        item.posterURLString != nil || item.backdropURLString != nil || item.providerBackdropURLString != nil
    }

    /// Übernimmt Bilder und Wertung der Karte, die gerade an dieser Stelle steht. Tote Adressen zählen nicht.
    mutating func keepShown(from old: HomeCard, isUnavailable: (String) -> Bool) {
        func alive(_ url: String?) -> String? { url.flatMap { isUnavailable($0) ? nil : $0 } }
        ratingText = old.ratingText ?? ratingText
        let (poster, backdrop) = (alive(old.item.posterURLString), alive(old.item.backdropURLString))
        let providerBackdrop = alive(old.item.providerBackdropURLString)
        guard poster != nil || backdrop != nil || providerBackdrop != nil else { return }
        show { item in
            item.posterURLString = poster
            item.posterIsArtwork = old.item.posterIsArtwork
            item.backdropURLString = backdrop
            item.providerBackdropURLString = providerBackdrop
        }
    }
}

extension HomeRailData {
    /// Dieselben Reihen, wobei jede Karte, die schon dasteht, ihre Bilder und ihre Wertung behält. Verglichen wird je
    /// Reihe und Kartenkennung (Quelle, Art, Eintrag); Karten einer anderen Quelle treffen also nie. Trend-Reihen tragen
    /// feste Bilder aus der Liste, die Bühne hat ihre eigene Auswahl.
    func keepingShown(from old: HomeRailData, isUnavailable: (String) -> Bool) -> HomeRailData {
        var copy = self
        copy.homeRails = Self.keeping(homeRails, from: old.homeRails, isUnavailable: isUnavailable)
        copy.discoverRails = Self.keeping(discoverRails, from: old.discoverRails, isUnavailable: isUnavailable)
        return copy
    }

    private static func keeping(_ rails: [HomeRail], from old: [HomeRail], isUnavailable: (String) -> Bool) -> [HomeRail] {
        let shown = Dictionary(old.map { rail in
            (rail.id, Dictionary(rail.cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }))
        }, uniquingKeysWith: { first, _ in first })
        return rails.map { rail in
            var rail = rail
            for index in rail.cards.indices {
                guard let card = shown[rail.id]?[rail.cards[index].id] else { continue }
                rail.cards[index].keepShown(from: card, isUnavailable: isUnavailable)
            }
            return rail
        }
    }
}

/// Wie man die Reihen der Startseite gerade sieht. Jeder Wechsel zwischen zwei Lagen wird gemeldet, auch der von
/// „überdeckt“ nach „weg“ (die App geht unter dem offenen Player in den Hintergrund).
enum HomeCardSight: Equatable, CaseIterable {
    case inSight
    /// Eine Ebene liegt darüber oder schiebt sich gerade davor (Player, Import, Startanimation); die Startseite ist montiert.
    case covered
    /// Anderer Tab, darübergeschobene Seite oder Hintergrund: Es ist nichts von ihr zu sehen.
    case gone

    init(isAppeared: Bool, isInBackground: Bool, isCovered: Bool) {
        self = !isAppeared || isInBackground ? .gone : isCovered ? .covered : .inSight
    }
}

/// **Wann die Startseite ihre gezeigten Karten festhält** (B-972). Sobald man sie sieht; losgelassen wird erst, wenn sie
/// wirklich verdeckt ist. Der Beginn einer Abdeckung genügt nicht: Solange sich der Player darüberschiebt, stehen die
/// Karten noch auf dem Schirm, und ein Treffer in dieser Zeit tauschte sie sichtbar.
struct HomeCardHold: Equatable {
    private(set) var isHolding = false

    /// `true`: losgelassen, der neueste Stand gehört jetzt auf die Karten.
    mutating func changed(to sight: HomeCardSight) -> Bool {
        switch sight {
        case .inSight: isHolding = true
        case .covered: break
        case .gone: isHolding = false
        }
        return sight == .gone
    }

    /// Die Ebene liegt jetzt ganz darüber.
    mutating func coverSettled() { isHolding = false }
}

extension HomeContent {
    /// **Nur für den `body`.** Aufbauten lesen den Zustand `cardHold`: Ein laufender Task hält die Ansicht seines
    /// Beginns, und deren Umgebungswerte (`isEnabled`, `scenePhase`) bleiben stehen. Ein Aufbau, der unter der
    /// Startanimation begann, hielte die Reihen sonst bis zu seinem Ende für verdeckt und tauschte sichtbar Bilder.
    var cardSight: HomeCardSight {
        HomeCardSight(
            isAppeared: isHomeAppeared, isInBackground: scenePhase == .background,
            isCovered: !isHomeInteractive || selectedChannel != nil || episodeResumeTarget != nil || importController.isPresented
        )
    }

    /// Die sichtbaren Einträge eines Aufbaus, nachdem ihre bekannten Bilder gelesen sind; `nil`, wenn er überholt ist.
    func hydratedHomeInputs(under run: RailBuildRun, store: RailArtworkStore) async -> VisibleHomeInputs? {
        guard let sichtbar = await visibleHomeInputs(under: run), isRailBuildCurrent(run) else { return nil }
        await hydrateRailCards(
            sichtbar: sichtbar, discoverTargets: discoverArtworkTargets(from: visibleDiscoverSections), store: store
        )
        return isRailBuildCurrent(run) ? sichtbar : nil
    }

    /// Liest Plakate, Wertungen und Szenenbilder der Reihen aus dem lokalen Bestand, **bevor** sie erscheinen. Kein Netz.
    func hydrateRailCards(
        sichtbar: VisibleHomeInputs, discoverTargets: DiscoverArtworkTargets, store: RailArtworkStore
    ) async {
        let jobs = posterJobs(
            continueEntries: sichtbar.continueEntries, favorites: sichtbar.favorites,
            discoverTargets: discoverTargets, store: store
        )
        await store.hydrateFromCache(jobs.flatMap { $0 })
        let rails = makeHomeRails(continueEntries: sichtbar.continueEntries, favorites: [], store: store)
        for job in ContinueBackdropPlan.jobs(for: rails, store: store, scope: Self.continueBackdropScope) {
            guard !Task.isCancelled else { return }
            await store.loadBackdropFromStoreOnly(job.identity)
        }
    }

    /// Darf ein spätes Bild auf diese Weiterschauen-Karte? Nicht, wenn man sie sieht und sie schon eines zeigt; das neue
    /// bleibt gespeichert und kommt mit `adoptCurrentArtwork`.
    func mayChangeContinueImage(cardID: String) -> Bool {
        guard holdsShownCards,
              let card = railData.homeRails.first(where: { $0.id == HomeRail.continueRailID })?.cards
                  .first(where: { $0.id == cardID }) else { return true }
        return !card.showsImage
    }

    /// Bleiben die gezeigten Karten stehen? Siehe `HomeCardHold`.
    var holdsShownCards: Bool { cardHold.isHolding }

    /// Eine Ebene (Player, Import) hat sich geöffnet, die Startseite bleibt montiert: erst freigeben und übernehmen, wenn
    /// die Ebene sie ganz verdeckt. Schließt sie sich vorher, bricht die Aufgabe ab, und das Gezeigte bleibt.
    func releaseCardsUnderCover() async {
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        cardHold.coverSettled()
        adoptCurrentArtwork()
        await preheatRailPosters()
    }

    /// Die Karten übernehmen, was inzwischen geladen ist. **Synchron** und nur, solange man sie nicht sieht: beim
    /// Verschwinden (anderer Tab, darübergeschobene Seite, Hintergrund) und noch einmal unmittelbar vor dem Wiedererscheinen.
    /// Eine Aufgabe der Ansicht genügt dafür nicht, weil SwiftUI sie beim Verschwinden abbricht.
    func adoptCurrentArtwork() {
        guard isRailDataPermitted, !railData.allRails.isEmpty else { return }
        let store = ensureArtworkStore()
        if let rail = railData.homeRails.firstIndex(where: { $0.id == HomeRail.continueRailID }) {
            for index in railData.homeRails[rail].cards.indices {
                railData.homeRails[rail].cards[index] = attachingCachedBackdrop(
                    ContinueEpisodeArtworkPlan.attaching(
                        continueEpisodeArtwork[railData.homeRails[rail].cards[index].id],
                        to: railData.homeRails[rail].cards[index], isUnavailable: { store.isPosterUnavailable($0) }
                    ),
                    store: store
                )
            }
        }
        applyCurrentCardValues(store: store, index: buildPosterIndex(store: store))
    }

    func homeAppeared() {
        if !isHomeAppeared { adoptCurrentArtwork() }
        isHomeAppeared = true
    }

    func homeDisappeared() {
        isHomeAppeared = false
        // Sofort, nicht erst über `onChange`: Eine verschwundene Ansicht kann ihren nächsten Durchlauf aufschieben.
        cardSightChanged(to: .gone)
        Task { await preheatRailPosters() }
    }

    func cardSightChanged(to sight: HomeCardSight) {
        if cardHold.changed(to: sight) { adoptCurrentArtwork() }
    }

    /// Ein Plakat der Reihen liefert nichts (B-753): melden und auf genau dieser Karte ersetzen. Trend-Karten kennen nur
    /// das Bild ihrer Liste; für sie bleibt es bei der Meldung und der Titelfläche.
    func railPosterFailed(_ url: String, kind: PosterFailureKind, card: HomeCard, railID: String) {
        let store = ensureArtworkStore()
        store.markPosterUnavailable(url, kind: kind)
        for rails in [\HomeRailData.homeRails, \HomeRailData.discoverRails] {
            guard let rail = railData[keyPath: rails].firstIndex(where: { $0.id == railID }),
                  let index = railData[keyPath: rails][rail].cards.firstIndex(where: { $0.id == card.id }),
                  railData[keyPath: rails][rail].cards[index].item.posterURLString == url else { continue }
            let subject = card.cardSubject
            let replacement = subject.face(store).poster ?? store.effectiveProviderPosterURL(subject.placeholderPoster)
            if let replacement, replacement != url {
                railData[keyPath: rails][rail].cards[index].item = railData[keyPath: rails][rail].cards[index].item
                    .withPoster(replacement)
            } else {
                railData[keyPath: rails][rail].cards[index].item.posterURLString = nil
            }
        }
    }

    /// Der Nachschlag einer M3U-Serie ist zu Ende: Ohne Plakat zeigt ihre Karte jetzt das Folgenbild.
    func seriesLookupEnded(
        _ chain: [EnrichmentIdentity], store: RailArtworkStore, index: [EnrichmentDisplayKey: [RailCardRef]]
    ) {
        for identity in chain where identity.mediaType == .tv {
            lookedUpSeries.insert(identity.displayKey)
            applyResolvedPoster(key: identity.displayKey, store: store, index: index)
        }
    }

    /// Das Folgenbild einer Verzeichnisserie ist kein Plakat (`CachedSeries.logoURL`): erst nach dem Nachschlag zeigen.
    func hidesEpisodeStill(of series: CachedSeriesSnapshot, store: RailArtworkStore?) -> Bool {
        guard let store, let key = store.displayKey(seriesTitle: series.displayTitle) else { return false }
        return !lookedUpSeries.contains(key)
    }

    /// **Die Nachschlag-Aufträge einer Startseite, in Anzeige-Reihenfolge.**
    ///
    /// **Nach echtem Posterbedarf gebildet** (`posterIdentity`): Der Poster-Weg fragt TMDB nur,
    /// wenn eine Karte ein Bild braucht, und überspringt jede mit brauchbarem Anbieter-Cover. Die
    /// Wertung braucht seit B-822 PR 5a-2 keinen Nachschlag mehr (sie steht in der Katalogzeile);
    /// die vorübergehende Sonderidentität „ohne Cover-Bedingung" dafür ist entfernt.
    ///
    /// Ein Auftrag ist die Versuchskette EINER Karte: Bei Weiterschauen-Episoden zählt zuerst
    /// der Serientitel und erst danach der Kanal.
    func posterJobs(
        continueEntries: [ContinueWatchingEntry],
        favorites: [HomeFavoriteEntry],
        discoverTargets: DiscoverArtworkTargets,
        store: RailArtworkStore
    ) -> [[EnrichmentIdentity]] {
        var jobs: [[EnrichmentIdentity]] = []

        for entry in continueEntries {
            switch entry {
            case .channel(let channel, _, _):
                jobs.append(contentsOf: [store.posterIdentity(for: channel)].compactMap { $0 }.map { [$0] })
            case .episode(let row, let cachedChannel, _, _, let resolvedSeriesTitle):
                // B-584: derselbe Titel wie beim Anzeigen — M3U-Episoden bringen ihn erst über den
                // Verzeichnis-Nachschlag mit. Liefe hier ein anderer Schlüssel als in
                // `catalogItem(forEpisode:)`, landete das Poster im Cache und würde nie gelesen.
                let seriesTitle = row.episodeSeriesTitle ?? resolvedSeriesTitle
                let versuche = [
                    seriesTitle.flatMap { store.posterIdentity(seriesTitle: $0) },
                    cachedChannel.flatMap { store.posterIdentity(for: $0) },
                ].compactMap { $0 }
                if !versuche.isEmpty { jobs.append(versuche) }
            }
        }

        // Nur die sichtbare Favoriten-Reihe lädt Poster (Deckel); die übrigen Favoriten der
        // „alle anzeigen"-Übersicht laden separat (B-480). B-463: Serien-Einträge
        // laden über den Serientitel.
        for entry in favorites.prefix(Self.favoritesRailLimit) {
            let identity: EnrichmentIdentity?
            switch entry {
            case .channel(let channel): identity = store.posterIdentity(for: channel)
            case .series(let series):
                identity = store.posterIdentity(
                    seriesTitle: series.displayTitle, providerPosterURL: series.logoURL
                )
            }
            if let identity { jobs.append([identity]) }
        }

        // Entdecken-Kanäle mitladen — sonst blieben die Discover-Rails auf
        // einem frischen Katalog (ohne Verlauf/Favoriten) dauerhaft ohne TMDB-Artwork.
        jobs.append(contentsOf: discoverTargets.channels.compactMap { store.posterIdentity(for: $0) }.map { [$0] })
        // B-528 Fall A: Serien-Entdecken-Karten lösen über den Serientitel auf (Muster
        // Favoriten-Serien), nicht über den Kanal-Pfad. Die Anzeige fällt über
        // `CatalogItemMapping` auf `logoURL` zurück (B-809 / DisplayArtworkPriority).
        jobs.append(
            contentsOf: discoverTargets.series
                .compactMap {
                    store.posterIdentity(seriesTitle: $0.displayTitle, providerPosterURL: $0.logoURL)
                }
                .map { [$0] }
        )
        return jobs
    }
}
