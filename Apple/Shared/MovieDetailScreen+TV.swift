import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

#if os(tvOS)
/// Apple TV (B-898 R6a): Was nur die Detail-Bühne (`TVMovieDetailLayout`) und das Info-Blatt brauchen — aus demselben
/// Kopf wie auf iPhone und iPad (`headFrame`). Eine eigene Datei, damit `MovieDetailScreen.swift` nicht wächst (Dateilängen-Gate).
extension MovieDetailScreen {
    /// Steht anstelle der Beschreibung eine Fehlermeldung? (Die Offline-Karte gibt es nur auf iOS.)
    var tvShowsNotice: Bool {
        if case .failed = phase { return true }
        return false
    }

    /// Ziel von „Details“: das Info-Blatt, gebaut aus dem aktuellen Zustand bei jeder Auswertung.
    var filmInfoDestination: some View {
        let head = headFrame.content
        let model = TVSeriesInfoModel(
            title: head.heroTitle,
            description: head.plot,
            rating: head.ratingText,
            startYear: head.meta.year,
            seasonCount: nil,
            episodeCount: nil,
            ageRating: head.meta.ageRating,
            genre: head.meta.genre,
            cast: head.cast.map {
                TVSeriesInfoModel.CastEntry(name: $0.name, role: $0.character, imageURL: $0.profileURL)
            },
            director: head.director,
            writers: head.writers,
            kind: .film,
            runtimeMinutes: head.meta.runtimeMinutes
        )
        return TVSeriesInfoScreen(model: model)
    }
}
#endif
