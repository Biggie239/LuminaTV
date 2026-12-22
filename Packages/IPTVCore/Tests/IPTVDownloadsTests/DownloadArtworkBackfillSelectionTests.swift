import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

private actor ArtworkLookupProbe {
    let storedID: UUID
    private(set) var checkedIDs: Set<UUID> = []

    init(storedID: UUID) {
        self.storedID = storedID
    }

    func hasStoredArtwork(_ id: UUID) -> Bool {
        checkedIDs.insert(id)
        return id == storedID
    }
}

/// **Welche Zeilen eine Serienseite nachtragen darf** (B-696).
///
/// Der Fund: Die Auswahl filterte nur nach Quelle. Die Seite von Serie A schrieb ihr Poster damit
/// auch in bildlose Zeilen von Serie B — und weil ein einmal geschriebenes Bild nie mehr ersetzt
/// wird (die Verschärfung aus demselben Punkt), könnte auch die Downloads-Liste das nicht mehr
/// heilen. Die Reparatur und ihr Preis stehen deshalb hier als Invarianten, nicht als Einzelfälle.
@Suite struct DownloadArtworkBackfillSelectionTests {
    private let quelle = UUID()

    private func zeile(
        serie: String?, quelle: UUID?, kind: ChannelKind = .series,
        streamID: String = UUID().uuidString,
        schluessel: String? = nil
    ) -> DownloadSnapshot {
        let download = OfflineDownload(
            streamID: streamID, sourceID: quelle ?? UUID(), kind: kind,
            displayTitle: "Folge", normalizedStreamKey: schluessel
        )
        download.sourceID = quelle
        download.episodeSeriesTitle = serie
        let attempt = DownloadAttempt(downloadID: download.id, status: .queued)
        attempt.download = download
        download.attempts = [attempt]
        download.currentAttemptID = attempt.attemptID
        return DownloadSnapshot(download, currentAttempt: attempt, attempts: [attempt])
    }

    /// Die Folgen-Kennungen der Zeilen, die die offene Seite kennen würde.
    private func folgen(von zeilen: DownloadSnapshot...) -> Set<String> {
        Set(zeilen.map(\.streamID))
    }

    private func umfang(
        titel: String, folgen: Set<String>, schluessel: Set<String> = []
    ) -> DownloadArtworkBackfillSelection.Scope {
        umfang(titel: titel, quelle: quelle, folgen: folgen, schluessel: schluessel)
    }

    private func umfang(
        titel: String, quelle: UUID?, folgen: Set<String>, schluessel: Set<String> = []
    ) -> DownloadArtworkBackfillSelection.Scope {
        .init(
            sourceID: quelle, seriesTitle: titel, episodeStreamIDs: folgen,
            episodeNormalizedKeys: schluessel
        )
    }

