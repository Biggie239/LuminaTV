import Foundation
import IPTVEPG
import IPTVModels
import IPTVProviders

/// Gemeinsamer Wert-Eingang für Player + Resolver — baubar aus einem Cache-Kanal ODER einer
/// Xtream-Episode. Trägt NIE eine credential-behaftete URL (ADR 0002): `streamURL` ist
/// ausschließlich der import-gecachte credential-freie M3U-Direktlink, niemals eine zur
/// Laufzeit vom `StreamURLResolver` aufgelöste Adresse.
///
/// `Identifiable`, damit SwiftUI-Views (`fullScreenCover(item:)`) das Item direkt binden können
/// (z.B. `SeriesDetailScreen` für den Episoden-Tap) — `id` kombiniert Quelle/Art/Stream-ID, da
/// `streamID` allein über Quellen/Kind-Grenzen hinweg kollidieren könnte (z.B. dieselbe
/// Episoden-ID in zwei verschiedenen Serien).
public struct PlayableItem: Sendable, Equatable, Identifiable {
    public let streamID: String
    public let title: String
    public let kind: ChannelKind
    public let containerExtension: String?
    public let streamURL: String?
    public let normalizedStreamKey: String?
    public let sourceID: UUID?
    /// Sender-Metadaten für das Live-Overlay. Bei Filmen und Episoden bleiben die Felder leer.
    public let logoURL: String?
    public let groupTitle: String?
    public let tvgID: String?
    /// B-707: Der Programmführer-Name der Playlist (`tvg-name`) — dieselbe Wertklasse wie `tvgID`
    /// darüber, also Sender-Metadaten für das Live-Overlay. Nur der Kanal-Init füllt ihn; ein
    /// Film, eine Episode oder ein Download hat kein `tvg-name`, und dort wäre er totes Datum.
    public let epgName: String?
    /// B-893 PR 2: EPG-Zeitversatz in Sekunden — reist wie `epgName` mit, siehe
    /// `CachedChannel.epgShiftSeconds`.
    public let epgShiftSeconds: Int?
    /// B-893 Teil 3: Radiosender — der Player zeigt dann statt des (leeren) Bildes eine
    /// Logo-Fläche. Nur der Kanal-Init füllt es.
    public let isRadio: Bool
    /// B-891: Archivtiefe in Tagen (0 = kein Archiv) — nur der Kanal-Init füllt es; Filme,
    /// Episoden und Downloads haben kein Senderarchiv.
    public let archiveDays: Int
    /// B-809: Anbieterbeschreibung aus der M3U-Zeile — nur Film-/Episode-Items aus dem Cache.
    public let plot: String?
    /// Serientitel OHNE Episoden-Zusatz (B-213) — NUR bei Episoden gesetzt (`title` trägt dort
    /// bereits die kombinierte Form `"Serie — Episode"`, siehe `init(episode:)`). Der Player
    /// braucht den reinen Serientitel separat, um beim Schreiben des Fortschritts den
    /// Weiterschauen-Titel-/Artwork-Snapshot am `WatchProgress` zu befüllen (kein Cache-Join für
    /// Episoden möglich). `nil` für Kanal-/Film-Items.
    public let seriesTitle: String?
    /// Die Download-Zeile, aus der dieses Item stammt — **nur eine Kennung, nie ein Pfad.**
    ///
    /// Der Player holt sich die Datei-URL damit zur Ladezeit über den Lease beim Coordinator.
    /// Eine URL oder ein Pfad im Item wäre der falsche Ort: Er würde veralten, sobald die Zeile
    /// entfernt oder erneut geladen wird, und er lüde jede View dazu ein, selbst einen Pfad zu
    /// bauen. Die Ablage kennt nur der Coordinator.
    ///
    /// `nil` bei jedem Online-Item; kein bestehender Aufrufer ändert sich.
    public let localDownloadID: UUID?
    /// **Die Identität der Elternserie** (B-876 PR 7b): Kennung der geöffneten Serienzeile — nur bei
    /// Xtream-Folgen gesetzt, die im Katalog keine eigene Zeile haben. Sie ist **ein Verweis, kein
    /// Beweis**: Die Zielprüfung der Sperre schlägt die Serienzeile in ihrer eigenen Klammer nach und
    /// urteilt über deren **heutige** Kategorie; fehlt die Zeile, ist die Folge gesperrt. Ein mitgeführter
    /// Gruppentitel taugte dafür nicht, weil er aus einer älteren Katalog-Generation stammen kann.
    public let parentSeriesStreamID: String?
    /// B-930 V1.2: Laufzeit der Folge in Sekunden, wie der Anbieter sie in `get_series_info` meldet
    /// (`duration_secs`) — nur bei Xtream-Folgen gesetzt, sonst `nil` (Filme liest der Player aus dem
    /// Anbieter-Cache). Dient allein dem Ende-Urteil der Engine (`MediaItem.expectedDuration`), nie der
    /// Anzeige oder dem Fortsetzpunkt (U4).
    public let expectedDurationSeconds: Int?
    /// **Staffel und Folge** (B-907, Plan 3.2/A9) — nur bei Folgen gesetzt und nur, wenn beide Zahlen bekannt
    /// und ≥ 1 sind; Filme, Kanäle und Downloads ohne Nummern tragen `nil`. Die Nummer reist mit dem Item bis zur
    /// Sitzung, damit sie die Referenz beim Abschnittsdienst bilden kann. `preferredPlaybackItem` übernimmt sie
    /// vom Online-Item auf das Download-Item (Falle V1).
    public let episodeNumbering: EpisodeNumbering?
    /// **Die behauptete Titel-Kennung** (B-908 P5a, Plan §29.2): Zu welchem Titel dieses Item nach dem Katalog
    /// gehört, als der Aufrufer es baute. Sie ist **ein Verweis, kein Beweis** — der Fortschrittsschreiber stempelt
    /// sie nur, wenn er sie im Tor gegen den Katalog von jetzt nachweist (`WatchProgressRepository+TitleStamp`).
    ///
    /// **Bei geschlossenem Build-Gate immer `nil`** (`claimedTitleKey`): Das Item ist dann wertgleich zu dem von
    /// vor P5a, auch im Vergleich. Nur Filme (aus der Katalogzeile), Xtream-Folgen (Kennung der geöffneten
    /// Serienzeile) und M3U-Folgen (Kennung der Verzeichniszeile) tragen eine; ein Download-Item nie (K5).
    public let titleKey: String?

