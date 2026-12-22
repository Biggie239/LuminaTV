import Foundation
import SwiftData

/// **Die kurzlebige Erinnerung an eine verschwundene M3U-Episode** (B-726, Schritt 2).
///
/// „Neueste zuerst" soll die Serie zeigen, zu der zuletzt wirklich eine neue Episode
/// hinzugekommen ist (Produktregel 1). Dafür muss der Vergleich unterscheiden können, ob eine
/// wieder auftauchende Episode neu ist oder nur vorübergehend aus dem Katalog verschwunden war
/// (Produktregel 3: 3 Tage Toleranz). Sichtbare Episoden beantwortet das weiterhin der normale
/// Katalog (`CachedChannel`) — hier steht ausschließlich die Erinnerung an Episoden, die GERADE
/// NICHT sichtbar sind, damit ihr Wiederauftauchen innerhalb der Frist nicht als Neuzugang zählt.
///
/// **Der Schreibpfad liegt in Phase ③ des Katalog-Umschwenks, nicht in Phase ②**
/// (überstimmt die ursprüngliche Doku dieser Datei). Phase ②
/// speichert gestückelt und schließt mit einem eigenen `save()` ab; alles dort Geschriebene ist
/// bereits vor dem eigentlichen Umschwenk dauerhaft, und der Fehlerpfad räumt nur die drei
/// bekannten Katalogtabellen (`ChannelCacheRepository+CatalogGenerations.swift`) — eine unter der
/// Staging-Generation geschriebene Erinnerungszeile überlebte einen Abbruch also fälschlich. In
/// Phase ③ dagegen liegt sie im selben `save()` wie der Marker-Umschwenk selbst und ist damit
/// echt unteilbar mit ihm (`ChannelCacheRepository.replaceChannels(sourceID:_:playlistIdentity:
/// batchSize:onBatch:)`, Umsetzungsschritt D). Wiederaufgetauchte Episoden werden dabei NICHT
/// gelöscht — ein `delete(model:where:)` wirkt sofort auf Store-Ebene und wäre nicht Teil dieser
/// Transaktion (siehe `SwiftDataBulkDeleteSemanticsTests`); ihre Zeilen laufen stattdessen über
/// die 3-Tage-Räumung in Phase ① aus.
///
/// **Die Identität ist ein Digest, nie eine Klartext-Adresse** (ADR 0002). Quelle ist
/// `ImportMapping.normalizedKey` — derselbe token-sichere, SHA-256-Hex-kodierte Weg, der bereits
/// an `CachedChannel.normalizedStreamKey` liegt. Er übersteht rotierende Zugangsdaten in der
/// Adresse (Query oder Pfad) und enthält selbst keine.
///
/// **Rein lokal, nie über CloudKit** (Regeln 3 und 5 der Projektarchitektur): Eine Erinnerung an
/// den Katalogstand EINER Quelle auf EINEM Gerät hat auf einem zweiten Gerät keine Bedeutung —
/// dessen eigener Import lernt seinen Ausgangsbestand selbst.
///
/// **Kein `@Attribute(.unique)`.** Wie bei den anderen Cache-Modellen dieser Ebene hält der
/// Schreibpfad selbst die Eindeutigkeit je Quelle und Episode; das ist Aufgabe des atomaren
/// Import-Umbaus (PR 2), nicht dieses Modells.
@Model
public final class CachedSeriesEpisodeMemory {
    /// Punktabfrage des Vergleichs: „kennen wir diese Episode dieser Quelle bereits als
    /// verschwunden, und seit wann?" — genau der Zugriff, den der Import-Vergleich aus
    /// Umsetzungsschritt 1/3 braucht, bevor er eine wiederkehrende Episode als neu einstuft.
    ///
    /// Zweiter, schmaler Index für die Ablauf-Räumung (beim
    /// nächsten Import derselben Quelle, kein eigener Start-Job): „alle Zeilen dieser Quelle, die
    /// länger als 3 Tage nicht mehr gesehen wurden" ist derselbe Bereichsscan auf `lastSeenAt`,
    /// nur ohne die Identität im Filter — ein eigenes Ablauf-Feld wäre eine redundante Ableitung
    /// desselben Zeitstempels und ist deshalb bewusst NICHT vorhanden.
    #Index<CachedSeriesEpisodeMemory>(
        [\.sourceID, \.episodeIdentity],
        [\.sourceID, \.lastSeenAt]
    )

    public var sourceID: UUID = UUID()

    /// Die stabile Episoden-Identität — `ImportMapping.normalizedKey(rawURL)`, ein SHA-256-Hex-
    /// Digest. Ohne sie wird eine Episode laut Produktregel 4 gar nicht erst gestempelt; diese
    /// Tabelle bekommt dann auch keine Zeile für sie.
    public var episodeIdentity: String = ""

    /// Die Serie, der die Episode beim letzten Sehen zugeordnet war (`CachedSeries.seriesKey`
    /// bzw. `CachedChannel.seriesKey`). Wechselt eine bekannte Episode später die Serie, zählt das
    /// laut Produktregel 6 nicht als neu — der Vergleich braucht dafür die alte Zuordnung.
    public var seriesKey: String = ""

    /// Wann diese Episode zuletzt sichtbar im Katalog stand. Die 3-Tage-Toleranz aus
    /// Produktregel 3 ist ein Bereichsvergleich auf diesem Feld (`lastSeenAt` älter als 3 Tage
    /// → Erinnerung abgelaufen), kein eigener Ablauf-Zeitpunkt.
    public var lastSeenAt: Date = Date.distantPast

    // **Kein `generation`-Feld.** PR 1 hatte eine Spalte für einen Phase-②-Schreibweg reserviert,
    // der nach der Regel oben nie kommt — die Begründung war sachlich falsch (die
    // Erinnerung schreibt in Phase ③, nicht unter der Staging-Generation). Die Spalte hätte hier
    // keine Aufgabe mehr. Die Tabelle ist konstruktionsbedingt leer und rein lokal (nie über
    // CloudKit synchronisiert), der Wegfall eines optionalen Attributs ist deshalb eine
    // leichtgewichtige Migration — bewusst ohne eigenen Migrationstest (dieselbe Abwägung wie beim
    // ersatzlosen Wegfall von `CachedSeries.lastImportOrder` in B-715): Ohne
    // `VersionedSchema`-Infrastruktur ließe sich „alte Zeile mit Spalte X" nicht ehrlich
    // nachbauen, ohne in Wahrheit einen anderen Typ zu prüfen.

    public init(sourceID: UUID, episodeIdentity: String, seriesKey: String, lastSeenAt: Date) {
        self.sourceID = sourceID
        self.episodeIdentity = episodeIdentity
        self.seriesKey = seriesKey
        self.lastSeenAt = lastSeenAt
    }
}
