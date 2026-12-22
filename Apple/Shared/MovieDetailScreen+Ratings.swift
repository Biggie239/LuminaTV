import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// Kopf und Fremdwertungen der Film-Detailseite (B-909 PR 3, B-972) — dünne Anbindung an `DetailHeadReveal` und
/// `DetailRatingsLoading`, auf iPhone, iPad und Apple TV gleich. Eigene Datei, weil `MovieDetailScreen.swift` an der
/// Längengrenze liegt.
extension MovieDetailScreen {
    /// Auslöser eines Ladelaufs: Titel, Neuversuch und Abdruck der Anreicherung. Die Kennung des Titels gehört hinein
    /// (B-702): Wird die Ansicht für einen anderen Film wiederverwendet, beginnt sonst kein Laden (B-608).
    /// `PlayableItem.id` ist die projektweite Titel-Identität aus Quelle, Art und Stream.
    var headLoadKey: String { "\(item.id)-\(loadAttempt)-\(enrichmentFingerprint)" }

    /// **Der TMDB-Stand dieses Titels** — nie der eines vorigen in derselben Ansicht (`DetailHeadReveal.current`).
    var currentTMDB: MovieTMDBState? { headReveal.current(tmdbState, for: headLoadKey) }

    var ratingsRun: DetailRatingsRunID {
        DetailRatingsRunID(
            owner: item.id, loadKey: headLoadKey, keyGeneration: mdblistKeyGeneration, match: currentTMDB?.match
        )
    }

    /// **Was der Kopf jetzt zeigt** — die eine Lesestelle für Titel, Angaben, Beschreibung, Besetzung, Wertungen und Bild.
    var headFrame: DetailHeadReveal.Frame {
        let store = artworkLoaderProvider.sharedArtworkStore
        let display = movieDisplay
        // Vor der lokalen Lesung ist keine Adresse die endgültige Wahl (`KnownBackdropState`).
        let isRead = knownBackdrop.owner == item.id && knownBackdrop.reading != .unread
        return headReveal.frame(
            for: .init(
                run: ratingsRun, match: currentTMDB?.match, ratings: ratingsState,
                images: isRead ? DetailHeadImages(
                    sceneURL: display.sceneURL(isUnavailable: { store.isPosterUnavailable($0) }),
                    posterURL: moviePosterURL(for: display)
                ) : DetailHeadImages()
            ) { external in
                DetailHeadContent(
                    title: display.title, fields: display.fields, ratingText: display.ratingText,
                    writers: display.writers, external: external
                )
            },
            isUnavailable: { store.isPosterUnavailable($0) }
        )
    }

    /// Die Reservierung zu diesem Kopf: Solange er gehalten ist oder eine Wertung aussteht, behalten die Zeilen ihren Platz.
    func reservation(for frame: DetailHeadReveal.Frame) -> DetailHeadReservation {
        headReservation.showing(isHeld: frame.isHeld, awaitsRatings: !ratingsState.isReady(for: ratingsRun))
    }

    private var ratingsContext: DetailRatingsContext {
        DetailRatingsContext(
            service: mdblistService, state: $ratingsState, drawn: drawnTitle, owner: item.id, readRun: { ratingsRun }
        )
    }

    /// Früh und ohne Netz: der gespeicherte Stand zum Treffer, den die Seite gerade kennt.
    func adoptStoredRatings() async {
        await DetailRatingsLoading.adoptStored(ratingsContext, releaseYear: movieFields.year)
    }

    /// Synchron mit der Zuordnung: neuer Treffer gilt sofort, alte Kapseln verschwinden bei Änderung.
    func rebindRatings() {
        DetailRatingsLoading.rebind(ratingsContext, releaseYear: movieFields.year)
    }

    /// Der Wertungslauf neben dem Hauptlauf (`DetailRatingsLoading.run`).
    func loadRatings(_ run: DetailRatingsRunID) async {
        await DetailRatingsLoading.load(run, in: ratingsContext, releaseYear: movieFields.year)
    }
}