    /// **Die Generation des Schreib-Tors bei Entstehung der Behauptung** (B-908 P5c): Die Behauptung gilt nur,
    /// solange das Tor dieselbe Generation hat; der Stempel prüft sie synchron vor dem Trichter. Ohne Behauptung 0; im
    /// Release-Build immer 0.
    public let titleKeyGeneration: Int

    /// Der eine Helfer der Behauptung: bei geschlossenem Build-Gate oder leerer Kennung `nil`.
    public static func claimedTitleKey(_ key: String?) -> String? { claimedTitle(key).key }

    /// Kennung **und** Generation aus einer Lesung des Tors. `generation` übernimmt die Generation eines älteren Items
    /// (Download-Item aus dem Online-Item), sonst gilt die von jetzt.
    static func claimedTitle(_ key: String?, generation: Int? = nil) -> (key: String?, generation: Int) {
        let gate = TitleGroupingReleaseGate.snapshot
        guard gate.isOpen, let key, !key.isEmpty else { return (nil, 0) }
        return (key, generation ?? gate.generation)
    }

    /// Ob die Kennung die einer Xtream-Folge ist (eigener Nummernraum, nie als Serienzeile nachschlagen);
    /// die Regel steht an `ContentLockTarget.isXtreamEpisode`.
    public var isXtreamEpisode: Bool {
        ContentLockTarget.isXtreamEpisode(
            kind: kind, seriesTitle: seriesTitle, normalizedStreamKey: normalizedStreamKey,
            parentSeriesStreamID: parentSeriesStreamID
        )
    }

    public var id: String { "\(sourceID?.uuidString ?? "-")/\(kind.rawValue)/\(streamID)" }

    /// Der Titel, den der Player **zeigt** (B-996): nur der Name, ohne Jahr und Anbieter-Zusätze wie „SD/CAM - “;
    /// bei Folgen schrumpft nur der Serienname, Live behält den Sendernamen.
    ///
    /// `title` bleibt der Rohname: Fortschritt, Titel-Kennung und Downloads arbeiten damit.
    public var playerTitle: String {
        switch kind {
        case .live: title
        case .vod: TitleSanitizer.shortTitle(title)
        case .series: EpisodeDisplayTitle.continueCardTitle(storedDisplayTitle: title, seriesTitle: seriesTitle)
        }
    }

