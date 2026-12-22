import IPTVMetadata
import IPTVPlayerSession
import IPTVProviders

/// B-533④ Task 2: Overlay-Kontext-Aufbau aus einer eigenen Datei — `SeriesDetailScreen.swift` und
/// `SeriesDetailScreen+Layout.swift` lagen bereits nah an der SwiftLint `type_body_length`/
/// `file_length`-Schwelle, eine zusätzliche berechnete Eigenschaft dort hätte sie gerissen (Muster
/// `MovieDetailScreen+PlayerOverlay.swift`, dieselbe Task).
extension SeriesDetailScreen {
    /// Poster/Backdrop + Genre + Kurzbeschreibung fürs tvOS-Overlay — aus **derselben Feld-Auswertung** wie die
    /// Seite (`seriesDisplay`, kein neuer Fetch) mit denselben **verfügbarkeitsgeprüften** Kandidaten: Ein tot
    /// gemeldetes Vorzugsplakat darf nicht bis in den Player durchreichen. `seriesLogoURL` deckt den Fall ab, in dem
    /// TMDB noch kein Poster lieferte. Der Titel des Players bleibt der Anbieter-Titel (`PlayableItem`). `liveZap`
    /// bleibt hier `nil` (nur Live-Kanäle zappen, Task 5/6).
    var overlayContext: PlayerOverlayContext {
        let store = artworkLoaderProvider.sharedArtworkStore
        return seriesDisplay.overlayContext(isUnavailable: { store.isPosterUnavailable($0) })
    }
}
