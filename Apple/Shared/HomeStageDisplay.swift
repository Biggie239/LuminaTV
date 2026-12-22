import Foundation
import IPTVDesignSystem
import SwiftUI

// **Auf der sichtbaren Folie tauscht nichts mehr** (B-972, Nutzerentscheid E4).
//
// Die Bühne wertet ihre Folien mehrmals neu aus (Aufbau, TMDB, Anbieter, MDBList). Gezeichnet wird deshalb nicht der
// jeweils neueste Stand, sondern der, mit dem die Folie erschienen ist; ein später Wert füllt nur leere Stellen. Beim
// nächsten Erscheinen gilt der neue Stand. Das steht an der Zeichenstelle, damit jeder Schreibweg darunter fällt.

extension HomeContent.HeroSlide {
    /// Dieselbe Folie im neuen Stand, wobei alles, was `shown` schon zeigt, stehen bleibt.
    /// - Parameter showsImage: Zeigt die Bühne für diesen Eintrag ein Bild? Im Aufbau dieses Fensters und ohne tote
    ///   Adressen; nur ein leeres Bild wird gefüllt.
    func keepingShown(
        from shown: HomeContent.HeroSlide, ratingsGeneration: Int, showsImage: (CatalogItem) -> Bool
    ) -> HomeContent.HeroSlide {
        // Ein später Wert eines anderen Werks füllt nichts auf: Die Folie steht ganz oder wechselt beim nächsten Erscheinen ganz.
        // Das gilt auch für ein TMDB-Plakat, dessen Werk beim Zeichnen noch nicht feststand.
        if let workID, let shownID = shown.workID, workID != shownID { return shown }
        if workID != nil, let poster = shown.unassignedPosterURL, poster != item.posterURLString { return shown }
        var slide = self
        slide.item = item.withTitle(shown.item.title)
        if showsImage(shown.item) {
            slide.item.posterURLString = shown.item.posterURLString
            slide.item.posterIsArtwork = shown.item.posterIsArtwork
            slide.item.backdropURLString = shown.item.backdropURLString
            slide.item.providerBackdropURLString = shown.item.providerBackdropURLString
        }
        slide.yearText = shown.yearText ?? yearText
        slide.genreText = shown.genreText ?? genreText
        slide.overviewText = shown.overviewText ?? overviewText
        slide.runtimeMinutes = shown.runtimeMinutes ?? runtimeMinutes
        slide.ageRatingText = shown.ageRatingText ?? ageRatingText
        // Die Wertungen sind **eine** Stelle: Steht der Stern, kommt die Reihe erst beim nächsten Erscheinen.
        if shown.showsRatings(currentGeneration: ratingsGeneration) {
            slide.ratingText = shown.ratingText
            slide.ratingOrigin = shown.ratingOrigin
            slide.externalRatings = shown.externalRatings
            slide.externalRatingsGeneration = shown.externalRatingsGeneration
        }
        return slide
    }

    /// Steht eine Wertung da? Fremdwertungen eines früheren Schlüssels zeigt die Bühne nicht.
    private func showsRatings(currentGeneration: Int) -> Bool {
        let external = externalRatingsGeneration == currentGeneration ? externalRatings : nil
        return ratingText != nil || external?.isEmpty == false
    }
}

extension [HomeContent.HeroSlide] {
    /// **Die neu gewählten Folien, ohne die gezeigten auszutauschen:** Wer schon auf der Bühne steht, behält seinen Platz,
    /// solange er ein Bild hat; Neue füllen nur freie Plätze dahinter. Für gezeigte Folien gilt der neue Inhalt, falls es
    /// ihn gibt.
    func keepingStage(of shown: Self, limit: Int, showsImage: (CatalogItem) -> Bool) -> Self {
        let kept = shown.compactMap { old in
            first { $0.id == old.id } ?? (showsImage(old.item) ? old : nil)
        }
        let additions = filter { slide in !kept.contains { $0.id == slide.id } }
        return kept + additions.prefix(Swift.max(0, limit - kept.count))
    }
}

extension HomeContent {
    /// Ein Aufbau, den nur die Trend-Liste ausgelöst hat, und der zweite Durchgang tauschen keine Folie, die man sieht
    /// (B-972). Sonst spränge die Bühne kurz nach dem Start auf andere Titel: Die inzwischen bekannten Plakatbreiten
    /// ändern die Auswahl. Verdeckt, unter anderer Sperre oder bei echter Änderung (`stageKey`) gilt die neue Auswahl.
    func keepingShownStage(_ slides: [HeroSlide], run: RailBuildRun) -> [HeroSlide] {
        guard holdsShownCards, isRailDataPermitted, let key = run.stageKey, key == railData.stageKey,
              !railData.heroSlides.isEmpty else { return slides }
        let store = artworkLoaderProvider.sharedArtworkStore
        return slides.keepingStage(of: railData.heroSlides, limit: HeroSlideSelection.slideLimit) { item in
            item.heroImageURLString(isUnavailable: store.isPosterUnavailable) != nil
        }
    }
}

/// Was auf der Bühne steht. Referenztyp im `@State`, beim Zeichnen fortgeschrieben; bewusst nicht beobachtet, weil jede
/// Änderung aus `railData` kommt und die Ansicht ohnehin neu zeichnet.
@MainActor
final class HomeStageDisplay {
    private(set) var shown: HomeContent.HeroSlide?
    /// Die Startseite war weg und liest beim Wiedererscheinen ihre Folien neu; bis dahin gilt der neueste Stand. Endet
    /// das Neulesen vorzeitig, dann nur, weil die Startseite wieder geht oder ein neues beginnt — eines kommt immer an.
    private(set) var awaitsReread = false

    nonisolated init() {}

    /// Die Folie, wie sie gezeichnet wird.
    /// - Parameter isHeld: Sieht man die Startseite (`HomeCardHold`)? Verdeckt gilt immer der neueste Stand.
    func draw(
        _ latest: HomeContent.HeroSlide, isHeld: Bool, ratingsGeneration: Int, showsImage: (CatalogItem) -> Bool
    ) -> HomeContent.HeroSlide {
        guard isHeld, !awaitsReread, let shown, shown.id == latest.id else {
            self.shown = latest
            return latest
        }
        let drawn = latest.keepingShown(from: shown, ratingsGeneration: ratingsGeneration, showsImage: showsImage)
        self.shown = drawn
        return drawn
    }

    /// Die Startseite ist nicht mehr zu sehen (anderer Tab, darübergeschobene Seite).
    func homeLeft() { awaitsReread = true }

    /// Das Neulesen ist durch. Nach einem Wiedererscheinen übernimmt es den Stand selbst: Die Ansicht zeichnet erst danach
    /// wieder und hielte das Gelesene sonst für einen späten Wert. Ein Neulesen aus anderem Anlass (Schlüsselwechsel,
    /// während man die Folie sieht) übernimmt nichts; die Wertungen des alten Schlüssels fallen schon beim Zeichnen weg.
    func finishReread(latest: [HomeContent.HeroSlide]) {
        guard awaitsReread else { return }
        awaitsReread = false
        if let current = latest.first(where: { $0.id == shown?.id }) { shown = current }
    }
}