    /// **Woran der Player diesen Sender im Programmführer festmacht** (B-707).
    ///
    /// **Der eine Baupunkt für beide Player-Wege**, und das ist der Zweck: Der Lade-Weg schreibt
    /// in den Now/Next-Speicher, das Overlay liest daraus — zwei Dateien, die denselben Schlüssel
    /// bilden müssen. Bis hierher rechneten beide unabhängig „getrimmte Kennung" aus; mit einer
    /// Namensliste dahinter wäre jede getrennte Berechnung die nächste Divergenz.
    ///
    /// `nil` bei allem, was kein Live-Sender ist — dort gibt es weder Kennung noch Namen, und die
    /// Aufrufer fragen ohnehin nur bei `.live`.
    public var epgChannelLookup: LiveProgrammeLayout.ChannelLookup? {
        LiveProgrammeLayout.channelLookup(
            tvgID: tvgID, name: title, epgName: epgName, shiftSeconds: epgShiftSeconds
        )
    }

    public init(
        streamID: String,
        title: String,
        kind: ChannelKind,
        containerExtension: String? = nil,
        streamURL: String? = nil,
        normalizedStreamKey: String? = nil,
        sourceID: UUID? = nil,
        logoURL: String? = nil,
        groupTitle: String? = nil,
        tvgID: String? = nil,
        epgName: String? = nil,
        epgShiftSeconds: Int? = nil,
        isRadio: Bool = false,
        archiveDays: Int = 0,
        plot: String? = nil,
        seriesTitle: String? = nil,
        localDownloadID: UUID? = nil,
        parentSeriesStreamID: String? = nil,
        expectedDurationSeconds: Int? = nil,
        episodeNumbering: EpisodeNumbering? = nil,
        titleKey: String? = nil,
        titleKeyGeneration: Int? = nil
    ) {
        (self.titleKey, self.titleKeyGeneration) = Self.claimedTitle(titleKey, generation: titleKeyGeneration)
        self.episodeNumbering = episodeNumbering
        self.parentSeriesStreamID = parentSeriesStreamID
        self.expectedDurationSeconds = expectedDurationSeconds
        self.streamID = streamID
        self.title = title
        self.kind = kind
        self.containerExtension = containerExtension
        self.streamURL = streamURL
        self.normalizedStreamKey = normalizedStreamKey
        self.sourceID = sourceID
        self.logoURL = logoURL
        self.groupTitle = groupTitle
        self.tvgID = tvgID
        self.epgName = epgName
        self.epgShiftSeconds = epgShiftSeconds
        self.isRadio = isRadio
        self.archiveDays = max(0, archiveDays)
        self.plot = plot
        self.seriesTitle = seriesTitle
        self.localDownloadID = localDownloadID
    }

    /// Aus einem Cache-Kanal-Snapshot (live/vod — für `.series`-Kanäle nutzt die UI stattdessen
    /// die Detail-Ansicht, siehe `SeriesDetailScreen`).
    ///
    /// **`seriesTitle` nur an Serien-Aufrufstellen setzen** (B-811): Live und Filme lassen den
    /// Vorgabewert `nil`. In der Snapshot-Init etwas zu raten würde Sender und Filme falsch
    /// einer „Serie" zuordnen.
    ///
    /// `directoryTitleKey` (B-908 P5a): die Kennung der Verzeichniszeile einer M3U-Serie, nur an der M3U-Serienseite
    /// gesetzt — die Folgenzeile selbst trägt keine (Plan 3.2.5). Ein Film trägt die Kennung seiner Katalogzeile.
    public init(
        channelSnapshot: CachedChannelSnapshot, title: String, seriesTitle: String? = nil,
        directoryTitleKey: String? = nil
    ) {
        (self.titleKey, self.titleKeyGeneration) = Self.claimedTitle(
            channelSnapshot.kind == .vod ? channelSnapshot.titleKey : directoryTitleKey)
        self.streamID = channelSnapshot.streamID
        self.title = title
        self.kind = channelSnapshot.kind
        self.containerExtension = channelSnapshot.containerExtension
        self.streamURL = channelSnapshot.streamURL
        self.normalizedStreamKey = channelSnapshot.normalizedStreamKey
        self.sourceID = channelSnapshot.sourceID
        self.logoURL = channelSnapshot.logoURL
        self.groupTitle = channelSnapshot.groupTitle
        self.tvgID = channelSnapshot.tvgID
        self.epgName = channelSnapshot.epgName
        self.epgShiftSeconds = channelSnapshot.epgShiftSeconds
        self.isRadio = channelSnapshot.isRadio
        self.archiveDays = channelSnapshot.archiveDays
        self.plot = channelSnapshot.plot
        self.seriesTitle = seriesTitle
        self.localDownloadID = nil
        self.parentSeriesStreamID = nil
        self.episodeNumbering = Self.numbering(
            kind: channelSnapshot.kind, season: channelSnapshot.seasonNumber, episode: channelSnapshot.episodeNumber
        )
        self.expectedDurationSeconds = nil
    }

