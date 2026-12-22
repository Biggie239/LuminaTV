import Foundation
import SwiftData
import IPTVModels

public enum ModelContainerFactory {
    /// Alle über CloudKit synchronisierten User-Daten-Modelle. `Profile` ist seit B-440 DEPRECATED
    /// (aktive Quelle statt Profil) und wird nie mehr geschrieben/gelesen — bleibt aber hier gelistet,
    /// damit das synchronisierte Schema gegenüber Bestands-Stores unverändert bleibt
    /// (nicht-additives Entfernen könnte den App-Start brechen).
    public static let syncedTypes: [any PersistentModel.Type] = [
        Source.self, Profile.self, FavoriteChannel.self, WatchProgress.self, ChannelOverride.self,
        HiddenGroup.self,
        // B-743: Die Nachricht „auf einem anderen Gerät wurde zurückgesetzt". Additiv ans ENDE
        // gehängt — neue, leere Tabelle, also eine Lightweight-Migration. Sie ist der einzige
        // synchronisierte Typ, den der Reset ausdrücklich NICHT löscht (sonst löschte er seine
        // eigene Nachricht); die Begründung steht am Typ und die Einordnung in
        // `ResetWriteCoverage`.
        ResetSignal.self,
        // B-834: Als Favorit markierte Kategorien. Additiv ans ENDE — neue, leere Tabelle, also
        // eine Lightweight-Migration. Vor dem nächsten TestFlight-/App-Store-Upload muss
        // `CD_FavoriteGroup` per „Deploy Schema Changes" nach Production (sonst scheitern alle
        // Exports, B-752).
        FavoriteGroup.self,
        // B-905 PR 1: Änderungszeilen der EPG-Quellen-Liste. Additiv ans ENDE gehängt — neue, leere
        // Tabelle, also eine Lightweight-Migration. Nur eingefügt, nie geändert (Plan §3.1). Vor dem
        // nächsten TestFlight-/App-Store-Upload muss `CD_EPGSourceChange` per „Deploy Schema
        // Changes" nach Production (sonst scheitern alle Exports, B-752).
        EPGSourceChange.self
    ]