    /// **Der Fund selbst.** Eine Zeile derselben Quelle, aber einer anderen Serie, wird nie
    /// ausgewählt — sonst bekäme sie dauerhaft das falsche Cover.
    @Test func aRowOfAnotherSeriesIsNeverSelected() {
        let eigene = zeile(serie: "Serie A", quelle: quelle)
        let fremde = zeile(serie: "Serie B", quelle: quelle)
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [eigene, fremde], scope: umfang(titel: "Serie A", folgen: folgen(von: eigene, fremde))
        )
        #expect(ausgewaehlt.map(\.id) == [eigene.id])
    }

    /// Eine Zeile einer anderen Quelle gehört ohnehin nicht dazu — auch bei gleichem Serientitel.
    @Test func aRowOfAnotherSourceIsNeverSelected() {
        let fremdeQuelle = zeile(serie: "Serie A", quelle: UUID())
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [fremdeQuelle], scope: umfang(titel: "Serie A", folgen: folgen(von: fremdeQuelle))
        )
        #expect(ausgewaehlt.isEmpty)
    }

    /// **Ohne Serientitel keine Zuordnung.** Eine solche Zeile lässt sich keiner Seite zuweisen,
    /// und „irgendeine nehmen" wäre genau der Fehler, den die Auswahl verhindert.
    @Test func aRowWithoutASeriesTitleIsNeverSelected() {
        let ohneTitel = zeile(serie: nil, quelle: quelle)
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [ohneTitel], scope: umfang(titel: "Serie A", folgen: folgen(von: ohneTitel))
        )
        #expect(ausgewaehlt.isEmpty)
    }

    /// **Buchstabengenau.** Kein Kleinschreiben, kein Trimmen — weicht der Titel ab, tut die
    /// Auswahl nichts, und die Downloads-Liste heilt die Zeile über ihren eigenen Titel. Die
    /// Fehlerrichtung ist „tut nichts", nicht „schreibt das Falsche".
    @Test func theComparisonIsExact() {
        for abweichend in ["serie a", "Serie A ", "SERIE A"] {
            let zeile = zeile(serie: abweichend, quelle: quelle)
            let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
                in: [zeile], scope: umfang(titel: "Serie A", folgen: folgen(von: zeile))
            )
            #expect(ausgewaehlt.isEmpty, "Die Schreibweise \(abweichend) darf nicht treffen.")
        }
    }

    /// Ein Film derselben Quelle ist keine Serienfolge — er hat sein eigenes Bild aus dem Katalog.
    @Test func aMovieIsNeverSelected() {
        let film = zeile(serie: "Serie A", quelle: quelle, kind: .vod)
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [film], scope: umfang(titel: "Serie A", folgen: folgen(von: film))
        )
        #expect(ausgewaehlt.isEmpty)
    }

    /// **Kennung und Durchlauf beschreiben dieselbe Menge.** Liefen sie auseinander, löste der
    /// Task bei einer fremden Serie aus oder bliebe bei der eigenen stehen — beides unsichtbar.
    @Test func theTaskKeyDescribesExactlyTheSelectedRows() {
        let eigene = [zeile(serie: "Serie A", quelle: quelle), zeile(serie: "Serie A", quelle: quelle)]
        let fremde = zeile(serie: "Serie B", quelle: quelle)
        let alle = [fremde] + eigene
        let key = DownloadArtworkBackfillSelection.taskKey(
            in: alle,
            scope: umfang(titel: "Serie A", folgen: folgen(von: eigene[0], eigene[1], fremde)),
            networkClass: .offline, artworkPolicy: "tmdb-aus"
        )
        let eigeneKennungen = eigene.map(\.id.uuidString).sorted().joined(separator: ",")
        #expect(key == "rows=\(eigeneKennungen);network=offline;policy=tmdb-aus")
        // Und die fremde Zeile taucht darin nicht auf — sonst löste sie den Nachtrag mit aus.
        #expect(!key.contains(fremde.id.uuidString))
    }

    /// Dieselbe bildlose Zeilenmenge muss nach einer Rückkehr des Netzes einen neuen Task bilden.
    /// Sonst bleibt ein offline beendeter Nachtrag auf der sichtbaren Seite für immer beendet.
    @Test func returningOnlineChangesTheTaskKey() {
        let zeile = zeile(serie: "Serie A", quelle: quelle)
        let umfang = umfang(titel: "Serie A", folgen: folgen(von: zeile))
        let offline = DownloadArtworkBackfillSelection.taskKey(
            in: [zeile], scope: umfang, networkClass: .offline, artworkPolicy: "tmdb-aus"
        )
        let online = DownloadArtworkBackfillSelection.taskKey(
            in: [zeile], scope: umfang, networkClass: .unrestricted, artworkPolicy: "tmdb-aus"
        )

        #expect(offline != online)
    }

    /// Lokal bereits bebilderte Zeilen brauchen keinen Anreicherungsabruf. Die I/O-Prüfung
    /// folgt dabei derselben seriengenauen Vorauswahl wie der eigentliche Nachtrag.
    @Test func locallyStoredArtworkRemovesTheRowFromTheBackfill() async {
        let bebildert = zeile(serie: "Serie A", quelle: quelle)
        let ohneBild = zeile(serie: "Serie A", quelle: quelle)
        let fremd = zeile(serie: "Serie B", quelle: quelle)
        let probe = ArtworkLookupProbe(storedID: bebildert.id)

        let fehlende = await DownloadArtworkBackfillSelection.rowsWithoutStoredArtwork(
            in: [bebildert, ohneBild, fremd],
            scope: umfang(titel: "Serie A", folgen: folgen(von: bebildert, ohneBild, fremd))
        ) { id in
            await probe.hasStoredArtwork(id)
        }

        #expect(fehlende.map(\.id) == [ohneBild.id])
        #expect(await probe.checkedIDs == [bebildert.id, ohneBild.id])
    }

    /// Ohne Quelle gibt es keine Zuordnung — dieselbe fail-closed-Richtung wie überall hier.
    @Test func withoutASourceNothingIsSelected() {
        let zeile = zeile(serie: "Serie A", quelle: quelle)
        #expect(DownloadArtworkBackfillSelection.rows(
            in: [zeile],
            scope: umfang(titel: "Serie A", quelle: nil, folgen: folgen(von: zeile))
        ).isEmpty)
    }

    /// **Gleicher Titel, andere Variante.** Dieselbe M3U-Quelle kann „Show A" in zwei Gruppen
    /// führen — Sprache oder Qualität. Die Titel-Auswahl allein träfe beide; die erste Schreibung
    /// würde das Cover der besuchten Variante in die andere einbrennen.
    @Test func aRowOfASameNamedVariantIsNeverSelected() {
        let deutsch = zeile(serie: "Show A", quelle: quelle, streamID: "de1")
        let englisch = zeile(serie: "Show A", quelle: quelle, streamID: "en1")
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [deutsch, englisch],
            scope: umfang(titel: "Show A", folgen: folgen(von: deutsch))
        )
        #expect(ausgewaehlt.map(\.id) == [deutsch.id])
    }

    /// **Ohne geladene Folgen keine Zuordnung.** Vor dem Laden der Seite oder ohne Folgenliste
    /// darf die Titel-Regel nicht als Rückfall greifen — sonst schriebe sie ins falsche Fenster
    /// und die erste Schreibung machte den Fehler dauerhaft.
    @Test func withoutEpisodeStreamIDsNothingIsSelected() {
        let zeile = zeile(serie: "Show A", quelle: quelle, streamID: "de1")
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [zeile], scope: umfang(titel: "Show A", folgen: [])
        )
        #expect(ausgewaehlt.isEmpty)
    }

    /// Ein Wechsel der TMDB-Bildregel muss einen neuen Task bilden. Sonst bleibt ein Durchlauf,
    /// der ohne Erlaubnis nichts speichern konnte, auf der offenen Seite für immer beendet.
    @Test func changingArtworkPolicyChangesTheTaskKey() {
        let zeile = zeile(serie: "Serie A", quelle: quelle)
        let umfang = umfang(titel: "Serie A", folgen: folgen(von: zeile))
        let aus = DownloadArtworkBackfillSelection.taskKey(
            in: [zeile], scope: umfang, networkClass: .unrestricted, artworkPolicy: "tmdb-aus"
        )
        let an = DownloadArtworkBackfillSelection.taskKey(
            in: [zeile], scope: umfang, networkClass: .unrestricted, artworkPolicy: "tmdb-an"
        )

        #expect(aus != an)
    }

    /// **Token-Rotation.** Eine M3U-Aktualisierung ändert die genaue Stream-Kennung, lässt den
    /// tokenstabilen Schlüssel aber gleich. Die Folge auf der Seite ist dieselbe, die Download-
    /// Zeile bleibt abspielbar — ohne diesen Treffer würde der Nachtrag sie dauerhaft übergehen.
    @Test func aTokenRotatedM3URowIsStillSelected() {
        let vorher = zeile(
            serie: "Show A", quelle: quelle, streamID: "digest-alt", schluessel: "norm-1"
        )
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [vorher],
            scope: umfang(titel: "Show A", folgen: ["digest-neu"], schluessel: ["norm-1"])
        )
        #expect(ausgewaehlt.map(\.id) == [vorher.id])
    }

    /// Ein anderer Pfad bleibt auch nach der Schlüssel-Erweiterung fremd — sonst öffnete der
    /// Token-Rückfall die Varianten-Lücke wieder, sobald zwei Gruppen denselben Titel tragen.
    @Test func aDifferentNormalizedKeyIsNeverATokenRotation() {
        let deutsch = zeile(
            serie: "Show A", quelle: quelle, streamID: "de1", schluessel: "norm-de"
        )
        let englisch = zeile(
            serie: "Show A", quelle: quelle, streamID: "en1", schluessel: "norm-en"
        )
        let ausgewaehlt = DownloadArtworkBackfillSelection.rows(
            in: [deutsch, englisch],
            scope: umfang(titel: "Show A", folgen: ["de1"], schluessel: ["norm-de"])
        )
        #expect(ausgewaehlt.map(\.id) == [deutsch.id])
    }
}
