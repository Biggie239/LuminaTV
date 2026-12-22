import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// Kopf und Fremdwertungen der M3U-Seriendetailseite (B-909 PR 3, B-972) — dünne Anbindung an `DetailHeadReveal` und
/// `DetailRatingsLoading`, auf iPhone, iPad und Apple TV gleich. Der Besitzer ist die Serienkennung (`series.id`), dieselbe wie die der Reservierung.
extension M3USeriesDetailScreen {
    /// Auslöser eines Ladelaufs.
    var headLoadKey: String { "\(series.id)-\(loadAttempt)-\(enrichmentFingerprint)" }

    /// **Der TMDB-Stand dieses Titels** — nie der eines vorigen in derselben Ansicht (`DetailHeadReveal.current`).
    var currentTMDB: SeriesTMDBState? { headReveal.current(tmdbState, for: headLoadKey) }

    var ratingsRun: DetailRatingsRunID {
        DetailRatingsRunID(
            owner: series.id, loadKey: headLoadKey, keyGeneration: mdblistKeyGeneration, match: currentTMDB?.match
        )
    }

    /// **Was der Kopf jetzt zeigt** (B-972) — die eine Lesestelle für Titel, Angaben, Beschreibung, Besetzung, Wertungen
    /// und Bild.
    var headFrame: DetailHeadReveal.Frame {
        let store = artworkLoaderProvider.sharedArtworkStore
        let display = seriesDisplay
        return headReveal.frame(
            for: .init(
                run: ratingsRun, match: currentTMDB?.match, ratings: ratingsState,
                images: DetailHeadImages(
                    sceneURL: display.sceneURL(isUnavailable: { store.isPosterUnavailable($0) }),
                    posterURL: programmheftPosterURL
                )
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
            service: mdblistService, state: $ratingsState, drawn: drawnTitle, owner: series.id, readRun: { ratingsRun }
        )
    }

    /// Früh und ohne Netz: der gespeicherte Stand zum Treffer, den die Seite gerade kennt.
    /// - Returns: `false`, wenn der Lauf inzwischen abgelöst ist — der Aufrufer veröffentlicht dann nichts mehr.
    @discardableResult
    func adoptStoredRatings() async -> Bool {
        await DetailRatingsLoading.adoptStored(ratingsContext, releaseYear: seriesDisplay.fields.year)
        return !Task.isCancelled
    }

    /// Synchron mit der Zuordnung: neuer Treffer gilt sofort, alte Kapseln verschwinden bei Änderung.
    func rebindRatings() {
        DetailRatingsLoading.rebind(ratingsContext, releaseYear: seriesDisplay.fields.year)
    }

    /// Der Wertungslauf neben dem Hauptlauf (`DetailRatingsLoading.run`).
    func loadRatings(_ run: DetailRatingsRunID) async {
        await DetailRatingsLoading.load(run, in: ratingsContext, releaseYear: seriesDisplay.fields.year)
    }
}
