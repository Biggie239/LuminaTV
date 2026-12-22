import Foundation
import SwiftData
import IPTVModels

/// Wie die Reset-Zusage für einen Typ getragen wird (B-728).
///
/// **Warum es diese Einteilung gibt.** „Alle Schreibstellen sind getort" ist eine Behauptung,
/// die niemand nachprüfen kann — `DownloadAttempt` etwa entsteht nicht über `insert`, sondern
/// über einen Anhang an `OfflineDownload.attempts`; ein Suchmuster über Einfüge-Aufrufe sähe
/// das nie. Statt Vollständigkeit zu behaupten, ordnet dieses Verzeichnis **jedem** Typ des
/// Schemas ausdrücklich eine Trageform zu. Der Abgleich gegen `ModelContainerFactory` in
/// `ResetWriteCoverageTests` fällt durch, sobald jemand eine neue Tabelle anlegt, ohne sie hier
/// einzuordnen.
///
/// Was das Verzeichnis **nicht** leistet: eine neue Schreibstelle an einer *bestehenden* Tabelle
/// fällt ihm nicht auf. Dafür steht `AppResetStep.sweep` als Laufzeitnetz.
enum ResetWriteTrageform: Equatable {
    /// Der Trichter speichert über `saveUnlessResetting()`. Ein Schreibvorgang nach der
    /// Sperre wirft sichtbar.
    case getorterTrichter(String)
    /// Kein Produktionsschreiber. Der Typ bleibt nur im Schema, damit Bestands-Stores öffnen.
    case keinSchreiber(String)
    /// Die Schreibwege hängen ausschließlich an bereits getorten Startwegen; Nachzügler
    /// deckt `AppResetStep.sweep`.
    case startgetortUndGefegt(String)
    /// Der Typ wird vom Reset **absichtlich nicht** gelöscht.
    ///
    /// Die einzige Trageform, die eine Ausnahme von der Löschabdeckung beschreibt statt einer
    /// Schreibdisziplin. Es gibt sie, damit `AppResetSyncedCoverage` ohne `ResetSignal`
    /// nachweislich eine Entscheidung ist und kein Vergessen (B-743).
    case bewusstNichtGeloescht(String)
}

enum ResetWriteCoverage {
    /// Jeder Typ aus `ModelContainerFactory.syncedTypes + localTypes`, genau einmal.
    static let byType: [(typeID: ObjectIdentifier, form: ResetWriteTrageform)] = [
        // --- synchronisiert: eine Wiederauferstehung reist über CloudKit auf jedes Gerät ---
        entry(Source.self, .getorterTrichter("SourceRepository")),
        entry(FavoriteChannel.self, .getorterTrichter("FavoriteRepository, TitleStamping")),
        entry(WatchProgress.self, .getorterTrichter("WatchProgressRepository (+Finished), TitleStamping")),
        entry(HiddenGroup.self, .getorterTrichter("HiddenGroupRepository")),
        entry(FavoriteGroup.self, .getorterTrichter("FavoriteGroupRepository")),
        entry(EPGSourceChange.self, .getorterTrichter("EPGSourceRepository")),
        entry(Profile.self, .keinSchreiber("seit B-440 abgelöst, nie mehr geschrieben")),
        entry(ChannelOverride.self, .keinSchreiber("kein Produktionsschreiber im Repo")),
        entry(
            ResetSignal.self,
            .bewusstNichtGeloescht(
                "B-743: Der Reset schreibt diese Zeile als LETZTEN Schritt und darf sie nicht "
                + "mitlöschen — sonst erreichte die Nachricht kein anderes Gerät. Geschrieben "
                + "wird ausschließlich im Broadcast-Schritt der Engine, mit eigenem `save()`."
            )
        ),

        // --- lokal: ein Rest verletzt die Zusage „wie frisch installiert" ---
        entry(CachedChannel.self, .getorterTrichter("ChannelCacheRepository")),
        entry(CachedProgramme.self, .getorterTrichter("ChannelCacheRepository, ProgrammeStore")),
        entry(CachedEPGChannelName.self, .getorterTrichter("ChannelCacheRepository")),
        entry(CachedEPGChannelIcon.self, .getorterTrichter("ChannelCacheRepository")),
        entry(CachedEPGChannelList.self, .getorterTrichter("ChannelCacheRepository")),
        entry(CachedSourceMeta.self, .getorterTrichter("ChannelCacheRepository")),
        entry(CacheOwnershipMigrationState.self, .getorterTrichter("ChannelCacheRepository")),
        entry(CachedSeries.self, .getorterTrichter("SeriesDirectory, SeriesDirectoryReheal")),
        entry(CachedSeriesDerivation.self, .getorterTrichter("SeriesDirectory")),
        entry(CachedChannelGroup.self, .getorterTrichter("ChannelGroupDirectory, ChannelGroupHeal")),
        entry(CachedEnrichment.self, .keinSchreiber("B-822 PR 6: TMDB-Cache von 1.1; nur der Aufräumlauf löscht, schreiben tut niemand")),
        entry(CachedSeasonEnrichment.self, .keinSchreiber("B-822 PR 6: TMDB-Cache von 1.1; nur der Aufräumlauf löscht, schreiben tut niemand")),
        entry(CachedProviderDetail.self, .getorterTrichter("ChannelCacheRepository+ProviderDetail")),
        entry(CachedTitleEnrichment.self, .keinSchreiber("B-902 PR 8: TheTVDB-Cache von 1.2–1.4; nur der Aufräumlauf löscht, schreiben tut niemand")),
        entry(CachedSeasonTitleEnrichment.self, .keinSchreiber("B-902 PR 8: TheTVDB-Cache von 1.2–1.4; nur der Aufräumlauf löscht, schreiben tut niemand")),
        entry(
            CachedSeriesEpisodeList.self,
            .getorterTrichter("ChannelCacheRepository+SeriesEpisodeList")
        ),
        entry(CachedTMDBTitle.self, .getorterTrichter("TMDBTitleStore")),
        entry(CachedTMDBSeason.self, .getorterTrichter("TMDBTitleStore+Episodes")),
        entry(CachedMDBListRating.self, .getorterTrichter("MDBListService")),
        entry(CachedEpisodeSegments.self, .getorterTrichter("EpisodeSegmentService")),
        entry(OfflineDownload.self, .getorterTrichter("DownloadRegistry")),
        entry(DownloadAttempt.self, .getorterTrichter("DownloadRegistry, Beziehungs-Anhang")),
        entry(DownloadStorageMigrationState.self, .getorterTrichter("DownloadStorageMigrator")),
        entry(
            CachedSeriesEpisodeMemory.self,
            .keinSchreiber("B-726 PR 1: Modell + Lösch-/Reset-Abdeckung vorgezogen, Schreibpfad folgt in PR 2")
        ),
        entry(TitleVersionChoice.self, .getorterTrichter("TitleVersionChoiceStore")),
        entry(DownloadedMedia.self, .keinSchreiber("Grabstein aus B-699")),
        entry(DownloadAttemptAlias.self, .keinSchreiber("Grabstein aus B-641"))
    ]

    static var classifiedTypes: Set<ObjectIdentifier> { Set(byType.map(\.typeID)) }

    private static func entry<T: PersistentModel>(
        _ type: T.Type, _ form: ResetWriteTrageform
    ) -> (typeID: ObjectIdentifier, form: ResetWriteTrageform) {
        (ObjectIdentifier(type), form)
    }
}