    /// Lokale Cache-Modelle (M3U/Xtream-Import, EPG, TMDB-Anreicherung) — NIE über CloudKit
    /// synchronisiert.
    public static let localTypes: [any PersistentModel.Type] = [
        CachedChannel.self, CachedProgramme.self, CachedEnrichment.self, CachedChannelGroup.self,
        CachedSourceMeta.self, CacheOwnershipMigrationState.self, CachedSeries.self,
        CachedSeriesDerivation.self,
        // B-707: Feed-Sendername → Feed-Kennung, damit Sender auch dann ihr Programm finden, wenn
        // der Anbieter seine Kennungen unsauber vergibt. Rein lokal wie der ganze
        // Programmführer-Cache (Regel 3); neue, leere Tabelle, also eine Lightweight-Migration
        // ohne Indexaufbau über Bestände.
        CachedEPGChannelName.self,
        // B-628: Folgen-Beschreibungen von TMDB, eine Zeile je abgerufener Staffel — rein lokal
        // wie die uebrige Anreicherung (Regel 3).
        CachedSeasonEnrichment.self,
        // B-624: Offline-Downloads. Rein geraetelokal und NIE in `syncedTypes` — eine Datei, die
        // es nur auf diesem Geraet gibt, darf nicht als Zeile auf ein anderes wandern. Additiv
        // ans Ende gehaengt: fuer Bestandsinstallationen eine Lightweight-Migration des lokalen
        // Stores (neue Tabelle, kein Bestandstyp geaendert), der CloudKit-Teil bleibt unberuehrt.
        DownloadedMedia.self,
        // B-641: Überholte Versuchskennungen bleiben bis zu ihrer terminalen Meldung lokal
        // adressierbar. Eigene additive Tabelle, damit auch mehrere Kaltstarts keinen Vorgänger
        // überschreiben; nie CloudKit, weil Zeile und Datei gerätelokal sind.
        DownloadAttemptAlias.self,
        // B-699: Neue Eltern-/Versuchsstruktur und wiederaufnehmbarer Reset. Die beiden alten
        // Typen bleiben feldidentisch registriert, damit Bestands-Stores vor dem Reset öffnen.
        OfflineDownload.self, DownloadAttempt.self, DownloadStorageMigrationState.self,
        // B-726 PR 1/2: Die kurzlebige Erinnerung an verschwundene M3U-Episoden (siehe Typ-Doku).
        // Additiv ans Ende gehängt — neue, leere Tabelle, also eine Lightweight-Migration ohne
        // Indexaufbau über Bestände. Rein lokal wie der übrige M3U-Cache (Regel 3); der
        // Schreibpfad liegt seit PR 2 in Phase ③ des Katalog-Umschwenks
        // (`ChannelCacheRepository+CatalogGenerations.swift`).
        CachedSeriesEpisodeMemory.self,
        // B-822 PR 4: Film-Beschreibung des Xtream-Anbieters (`get_vod_info`), je (Quelle, Stream).
        // Additiv ans Ende gehängt — neue, leere Tabelle, also eine Lightweight-Migration des
        // lokalen Stores. Rein lokal wie der übrige Anreicherungs-Cache (Regel 3).
        CachedProviderDetail.self,
        // B-822 PR 3: TheTVDB-Anreicherung (Titel) und Folgen-Texte (je Staffel), Nachfolger von
        // `CachedEnrichment`/`CachedSeasonEnrichment`. Additiv ans Ende gehängt — zwei neue, leere
        // Tabellen, also eine Lightweight-Migration des lokalen Stores. Rein lokal (Regel 3).
        // Seit B-902 PR 8 ohne Schreiber; nur `LegacyEnrichmentPurge` leert sie.
        CachedTitleEnrichment.self, CachedSeasonTitleEnrichment.self,
        // B-823: Folgenliste geöffneter Xtream-Serien für den Offline-Fall, je (Quelle, Serie).
        // Additiv ans Ende gehängt — neue, leere Tabelle, also eine Lightweight-Migration des
        // lokalen Stores. Rein lokal (Regel 3).
        CachedSeriesEpisodeList.self,
        // B-902 PR 2: TMDB-Anreicherung für 2.0 (Titel) und Folgen (je Staffel). Additiv ans Ende
        // gehängt — zwei neue, leere Tabellen, also eine Lightweight-Migration des lokalen Stores.
        // Rein lokal (Regel 3); noch nicht verdrahtet. Neue Tabellen statt der 1.1-Tabellen, weil
        // 1.2 bis 1.4 jene bei jedem Start leeren (Plan 6.1).
        CachedTMDBTitle.self, CachedTMDBSeason.self,
        // B-909 PR 1: MDBList-Wertungen (eine Zeile je TMDB-Werk). Additiv ans Ende gehängt — neue,
        // leere Tabelle, also eine Lightweight-Migration des lokalen Stores. Rein lokal (Regel 3);
        // noch nicht verdrahtet.
        CachedMDBListRating.self,
        // B-904 PR 1: Senderlogos aus dem Programmführer-Feed (`<channel><icon src>`), je Quelle,
        // Generation und kanonischer Kennung. Additiv ans Ende gehängt — neue, leere Tabelle, also
        // eine Lightweight-Migration des lokalen Stores ohne Indexaufbau über Bestände. Rein lokal
        // wie der gesamte Programmführer-Cache (Regel 3); kein Feld an Kanal oder Schnappschuss.
        CachedEPGChannelIcon.self,
        // B-907 PR 2: Abschnittsmarken (Intro, Rückblick, Abspann) je Folge, Zwischenspeicher des
        // Abschnittsdienstes. Additiv ans Ende gehängt — neue, leere Tabelle, also eine
        // Lightweight-Migration des lokalen Stores. Rein lokal (Regel 3); noch nicht verdrahtet.
        CachedEpisodeSegments.self,
        // B-908 P3: Die zuletzt gewählte Fassung je Titel und Gerät (E3). Additiv ans Ende gehängt —
        // neue, leere Tabelle, also eine Lightweight-Migration des lokalen Stores. Rein lokal
        // (Regel 3); nie CloudKit, weil jedes Gerät seine Fassung selbst wählt.
        TitleVersionChoice.self,
        // B-905 Stufe 2: Kennungsliste je Bestand und Generation (Plan §21). Additiv ans Ende
        // gehängt, NACH `TitleVersionChoice` — neue, leere Tabelle, also eine Lightweight-Migration
        // des lokalen Stores. Rein lokal (Regel 3); nie CloudKit.
        CachedEPGChannelList.self
    ]

