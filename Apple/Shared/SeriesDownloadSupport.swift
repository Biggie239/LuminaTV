import Foundation
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads

/// Die Download-Anbindung der Serien-Detailseiten (B-624, PR 5).
///
/// **Warum ein eigener Helfer und keine Kopie je Screen:** Xtream- und M3U-Serien zeigen dieselbe
/// Episodenzeile, brauchen also dieselbe Zuordnung „Folge → Download-Zeile" und dieselben
/// Aktionen. Zweimal geschrieben liefen sie auseinander — und die Zuordnung ist genau die Stelle,
/// an der ein Fehler eine fremde Folge löschen ließe.
@MainActor
struct SeriesDownloadSupport {
    let rows: [OfflineDownload]
    let sourceID: UUID?
    let networkClass: DownloadNetworkClass?

    /// Die sicher gelesenen Download-Werte **einer Auswertung**.
    ///
    /// Wird einmal an der Stelle erzeugt, die die Episodenliste aufbaut, und an Episodenzeilen,
    /// Staffelplan, `hasDownloadRows` und Artwork-Schlüssel weitergereicht: zwei Fetches je
    /// Auswertung, nicht zwei je Folge. Reiner Wert, kein Zustand und kein Cache über
    /// Auswertungen hinweg — jede neue Auswertung liest neu.
    struct Snapshots {
        let all: [DownloadSnapshot]
        let sourceID: UUID?

        /// Die Zeile zu genau dieser Folge. Identität wie überall: Stream, Quelle, Art.
        func snapshot(forStreamID streamID: String) -> DownloadSnapshot? {
            guard let sourceID else { return nil }
            return all.first {
                $0.streamID == streamID && $0.sourceID == sourceID && $0.kind == .series
            }
        }
    }

    /// Liest den Bestand einmal gebündelt (höchstens zwei Fetches), siehe `Snapshots`.
    func snapshots(onFetch: () -> Void = {}) -> Snapshots {
        Snapshots(
            all: DownloadSnapshot.liveSnapshots(from: rows, onFetch: onFetch), sourceID: sourceID
        )
    }

    /// Die Zeile zu genau dieser Folge — für **einzelne** Zugriffe (Tipp-Handler). Wer mehrere
    /// Folgen auswertet, liest einmal `snapshots()` und fragt dort.
    func snapshot(forStreamID streamID: String) -> DownloadSnapshot? {
        guard let sourceID else { return nil }
        // Erst die Identität über skalare Felder, dann die Sicherheitsprüfung nur für den Treffer.
        return rows
            .first { $0.streamID == streamID && $0.sourceID == sourceID && $0.kind == .series }
            .flatMap { DownloadSnapshot($0) }
    }

    func seasonPlan(
        visible: [SeriesEpisodePresentation], canStartNewAttempt: Bool,
        snapshots: Snapshots? = nil
    ) -> SeriesSeasonDownloadPlan? {
        guard let sourceID else { return nil }
        return SeriesSeasonDownloadPlan(
            visibleEpisodes: visible.map(\.episode),
            downloads: (snapshots ?? self.snapshots()).all,
            sourceID: sourceID,
            canStartNewAttempt: canStartNewAttempt
        )
    }

    func hasDownloadRows(
        for visible: [SeriesEpisodePresentation], snapshots: Snapshots? = nil
    ) -> Bool {
        let snapshots = snapshots ?? self.snapshots()
        return visible.contains { snapshots.snapshot(forStreamID: $0.episode.streamID) != nil }
    }

    static func seasonMenuTitle(
        plan: SeriesSeasonDownloadPlan,
        isNumberedSeason: Bool,
        hasDownloadRows: Bool
    ) -> String {
        if plan.offline == plan.total, plan.total > 0 {
            return isNumberedSeason
                ? String(localized: "Staffel offline")
                : String(localized: "Folgen offline")
        }
        if !hasDownloadRows {
            return isNumberedSeason
                ? String(localized: "Staffel laden")
                : String(localized: "Folgen laden")
        }
        return String(localized: "\(String(plan.offline)) von \(String(plan.total)) offline")
    }

    static func seasonStartDecision(
        prompt: DownloadStartPrompt,
        networkClass: DownloadNetworkClass?
    ) -> (allowsCellular: Bool, mode: SeasonDownloadPromptState.StartMode) {
        switch prompt {
        case let .start(allowsCellular):
            let mode: SeasonDownloadPromptState.StartMode = switch networkClass {
            case .unrestricted: .wifi
            case .expensive: allowsCellular ? .cellular : .waitForWifi
            case .offline, nil: .queued
            }
            return (allowsCellular, mode)
        case .askCellular:
            return (false, .waitForWifi)
        }
    }