    /// Die Nummer gibt es nur für Folgen (`.series`) und nur vollständig; alles andere ergibt `nil`.
    private static func numbering(kind: ChannelKind, season: Int?, episode: Int?) -> EpisodeNumbering? {
        guard kind == .series, let season, let episode else { return nil }
        return EpisodeNumbering(season: season, episode: episode)
    }

    /// Aus einer Xtream-Episode (+ Serien-Kontext): `streamID` ist die Episoden-ID, `kind` immer
    /// `.series`. `streamURL`/`normalizedStreamKey` bleiben `nil` — Episoden haben keine
    /// import-gecachte Direkt-URL (ADR 0002, nur über `StreamURLResolver` zur Laufzeit auflösbar).
    /// Episoden ohne `id` sind nicht spielbar (defensive Dekodierung in `XtreamEpisode`) → `nil`.
    ///
    /// `parentSeriesStreamID` ist die Kennung der geöffneten Serienzeile (B-876 PR 7b, s. Feld).
    /// Pflichtparameter ohne Vorgabewert, damit kein Aufrufer sie vergisst.
    ///
    /// `titleKey` (B-908 P5a): die Kennung der geöffneten Serienzeile, als Behauptung (s. `titleKey`); die Serienseite
    /// kennt sie von ihrem Einstieg. Ohne Wert (Vorgabe) trägt das Item keine.
    public init?(
        episode: XtreamEpisode, seriesTitle: String, sourceID: UUID?, parentSeriesStreamID: String?,
        titleKey: String? = nil
    ) {
        guard let episodeID = episode.id else { return nil }
        (self.titleKey, self.titleKeyGeneration) = Self.claimedTitle(titleKey)
        self.streamID = String(episodeID)
        if let episodeTitle = episode.title, !episodeTitle.isEmpty {
            self.title = EpisodeDisplayTitle.compose(seriesTitle: seriesTitle, episodeTitle: episodeTitle)
        } else {
            self.title = seriesTitle
        }
        self.kind = .series
        self.containerExtension = episode.containerExtension
        self.streamURL = nil
        self.normalizedStreamKey = nil
        self.sourceID = sourceID
        self.logoURL = nil
        self.groupTitle = nil
        self.tvgID = nil
        self.epgName = nil
        self.epgShiftSeconds = nil
        self.isRadio = false
        self.archiveDays = 0
        self.plot = nil
        self.seriesTitle = seriesTitle
        self.localDownloadID = nil
        self.parentSeriesStreamID = parentSeriesStreamID
        self.expectedDurationSeconds = episode.info?.durationSeconds.flatMap { $0 > 0 ? $0 : nil }
        self.episodeNumbering = Self.numbering(kind: .series, season: episode.season, episode: episode.episodeNum)
    }

    /// Vollständige Xtream-Episode für einen Download-Wunsch. Der sichtbare Titel kommt aus der
    /// Serienansicht, die Resolver-Metadaten aber direkt aus der Provider-Episode.
    public init?(downloadEpisode episode: XtreamEpisode, seriesTitle: String, displayTitle: String, sourceID: UUID?) {
        guard let episodeID = episode.id else { return nil }
        self.init(
            streamID: String(episodeID), title: displayTitle, kind: .series,
            containerExtension: episode.containerExtension, sourceID: sourceID, seriesTitle: seriesTitle,
            episodeNumbering: Self.numbering(kind: .series, season: episode.season, episode: episode.episodeNum)
        )
    }