    public static var syncedSchema: Schema { Schema(syncedTypes) }
    public static var localSchema: Schema { Schema(localTypes) }
    public static var fullSchema: Schema { Schema(syncedTypes + localTypes) }

    /// Dieselbe Kennung wie in den Entitlements — eine Stelle, damit Statusanzeige
    /// und Container-Aufbau nicht auseinanderlaufen können (B-729).
    public static let cloudKitContainerID = "iCloud.de.lokalwerk.iptv"

    /// Produktions-Container: zwei Configurations unter einem gemeinsamen Schema —
    /// synced (CloudKit private DB) für User-Daten, local (kein CloudKit) für Cache/EPG.
    ///
    /// `syncEnabled: false` öffnet dieselbe `"synced"`-Store-Datei ohne Spiegel (B-729). Es
    /// wird dabei nichts gelöscht und nichts umgezogen — nur der CloudKit-Anteil entfällt.
    ///
    /// Den Wert reicht der Aufrufer herein, und zwar **ohne Vorgabe**: Produktiv gibt es genau
    /// einen Aufrufer, `ModelContainerBootstrap.load`, und der übergibt den eingefrorenen Modus
    /// aus `CloudKitSyncPreference`. Eine Vorgabe „an" wäre die stille Abkürzung, die den
    /// Schalter aushebelt — ein späterer `makeContainer()` ohne Argument spiegelte wieder und
    /// könnte im selben Prozess den zweiten Container mit anderer `cloudKitDatabase` erzeugen,
    /// den der eingefrorene Modus gerade verhindert.
    /// **Wo die Store-Dateien liegen, entscheidet eine Berechtigung, keine Codezeile (B-761).**
    /// Beide Configurations lassen `groupContainer` auf der Vorgabe `.automatic`. Laut Apple
    /// nutzt SwiftData damit den *primären App-Gruppen-Container*, sobald das Target ein
    /// `com.apple.security.application-groups`-Entitlement trägt — sonst den App-Container.
    /// Heute trägt nur das tvOS-Target (und die Top-Shelf-Erweiterung) die Gruppe
    /// `group.de.lokalwerk.iptv` (seit B-747, TestFlight-Build 6); auf Apple TV liegen `synced.store`
    /// und `local.store` deshalb im Gruppen-Container, auf iPhone und iPad im App-Container. Wer
    /// das Entitlement entfernt, die Gruppe umbenennt oder sie dem iOS-Target hinzufügt,
    /// **verschiebt damit den Speicher**, ohne diese Datei anzufassen. Ob SwiftData dabei
    /// migriert oder CloudKit den Bestand neu aufbaut, ist nicht belegt (Pflichtpunkt in B-304
    /// vor dem ersten Release). Bewusst kein explizites `groupContainer:` — ein ausdrücklicher
    /// Wert, der vom heutigen Ort abweicht, wäre genau der Umzug, den dieser Absatz verhindert.
    public static func makeContainer(
        cloudKitContainerID: String = cloudKitContainerID,
        syncEnabled: Bool
    ) throws -> ModelContainer {
        let synced = makeSyncedConfiguration(
            cloudKitContainerID: cloudKitContainerID,
            syncEnabled: syncEnabled
        )
        let local = makeLocalConfiguration()
        return try ModelContainer(for: fullSchema, configurations: synced, local)
    }

