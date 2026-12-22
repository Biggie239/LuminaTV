import Foundation
import IPTVMetadata
import IPTVProviders

/// **App-weiter Sitzungsspeicher der Detailseiten** (B-709).
///
/// Bis hierher holte jede Detailseite ihre Daten bei JEDEM Öffnen erneut beim Anbieter — auch
/// beim Zurückgehen auf denselben Titel. B-711 hat gezeigt, was daran teuer ist: nicht das Lesen
/// aus der lokalen Datenbank (0 ms), sondern der Netzweg. Der Panel-Aufruf entfällt jetzt, solange
/// die Quelle unverändert ist.
///
/// **Was NICHT hier liegt:** Wiedergabe-Fortschritt und Download-Zustand. Beide sind lokal,
/// billig und müssen aktuell sein — sie werden bei jedem Öffnen frisch gelesen, unverändert.
///
/// Vorbild und Nachbar ist `ArtworkLoaderProvider` (B-660): ein Besitzer, über die Umgebung
/// gereicht, statt je Bildschirm ein eigener Speicher.
@MainActor @Observable
final class DetailMetadataStore {
    /// Was eine Film-Detailseite wiederverwenden darf: die Anbieterbasis, der TMDB-Treffer samt Güte und
    /// die reichen Angaben (Besetzung, Regie, Laufzeit, Altersfreigabe) — **getrennt, nicht verschmolzen**
    /// (B-902 PR 5a: Vorrang beim Lesen). Abgelegt wird nur ein **vollständiger** Stand (Treffer und
    /// reiche Angaben, Abruf nicht gescheitert); sonst wiederholt der nächste Besuch die Anreicherung.
    struct MovieState {
        let metadata: ItemMetadata
        /// Treffer samt reichen Angaben als **ein** Stand (`MovieTMDBState`).
        let tmdb: MovieTMDBState
    }

    /// Was eine Xtream-Serienseite wiederverwenden darf. Die Folgenliste steckt in
    /// `XtreamSeriesInfo` und wird damit mitgehalten (Nutzerentscheid 2026-08-13) — das weicht
    /// bewusst von der On-demand-Regel aus B-653 ab, die Folgen nur beim Öffnen holte.
    ///
    /// **TMDB-Stand (B-902 PR 5c):** `tmdb` (Treffer samt reichen Angaben als EIN Wert) ist nur gesetzt, wenn
    /// die Anreicherung **vollständig** war. `nil` heißt „nachholen": Der nächste Besuch hält die Folgenliste
    /// weiter (teuer), wiederholt aber die TMDB-Auflösung — ein unvollständiger Stand bleibt nie in der Sitzung hängen.
    struct SeriesState {
        let info: XtreamSeriesInfo
        let tmdb: SeriesTMDBState?
    }

    /// Deckel je Art. Großzügig genug für ein Stöbern über mehrere Titel, klein genug, dass der
    /// Speicher nicht mit dem Katalog wächst. Serien wiegen schwerer (ganze Folgenlisten).
    private static let movieCapacity = 40
    private static let seriesCapacity = 12

    private var movies = DetailSessionCache<MovieState>(capacity: movieCapacity)
    private var series = DetailSessionCache<SeriesState>(capacity: seriesCapacity)
    private var seenCatalogGenerations: [UUID: Int] = [:]
    private let catalogGeneration: DetailCatalogGeneration

    init(catalogGeneration: DetailCatalogGeneration = .shared) {
        self.catalogGeneration = catalogGeneration
    }

    func movieState(for key: DetailSessionKey) -> MovieState? {
        dropIfCatalogGenerationChanged(sourceID: key.sourceID)
        return movies.value(for: key)
    }

    /// Legt den Stand nur ab, wenn die Katalogzahl noch die vom Start des Laufs ist.
    func store(_ state: MovieState, for key: DetailSessionKey, generation: Int) {
        dropIfCatalogGenerationChanged(sourceID: key.sourceID)
        guard generation == catalogGeneration.current(for: key.sourceID) else { return }
        movies.store(state, for: key)
    }

    func seriesState(for key: DetailSessionKey) -> SeriesState? {
        dropIfCatalogGenerationChanged(sourceID: key.sourceID)
        return series.value(for: key)
    }

