import Foundation
import SwiftUI
import IPTVDownloads
import IPTVMetadata
import IPTVModels
import IPTVSync

extension EnvironmentValues {
    /// **Die eine Abschnitts-Anbindung der App** (B-907 PR 5b): Der Bootstrap erzeugt sie genau einmal über dem
    /// lokalen Container (`AppBootstrapView.install`) und reicht sie hierüber an den Player weiter. Zwei Instanzen
    /// hätten zwei Tageszähler, zwei Plätze und zwei Pausen. `nil`, solange der Container nicht geladen ist, im
    /// Testmodus (DEBUG, Tests und UI-Tests) und nach einem Fehler beim Aufbau — dann verhält sich der Player wie
    /// ohne die Funktion.
    ///
    /// **Nur `PlayerScreen+Gate` und `AppRootView` lesen sie.** Detailseiten, Listen, Downloads-Liste und Top Shelf
    /// erhalten den Dienst nie; die Serien-Detailseiten schreiben höchstens den Serienkontext (`SeriesSegmentContext`)
    /// und reichen beim Anlegen eines Downloads nur die IMDb-Nummer an `DownloadUIController` weiter.
    @Entry var episodeSegmentService: EpisodeSegmentService?

    /// Das Freigabefenster des Abschnitts-Dienstes (`EpisodeSegmentClearance`): Netz, Phase und bestätigte
    /// Quellen unter einer Sperre. Die Quellen-Naht in `AppRootView` bestätigt die Quellenliste, die
    /// Einstellungen schreiben den Schalter über dieselbe Sperre (`SkipOfferSetting.set`).
    @Entry var episodeSegmentClearance: EpisodeSegmentClearance?

    /// Zähler für einen Wiederanlauf der Quellen-Naht nach einem gescheiterten Lesen bei der Rückkehr aus dem
    /// Hintergrund: Er steht im Trigger der Naht, ein neuer Wert startet sie neu — auch bei
    /// unveränderter Liste und unveränderter Phase.
    @Entry var episodeSegmentReopenRetry = 0
}

/// Brücke für den App-Reset (B-907 PR 6): Stellt den aktiven Download-Vorab-Abruf **sofort bei
/// Reset-Eintritt** ruhig — sowohl über `AppResetController.makeParticipants` als auch über
/// `AppResetController.quiesceDownloadsIfPresent` (inkl. Notlöschen und gescheiterter Resets, bei denen
/// `AppBootstrapView` gemountet bleibt).
@MainActor
enum SegmentDownloadPrefetchResetBridge {
    /// Der aktive Koordinator aus `AppBootstrapView.install` — schwach, weil die Ansicht der Besitzer ist.
    static weak var registered: EpisodeSegmentDownloadPrefetch?
}

struct SegmentDownloadPrefetchResetBarrier: AppResetQuiesceParticipating {
    func cancelInFlightWork() async {
        await MainActor.run {
            SegmentDownloadPrefetchResetBridge.registered?.revokeAll()
        }
    }
}

extension DownloadUIController {
    /// Aktuelle Epoche der Sammel-Widerrufe — für Staffelschleifen einmal vorab erfassen.
    func currentSegmentPrefetchEpoch() -> UInt64? {
        segmentPrefetch?.currentEpoch()
    }

    /// Reiht den Vorab-Abruf ein, wenn alle Voraussetzungen gelten: Serienfolge, verbindliche vertrauenswürdige
    /// IMDb-Nummer, gültige Staffel-/Folgennummer und unveränderte Epoche. Filme, Wiederholungen und Titel ohne
    /// verbindliche Referenz lösen nie einen Abruf aus.
    func prefetchSegmentsIfEligible(
        for snapshot: DownloadSnapshot,
        seed: DownloadRequestSeed,
        seriesIMDbID: String?,
        epoch: UInt64?
    ) {
        guard let segmentPrefetch,
              seed.kind == .series,
              snapshot.status == .queued || snapshot.status == .preparing || snapshot.status == .downloading,
              let seriesIMDbID,
              let numbering = seed.episodeNumbering,
              let reference = EpisodeSegmentReference(imdbID: seriesIMDbID, numbering: numbering)
        else { return }
        segmentPrefetch.enqueue(
            downloadID: snapshot.id,
            request: EpisodeSegmentRequest(sourceID: seed.sourceID, streamID: seed.streamID, reference: reference),
            ifEpoch: epoch
        )
    }
}