    /// Die lokale Configuration (Cache, EPG, Anreicherung, Download-Liste) — nie CloudKit.
    ///
    /// Eine Stelle für Container-Aufbau, Probe und Store-Löscher (B-871): Der Ort der Datei wird
    /// aus genau dieser Configuration abgeleitet (`.url`), nie hart kodiert.
    public static func makeLocalConfiguration() -> ModelConfiguration {
        makeLocalConfiguration(url: nil)
    }

    /// Nur für Tests: dieselbe Configuration an einem Wegwerf-Ort. `url: nil` ist der
    /// Produktionsort (App- bzw. Gruppen-Container, siehe `makeContainer`).
    static func makeLocalConfiguration(url: URL?) -> ModelConfiguration {
        guard let url else {
            return ModelConfiguration("local", schema: localSchema, cloudKitDatabase: .none)
        }
        return ModelConfiguration("local", schema: localSchema, url: url, cloudKitDatabase: .none)
    }

    /// Öffnet **nur** den lokalen Store in einem eigenen Container und gibt ihn vor der Rückgabe
    /// wieder frei (B-871). Nie der synchronisierte Store: ein zweiter Container mit anderem
    /// CloudKit-Modus im selben Prozess wäre genau die Divergenz, die der eingefrorene Modus
    /// ausschließt.
    ///
    /// Synchron und blockierend (Migration kann Sekunden dauern) — nicht auf dem MainActor
    /// aufrufen. Eine anstehende lokale Migration läuft dabei bereits (harmlos).
    public static func probeLocalStore() -> LocalStoreProbe {
        probeLocalStore(configuration: makeLocalConfiguration())
    }

    /// Nur für Tests: Probe gegen eine beliebige (Wegwerf-)Configuration.
    static func probeLocalStore(configuration: ModelConfiguration) -> LocalStoreProbe {
        do {
            let container = try ModelContainer(for: localSchema, configurations: configuration)
            withExtendedLifetime(container) {}
            return .opens
        } catch {
            return .fails(code: (error as NSError).code)
        }
    }

    /// Eigener Bauschritt, damit der Schalter prüfbar ist, ohne einen echten Store anzulegen:
    /// `ModelConfiguration.cloudKitContainerIdentifier` ist ablesbar, der fertige Container
    /// dagegen schriebe auf den Produktionspfad des Testprozesses.
    ///
    /// `url` ist nur für Tests und den Schutz des Store-Löschers (B-871): `nil` ist der
    /// Produktionsort.
    static func makeSyncedConfiguration(
        cloudKitContainerID: String = cloudKitContainerID,
        syncEnabled: Bool,
        url: URL? = nil
    ) -> ModelConfiguration {
        let database: ModelConfiguration.CloudKitDatabase =
            syncEnabled ? .private(cloudKitContainerID) : .none
        guard let url else {
            return ModelConfiguration("synced", schema: syncedSchema, cloudKitDatabase: database)
        }
        return ModelConfiguration(
            "synced", schema: syncedSchema, url: url, cloudKitDatabase: database
        )
    }

    /// Test-/Preview-Container: rein In-Memory, kein CloudKit, kennt alle Typen (synced + local).
    ///
    /// `cloudKitDatabase` muss ausdrücklich `.none` sein. Die Vorgabe ist `.automatic` —
    /// im App-Prozess (Hosted-Tests, Previews) liest SwiftData dann die iCloud-Entitlements
    /// und prüft das Schema als CloudKit-Spiegel. `OfflineDownload.attempts` ist bewusst
    /// nicht optional und fällt dort durch. Im Paket-Testbündel ohne Entitlement fällt
    /// das nicht auf.
    public static func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(
            schema: fullSchema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: fullSchema, configurations: config)
    }
}
