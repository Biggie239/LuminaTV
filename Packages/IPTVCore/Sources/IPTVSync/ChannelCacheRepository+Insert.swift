import Foundation
import SwiftData
import IPTVModels

/// **Das Einfügen des neuen Katalogbestands** — aus `ChannelCacheRepository.swift` herausgezogen
/// (B-708), als die Erst-Sichtungs-Stempel dazukamen und die Datei die Längengrenze riss.
///
/// Rein organisatorisch, kein Verhaltensunterschied. `insertChannels` ist deshalb modulintern
/// statt `private`: Swifts `private` ist dateiweit, und die Aufrufer stehen in der Hauptdatei.
extension ChannelCacheRepository {

    /// Fügt `channels` in Batches ein und speichert alle `batchSize` Einträge zwischen — hält den
    /// ungespeicherten Change-Set klein statt den gesamten Bestand erst am Ende in einem Rutsch zu
    /// committen (siehe Doc an den Aufrufern oben). Ein abschließendes `save()` deckt den letzten,
    /// nicht-vollen Batch ab (No-Op bei leerem Rest, `save()` ohne Änderungen ist günstig).
    /// `onBatch` feuert NUR nach einem erfolgreichen Zwischen-`save()` (B-414) — mit dem kumulierten
    /// Insert-Count zu diesem Zeitpunkt; der finale, nicht-volle Rest-Batch löst es bewusst nicht
    /// aus (analog zur EPG-Streaming-Variante unten), Frequenz bleibt also exakt `batchSize`.
    ///
    /// **MIT Abbruchpunkt an der Batch-Grenze — die Umkehr einer alten Entscheidung** (B-609 →
    /// B-612 PR 3). Früher war ein Abbruch hier ein Rückschritt: Der alte Bestand war zu diesem
    /// Zeitpunkt längst gelöscht, „Abbrechen" hätte also einen VOLLSTÄNDIGEN Katalog durch einen
    /// Teilbestand ersetzt. Deshalb lief der Schreiblauf bewusst kooperativ zu Ende.
    ///
    /// Seit der Umschwenk den neuen Bestand daneben aufbaut, gilt das Gegenteil: Der Abbruch trägt
    /// den Wurf in den Fehlerpfad des Umschwenks, der das Staging räumt und **nicht** umschaltet —
    /// der bisherige Katalog bleibt vollständig sichtbar. Erst damit wird „Abbrechen" das, was es
    /// verspricht.
    ///
    /// **Die Prüfung liegt VOR dem Zwischen-`save()`**, nicht danach: Sonst würde nach dem Abbruch
    /// noch eine Batch festgeschrieben — Zeilen, die anschließend ohnehin geräumt werden. Die
    /// Reaktionszeit ist damit eine Batch-Grenze; bei 2000 Zeilen sind das Sekundenbruchteile.
    ///
    /// `generation` ist ein **Pflichtparameter ohne Vorgabewert**, und das ist Absicht: Der
    /// Modell-Init hat einen Default (`nil`), und bei einer Quelle ohne Marker sind genau die
    /// generationslosen Zeilen SICHTBAR. Eine einzige Insert-Stelle, die den Stempel vergisst,
    /// machte den halbfertigen Bestand eines Erstimports sofort sichtbar.
    ///
    /// `firstSeen` (B-708) trägt die Erst-Sichtungs-Stempel des Vorbestands. `nil` heisst
    /// **nicht stempeln** — Erstimport, Playlist-Wechsel, oder der Xtream-Weg, der ein echtes
    /// Anbieterdatum hat und keinen Ersatz braucht.
    func insertChannels(
        _ channels: [CachedChannelDTO], sourceID: UUID, generation: UUID, batchSize: Int,
        onBatch: (@Sendable (Int) -> Void)? = nil, firstSeen: FirstSeenStamping? = nil
    ) throws {
        do {
            // **B-908 (Plan 3.3): Die Titel-Kennung entsteht HIER, vor dem ersten Einfügen und im
            // selben Aktor** — über alle Zeilen der Lieferung je Art in einem Durchgang
            // (`TitleGrouping.assign`; die Zuordnung hängt von allen Zeilen ab, ein Batch allein
            // genügt nicht). Beide Schreibwege (ungescopter M3U- und kind-gescopter Xtream-Import)
            // laufen durch diese Funktion; es gibt keinen Weg, eine Zeile ohne diese Rechnung
            // einzufügen. Im Importprotokoll liegt die Rechnung in der Phase `schreiben`.
            // Der Abbruchpunkt danach ist reine Reaktionszeit — korrekt bleibt der Umschwenk.
            let titleKeys = Self.titleKeys(for: channels)
            try Task.checkCancellation()
            for (index, dto) in channels.enumerated() {
                // B-439: `index` = Anbieter-/Playlist-Reihenfolge (global über Batches, das Array
                // trägt die Parse-Reihenfolge). Trägt die „Zuletzt hinzugefügt"-Sortierung.
                var row = dto
                row.titleKey = titleKeys[index]
                modelContext.insert(makeChannel(
                    row, sourceID: sourceID, importOrder: index, generation: generation,
                    firstSeen: firstSeen
                ))
                if (index + 1).isMultiple(of: batchSize) {
                    // Vor dem Festschreiben, siehe Doku oben.
                    try Task.checkCancellation()
                    try modelContext.saveUnlessResetting()
                    onBatch?(index + 1)
                }
            }
            // **Der Rest-Batch braucht denselben Schutz**: Die Prüfung in
            // der Schleife greift nur an exakten Batch-Grenzen. Fällt der Abbruch in den letzten,
            // unvollen Batch, liefen dieses `save()`, der Aufbau von Kategorien und Verzeichnis
            // und der Umschwenk durch — der Katalog wäre trotz Abbruch ersetzt worden. Der erste
            // Abbruchtest lief mit Batch-Größe 1, traf IMMER eine Grenze und sah die Lücke nicht.
            try Task.checkCancellation()
            try modelContext.saveUnlessResetting()
        } catch {
            // Ungespeicherte Pending-Inserts verwerfen. Die BEREITS gespeicherten Batches räumt
            // seit B-612 PR 2 der Fehlerpfad des Umschwenks weg — ein Rollback allein reichte
            // dafür nie, weil die Zwischen-`save()`s sie längst festgeschrieben haben.
            modelContext.rollback()
            throw error
        }
    }