    func store(_ state: SeriesState, for key: DetailSessionKey, generation: Int) {
        dropIfCatalogGenerationChanged(sourceID: key.sourceID)
        guard generation == catalogGeneration.current(for: key.sourceID) else { return }
        series.store(state, for: key)
    }

    func currentCatalogGeneration(for sourceID: UUID) -> Int {
        catalogGeneration.current(for: sourceID)
    }

    /// Verwirft ALLE Stände. Aufrufer ist der Wechsel der aktiven Quelle (`AppRootView`).
    ///
    /// Bewusst alles und nicht nur die verlassene Quelle: Zugesagt ist „verworfen beim
    /// Quellenwechsel". Nach dem Schlüssel allein wären die Stände der alten Quelle nur verdeckt
    /// und kämen beim Zurückwechseln wieder hervor.
    func removeAll() {
        movies.removeAll()
        series.removeAll()
        seenCatalogGenerations.removeAll()
    }

    /// Verwirft die Stände EINER Quelle. Aufrufer ist `onCatalogDidUpdate`: die lokale,
    /// sofortige Räumung. Andere Fenster folgen über die app-weite Zahl.
    func remove(sourceID: UUID) {
        movies.remove(sourceID: sourceID)
        series.remove(sourceID: sourceID)
        seenCatalogGenerations[sourceID] = catalogGeneration.current(for: sourceID)
    }

    /// Andere Fenster und laufende Ladevorgänge sehen dieselbe Zahl. Hat sie sich erhöht,
    /// sind die gehaltenen Stände dieser Quelle veraltet.
    private func dropIfCatalogGenerationChanged(sourceID: UUID) {
        let current = catalogGeneration.current(for: sourceID)
        guard seenCatalogGenerations[sourceID] != current else { return }
        movies.remove(sourceID: sourceID)
        series.remove(sourceID: sourceID)
        seenCatalogGenerations[sourceID] = current
    }
}

/// **Der TMDB-Stand einer Film-Detailseite: Treffer und seine reichen Angaben als EIN Wert**.
/// Besetzung, Laufzeit und Altersfreigabe gehören zu genau einem Werk; als zwei getrennte Zustände konnte ein
/// Wechsel des Treffers (erste lokale Lesung, Panel-Basis) kurz Titel und Plakat von Film B mit der Besetzung
/// und FSK von Film A zeigen. Wer den Treffer ändert, ändert hier zwangsläufig auch die reichen Angaben.
struct MovieTMDBState: Equatable {
    let match: TMDBMatch
    /// Gehört immer zu `match` (Werknummer und Medienart); `nil`, solange sie nicht vorliegen.
    let rich: TMDBRichDetail?

    /// Ein neuer Treffer: Die reichen Angaben bleiben nur, wenn Werknummer **und** Medienart gleich sind.
    func replacing(match newMatch: TMDBMatch) -> MovieTMDBState {
        let sameWork = match.details.tmdbID == newMatch.details.tmdbID
            && match.details.mediaType == newMatch.details.mediaType
        return MovieTMDBState(match: newMatch, rich: sameWork ? rich : nil)
    }

    /// Ein vorläufiger Treffer (lokale Lesung, Basis steht): `nil` lässt den Stand unverändert.
    static func adopting(_ match: TMDBMatch?, over current: MovieTMDBState?) -> MovieTMDBState? {
        guard let match else { return current }
        return current?.replacing(match: match) ?? MovieTMDBState(match: match, rich: nil)
    }

    /// Das endgültige Ergebnis: Treffer und reiche Angaben stammen aus demselben Lauf. Kein Treffer, kein Stand.
    static func resolved(match: TMDBMatch?, rich: TMDBRichDetail?) -> MovieTMDBState? {
        match.map { MovieTMDBState(match: $0, rich: rich) }
    }
}

/// Der TMDB-Stand einer Serien-Detailseite: dieselbe Form wie beim Film (Treffer und reiche Angaben als EIN Wert)
/// — Besetzung, Regie und FSK gehören zu genau einem Werk, ein Wechsel des Treffers ändert
/// zwangsläufig auch die reichen Angaben.
typealias SeriesTMDBState = MovieTMDBState