    /// Trennt die eingefrorenen Ziele in das, was diese Sammelaktion wirklich startet, und das,
    /// was sie ausnimmt. Die Regel und ihre Begründung stehen in `DownloadPolicy.seasonStartDefers`.
    ///
    /// **Die gestartete Liste kann nicht leer werden.** Ausgenommen wird nur bei einer Entscheidung
    /// ohne Mobilfunk-Freigabe, und die entsteht ausschließlich, wenn nicht alle Ziele ihre
    /// Freigabe schon tragen (siehe `seasonStartPrompt`-Aufruf). Mindestens ein Ziel bleibt also
    /// immer übrig.
    static func seasonStartTargets(
        _ targets: [SeriesSeasonDownloadTarget],
        decidedAllowsCellular: Bool,
        networkClass: DownloadNetworkClass?
    ) -> (started: [SeriesSeasonDownloadTarget], deferredCellular: Int) {
        var started: [SeriesSeasonDownloadTarget] = []
        var deferred = 0
        for target in targets {
            if DownloadPolicy.seasonStartDefers(
                existingAllowsCellular: target.existingAllowsCellular,
                decidedAllowsCellular: decidedAllowsCellular,
                on: networkClass
            ) {
                deferred += 1
            } else {
                started.append(target)
            }
        }
        return (started, deferred)
    }

    static func seasonActionsAccessibility(plan: SeriesSeasonDownloadPlan) -> String {
        var actions: [String] = []
        if plan.canStartNewAttempt
            && (!plan.newStreamIDs.isEmpty || !plan.retryableIDs.isEmpty) {
            actions.append(String(localized: "Restliche Folgen herunterladen"))
        }
        if !plan.stoppableIDs.isEmpty {
            actions.append(String(localized: "Staffel-Downloads stoppen"))
        }
        if plan.activeCount == 0, !plan.removableIdleIDs.isEmpty {
            actions.append(String(localized: "Staffel entfernen"))
        }
        if plan.permanentlyUnavailableCount > 0 {
            actions.append(
                CountedText.downloadPermanentlyUnavailable(plan.permanentlyUnavailableCount)
            )
        }
        return actions.joined(separator: ", ")
    }