    /// Vollständiger M3U-Episoden-Snapshot für einen Download-Wunsch. Anders als die Xtream-
    /// Episode trägt er zusätzlich die tokenstabile Resolver-Kennung.
    public init(downloadEpisode snapshot: CachedChannelSnapshot, seriesTitle: String, displayTitle: String) {
        self.init(
            streamID: snapshot.streamID, title: displayTitle, kind: snapshot.kind,
            containerExtension: snapshot.containerExtension, streamURL: snapshot.streamURL,
            normalizedStreamKey: snapshot.normalizedStreamKey, sourceID: snapshot.sourceID,
            plot: snapshot.plot, seriesTitle: seriesTitle,
            episodeNumbering: Self.numbering(
                kind: snapshot.kind, season: snapshot.seasonNumber, episode: snapshot.episodeNumber
            )
        )
    }

    /// Aus einer fertigen Download-Zeile.
    ///
    /// **Dieselbe Inhaltsidentität wie online**: `streamID`, `kind` und `sourceID` stammen
    /// unverändert aus der Zeile, damit der Fortschritt beider Wege auf denselben Eintrag
    /// schreibt — wer die Hälfte offline und die Hälfte online schaut, soll dort weitermachen,
    /// wo er aufgehört hat.
    ///
    /// `streamURL` bleibt `nil`: Die Zeile speichert keine Adresse (ADR 0002), und die lokale
    /// Datei kommt ohnehin über den Lease.
    public init(download: DownloadSnapshot) {
        // Ein reiner Download-Start trägt nie eine Kennung (K5); `preferredPlaybackItem` übernimmt sie vom Online-Item.
        self.titleKey = nil
        self.titleKeyGeneration = 0
        self.streamID = download.streamID
        self.title = download.displayTitle
        self.kind = download.kind
        self.containerExtension = download.containerExtension
        self.streamURL = nil
        self.normalizedStreamKey = download.normalizedStreamKey
        self.sourceID = download.sourceID
        self.logoURL = nil
        self.groupTitle = download.groupTitle
        self.tvgID = nil
        self.epgName = nil
        self.epgShiftSeconds = nil
        self.isRadio = false
        self.archiveDays = 0
        self.plot = nil
        self.seriesTitle = download.episodeSeriesTitle
        self.localDownloadID = download.id
        self.parentSeriesStreamID = download.parentSeriesStreamID
        self.expectedDurationSeconds = nil
        // Die Download-Zeile kennt keine Nummern; `preferredPlaybackItem` ergänzt sie vom Online-Item.
        self.episodeNumbering = nil
    }

    /// Bevorzugt ausschließlich die fertige Datei derselben Inhaltsidentität. Ein Player-Lease
    /// kann weiterhin auf den Online-Weg zurückfallen, falls die lokale Datei später fehlt.
    public static func preferredPlaybackItem(
        onlineItem: PlayableItem, download: DownloadSnapshot?
    ) -> PlayableItem {
        guard let download, download.status == .completed,
              download.streamID == onlineItem.streamID,
              download.sourceID == onlineItem.sourceID,
              download.kind == onlineItem.kind else { return onlineItem }
        let local = PlayableItem(download: download)
        // Falle V1: Die Nummer lebt nur am Online-Item und muss auf die lokale Datei mitgehen.
        return PlayableItem(
            streamID: local.streamID, title: local.title, kind: local.kind,
            containerExtension: local.containerExtension, streamURL: local.streamURL,
            normalizedStreamKey: local.normalizedStreamKey, sourceID: local.sourceID,
            logoURL: local.logoURL, groupTitle: local.groupTitle, tvgID: local.tvgID,
            epgName: local.epgName, epgShiftSeconds: local.epgShiftSeconds, isRadio: local.isRadio,
            archiveDays: local.archiveDays, plot: local.plot, seriesTitle: local.seriesTitle,
            localDownloadID: local.localDownloadID, parentSeriesStreamID: local.parentSeriesStreamID,
            expectedDurationSeconds: onlineItem.expectedDurationSeconds,
            episodeNumbering: onlineItem.episodeNumbering,
            // B-908 P5a: Die Behauptung des Online-Items gilt nur, wenn die gespeicherte Elternserie des
            // Downloads dieselbe ist wie die des Online-Items (bei Filmen und M3U-Folgen beide `nil`). Sonst mischte sie Kennung
            // und Nummer der einen mit der Elternserie der anderen Herkunft; abweichend oder unbekannt heißt keine Behauptung.
            titleKey: download.parentSeriesStreamID == onlineItem.parentSeriesStreamID ? onlineItem.titleKey : nil,
            titleKeyGeneration: onlineItem.titleKeyGeneration
        )
    }
}
