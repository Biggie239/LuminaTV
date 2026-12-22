import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// Kopf und Fremdwertungen der Xtream-Seriendetailseite (B-909 PR 3, B-972) — dünne Anbindung an `DetailHeadReveal` und
/// `DetailRatingsLoading`, auf iPhone, iPad und Apple TV gleich.
extension SeriesDetailScreen {
    /// Der Besitzer der Wertungen: dieselbe Titelkennung wie die der Reservierung (`headReservation.begin`).
    var ratingsOwner: String { "\(source.id)/\(seriesStreamID)" }

    /// Auslöser eines Ladelaufs. Quelle plus Stream-ID ist hier die vollständige Kennung des Titels (B-702); die Art ist auf
    /// diesem Screen konstant `.series`.
    var headLoadKey: String { "\(ratingsOwner)-\(loadAttempt)-\(enrichmentFingerprint)" }

    /// **Der TMDB-Stand dieses Titels** — nie der eines vorigen in derselben Ansicht (`DetailHeadReveal.current`).
    var currentTMDB: SeriesTMDBState? { headReveal.current(tmdbState, for: headLoadKey) }

    var ratingsRun: DetailRatingsRunID {
        DetailRatingsRunID(
            owner: ratingsOwner, loadKey: headLoadKey, keyGeneration: mdblistKeyGeneration,
            match: currentTMDB?.match, mayFetch: !isOfflineHead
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
            service: mdblistService, state: $ratingsState, drawn: drawnTitle, owner: ratingsOwner, readRun: { ratingsRun }
        )
    }

    /// Früh und ohne Netz: der gespeicherte Stand zum Treffer, den die Seite gerade kennt.
    /// - Returns: `false`, wenn der Lauf inzwischen abgelöst ist — der Aufrufer veröffentlicht dann nichts mehr.
    @discardableResult
    func adoptStoredRatings() async -> Bool {
        await DetailRatingsLoading.adoptStored(ratingsContext, releaseYear: seriesDisplay.fields.year)
        return !Task.isCancelled
    }

    /// **Offline-Kopf ohne Folgenliste:** der lokale Treffer aus der Katalogidentität (wie der Online-Pfad, nur ohne
    /// Panel und ohne Netz) und dazu der gespeicherte Wertungsstand. Ohne vertrauenswürdigen Treffer oder ohne
    /// MDBList-Verbindung geschieht nichts.
    func adoptOfflineRatings() async {
        guard !Task.isCancelled else { return }
        // Ohne MDBList-Verbindung bleibt der Offline-Kopf wie vor PR 3 (iPhone, iPad und Apple TV gleich).
        let generation = mdblistKeyGeneration
        guard await DetailRatingsLoading.hasConnection(mdblistService) else { return }
        let known = await enrichmentFlow(for: nil).knownMatch()
        guard !Task.isCancelled else { return }
        // An der Schreibstelle erneut: Wurde MDBList während des Wartens getrennt oder der
        // Schlüssel gewechselt, übernimmt der Offline-Kopf keinen TMDB-Treffer mehr. Zwischen dieser Prüfung und dem
        // Setzen von `tmdbState` liegt kein `await`.
        guard await DetailRatingsLoading.hasConnection(mdblistService), !Task.isCancelled,
              mdblistKeyGeneration == generation else { return }
        // Nur ein vertrauenswürdiger Treffer mit gültiger Nummer geht in den Offline-Zustand: Ein
        // schwacher brächte sonst sein TMDB-Szenenbild mit und verdrängte das Anbieterplakat. Ohne ihn bleibt der
        // Offline-Kopf wie bisher; die Zuordnung der Seite bleibt die eine Wahrheit für die Wertungen.
        guard DetailRatingsSubject.identity(of: known) != nil else { return }
        isOfflineHead = true // im selben Zug wie der Treffer: Sein Wertungslauf liest nur den Speicher
        tmdbState = SeriesTMDBState.adopting(known, over: tmdbState)
        await adoptStoredRatings()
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