    private func makeChannel(
        _ dto: CachedChannelDTO, sourceID: UUID, importOrder: Int, generation: UUID,
        firstSeen: FirstSeenStamping?
    ) -> CachedChannel {
        CachedChannel(
            streamID: dto.streamID,
            name: dto.name,
            // B-724: derselbe Wert, den die Karte anzeigt — eine Regel, eine Stelle.
            sortTitle: TitleSanitizer.catalogTitle(dto.name, isLive: dto.kind == .live),
            logoURL: dto.logoURL,
            groupTitle: dto.groupTitle,
            tvgID: dto.tvgID,
            streamURL: dto.streamURL,
            kind: dto.kind,
            sourceID: sourceID,
            containerExtension: dto.containerExtension,
            normalizedStreamKey: dto.normalizedStreamKey,
            seriesKey: dto.seriesKey,
            seasonNumber: dto.seasonNumber,
            episodeNumber: dto.episodeNumber,
            providerAddedAt: dto.providerAddedAt,
            // **Bekannt heisst: der Vorbestand kannte diesen Titel** — dann erbt die neue Zeile
            // seinen ursprünglichen Stempel, auch wenn der `nil` ist. Nur ein Titel, den der
            // Vorbestand gar nicht enthielt, bekommt den Zeitpunkt von jetzt. Stempeln und
            // Einfügen sind dieselbe Handlung; an dieser Zuweisung führt kein Weg vorbei.
            firstSeenAt: Self.firstSeenStamp(for: dto, firstSeen: firstSeen),
            epgName: dto.epgName,
            epgShiftSeconds: dto.epgShiftSeconds,
            channelNumber: dto.channelNumber,
            isRadio: dto.isRadio,
            archiveDays: dto.archiveDays,
            plot: dto.plot,
            providerTMDBID: dto.providerTMDBID,
            providerRating: dto.providerRating,
            importOrder: importOrder,
            generation: generation,
            titleKey: dto.titleKey
        )
    }

    /// **Der Stempel gilt ausschließlich für Filme** (B-726) — und dieser Schnitt liegt hier, nicht
    /// nur an der Vorbestands-Abfrage.
    ///
    /// **Der Fehler, den das behebt**: Die Zuweisung oben lautete
    /// `stamps[dto.name] ?? now` für JEDE Zeile. Solange das Wörterbuch Filme und Serien enthielt,
    /// war das richtig. Seit es nur noch Filme enthält, findet eine Serienfolge ihren Namen dort
    /// nicht mehr — und `?? now` erklärte sie damit bei **jedem** Aktualisieren zum Neuzugang.
    /// Genau die Zusage „eine einzelne Episode trägt keinen eigenen Stempel mehr" wäre damit
    /// gebrochen gewesen, und zwar auf zehntausenden Zeilen pro Lauf.
    ///
    /// **Dass es nie auffiel, lag am Deckel** — und der ist mit B-726 gefallen. Vorher lagen beide
    /// Testquellen darüber, es wurde also gar nicht gestempelt; die Hintertür war zu, weil der ganze
    /// Mechanismus schlief. Bei einem kleinen Anbieter unter dem Deckel wäre es eine echte
    /// Verhaltensänderung gewesen: Folgen, die vorher als bekannt durchgereicht wurden, hätten
    /// plötzlich als Zugang gegolten.
    ///
    /// **Live war schon vorher betroffen** und ist es jetzt nicht mehr: Live-Zeilen standen nie im
    /// Wörterbuch (kein Bildschirm zeigt dort ein Abzeichen) und bekamen deshalb ebenfalls bei jedem
    /// Lauf ein frisches Datum. Es hat nur niemand gelesen. Der Schnitt hier stellt her, was die
    /// Doku immer behauptet hat: **gestempelt wird genau, was der Vergleich auch gelesen hat.**
    ///
    /// Serien haben ihren eigenen Weg über das Verzeichnis (`replaceSeriesDirectory`) — eine Zeile
    /// pro Serie statt pro Folge, und der ist die einzige Quelle des Serien-Datums.
    static func firstSeenStamp(
        for dto: CachedChannelDTO, firstSeen: FirstSeenStamping?
    ) -> Date? {
        guard let firstSeen, dto.kind == .vod else { return nil }
        return firstSeen.stamps[dto.name] ?? firstSeen.now
    }

    /// Was ein Stempellauf braucht: den Vorbestand und den Zeitpunkt, der für ALLE Neuzugänge
    /// dieses Imports gilt. Ein Zeitpunkt je Zeile wäre nicht falsch, aber er suggerierte eine
    /// Genauigkeit, die es nicht gibt — beobachtet wurde der Import, nicht die einzelne Zeile.
    struct FirstSeenStamping {
        let stamps: [String: Date?]
        let now: Date
    }
}