    static func seasonRemovalNotice(
        protectedTitles: [String], notApplicableCount: Int
    ) -> String? {
        var messages: [String] = []
        if !protectedTitles.isEmpty {
            messages.append(
                String(
                    localized: "Wegen laufender Wiedergabe erhalten: \(String(protectedTitles.joined(separator: ", ")))."
                )
            )
        }
        if notApplicableCount > 0 {
            messages.append(
                CountedText.downloadsUnchanged(notApplicableCount)
            )
        }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    /// Der Titel, der in der Downloads-Liste steht — mit Serienbezug, weil „Folge 3" allein dort
    /// nichts sagt.
    static func downloadTitle(seriesTitle: String, episodeTitle: String) -> String {
        EpisodeDisplayTitle.compose(seriesTitle: seriesTitle, episodeTitle: episodeTitle)
    }

    /// **Trägt fehlende Vorschaubilder der Download-Zeilen dieser Serie nach** (B-696).
    ///
    /// **Das Fenster, das damit zugeht:** Wer eine Folge einreiht, während die Anreicherung noch
    /// lädt, und die App in genau diesem Moment beendet, hat danach eine Zeile ohne Bild. Erst das
    /// Bild und dann die Zeile zu schreiben wäre der naheliegende Fix — er verzögert das Einreihen
    /// aber sichtbar und wurde verworfen. Stattdessen wird nachgetragen, wenn die App das Bild
    /// ohnehin zur Hand hat: hier, auf der Serienseite, wo der Nutzer nach dem Abwürgen ohnehin
    /// landet, weil er weitere Folgen einreihen will.
    ///
    /// **Warum hier und nicht (nur) in der Downloads-Liste:** Die Liste heilt bereits, aber nur
    /// wenn der Nutzer sie öffnet — und zwar online. Wer stattdessen weiter Folgen einreiht und
    /// dann offline geht, hat sie nie geöffnet und sieht Platzhalter.
    ///
    /// **Dieselbe Regel wie beim Einreihen und in der Liste**, nicht eine zweite: Die Entscheidung
    /// trifft `DownloadArtworkPlan` mit denselben Kandidaten. Ein vorhandenes Bild kann dabei nicht
    /// überschrieben werden — das garantiert die Ablage selbst, nicht diese Aufrufstelle.
    ///
    /// **Auch das Anbieterbild der Seite zählt**: Eine Zeile aus der Zeit vor B-695 hat
    /// keines festgehalten, und für eine Xtream-Folge ist diese Seite der einzige Ort, der es
    /// kennt — die Downloads-Liste darf den Katalog für Folgen nicht befragen. Ohne diesen
    /// Rückfall bliebe eine solche Zeile ohne TMDB-Treffer dauerhaft beim Platzhalter. Der
    /// Parameter hat bewusst **keinen Vorgabewert**: Er zwingt beide Anbieterwege zur Entscheidung,
    /// statt einen davon stillschweigend auszulassen.
    ///
    /// **Lokal zuerst**: Erst wenn mindestens eine ausgewählte Zeile tatsächlich kein
    /// gespeichertes Bild besitzt, wird die gemeinsame Serien-Anreicherung geladen. Das Öffnen
    /// einer bereits vollständig bebilderten Serie erzeugt damit keine unnötige TMDB-Arbeit.
    func backfillArtwork(
        scope: DownloadArtworkBackfillSelection.Scope,
        controller: DownloadUIController,
        providerSeriesArtworkURL: String?,
        seriesPosterURL: (String) async -> String?
    ) async {
        // **Nur die Zeilen DIESER Serie**. Die Auswahl liegt im Paket, weil sie hier
        // und in der Auslöse-Kennung gebraucht wird — zweimal geschrieben liefen sie auseinander.
        // Die Folgenmenge der offenen Seite gehört dazu: Gleichnamige M3U-Varianten teilen sich
        // den Titel, nicht aber die Stream-Kennungen. Nach einer Token-Rotation trägt zusätzlich
        // der tokenstabile Schlüssel — dieselbe Zweistufigkeit wie bei der Adressauflösung.
        let fehlende = await DownloadArtworkBackfillSelection.rowsWithoutStoredArtwork(
            in: DownloadSnapshot.liveSnapshots(from: rows), scope: scope
        ) { await controller.artworkURL($0) != nil }
        guard !fehlende.isEmpty else { return }
        // Einmal je Durchlauf, nicht je Zeile: Alle Folgen dieser Serie teilen sich das Cover.
        let poster = await seriesPosterURL(scope.seriesTitle)
        for schnappschuss in fehlende {
            guard !Task.isCancelled else { return }
            guard await controller.artworkURL(schnappschuss.id) == nil else { continue }
            let entschieden = DownloadArtworkPlan.posterURL(
                hasSeriesTitle: true,
                seriesPosterURL: poster,
                channelPosterURL: nil,
                channelLogoURL: DownloadArtworkPlan.providerArtworkCandidate(
                    rowValue: schnappschuss.providerArtworkURL,
                    pageValue: providerSeriesArtworkURL
                )
            )
            guard let entschieden, let url = URL(string: entschieden) else { continue }
            await controller.storeArtwork(schnappschuss.id, url)
        }
    }

    /// Task-Identität für das Nachtragen: Zeilenmenge **dieser** Serie, Verbindungslage und
    /// Bildregel. Ändert sich eine davon, läuft der Durchlauf erneut; sonst nicht. So bekommt ein
    /// offline beendeter Abruf beim Wiederkehren des Netzes einen neuen Anlass — und ein zunächst
    /// nicht möglicher TMDB-Nachschlag einen, sobald sich die Bildregel ändert.
    ///
    /// Über dieselbe Auswahl gebildet wie der Durchlauf selbst. Vorher filterte sie nur nach
    /// Quelle: Dann löste eine neue Folge von Serie B den Nachtrag der Seite von Serie A aus.
    func artworkBackfillKey(
        scope: DownloadArtworkBackfillSelection.Scope, artworkPolicy: String,
        snapshots: Snapshots? = nil
    ) -> String {
        DownloadArtworkBackfillSelection.taskKey(
            in: (snapshots ?? self.snapshots()).all, scope: scope,
            networkClass: networkClass, artworkPolicy: artworkPolicy
        )
    }

    func artworkBackfillScope(
        seriesTitle: String,
        episodeStreamIDs: Set<String>,
        episodeNormalizedKeys: Set<String> = []
    ) -> DownloadArtworkBackfillSelection.Scope {
        .init(
            sourceID: sourceID, seriesTitle: seriesTitle,
            episodeStreamIDs: episodeStreamIDs,
            episodeNormalizedKeys: episodeNormalizedKeys
        )
    }
}
