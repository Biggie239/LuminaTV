import Foundation
import SwiftData

/// Lokaler Speicher für die Folgenliste einer bereits geöffneten Xtream-Serie (`get_series_info`),
/// eine Zeile je (Quelle, Serie) — B-823. Damit erscheint die Liste ohne Netz wieder.
///
/// **Je Quelle und Serie:** Die Liste gehört der Fassung dieses Anbieters.
///
/// **Rein lokal, nie über CloudKit** (Regel 3): ein Lesespeicher, jederzeit neu befüllbar. Es
/// landen ausschließlich erfolgreiche Antworten hier. Die Zeile folgt der Quelle
/// (`removeAll(sourceID:)`) und dem App-Reset (Katalog-Partition).
///
/// **Die Nutzlast ist eine Positivliste** (`SeriesEpisodeListPayload` in `IPTVSync`): weder
/// Zugangsdaten noch Stream-Adressen, und keine Adresse mit Nutzerinfo. `fetchedAt` ist zugleich
/// der Stempel für die Altersgrenze und die Verdrängung (älteste zuerst).
///
/// Kein `@Attribute(.unique)`: Der Schreibweg hält die Eindeutigkeit je (Quelle, Serie) selbst.
@Model
public final class CachedSeriesEpisodeList {
    #Index<CachedSeriesEpisodeList>([\.sourceID, \.seriesID])

    public var sourceID: UUID = UUID()
    /// `CachedChannel.streamID` der Serien-Zeile als Text.
    public var seriesID: String = ""
    /// JSON der Positivliste; wird immer komplett gelesen und ersetzt.
    public var payload: Data = Data()
    /// Aufbau der Nutzlast. Beginnt bei 1; eine Zeile mit anderer Version gilt als Fehltreffer.
    public var payloadVersion: Int = 1
    public var fetchedAt: Date = Date()
    /// Wann der Abruf **gestartet** wurde, aus dem diese Liste stammt (B-908 P4c-1, A3): Der jüngere Ladeauftrag
    /// gewinnt, nicht die später eintreffende Antwort. `nil` (Zeilen aus der Zeit davor) gilt als älter. Rein lokal.
    public var requestedAt: Date?

    public static let currentPayloadVersion = 1

    public init(
        sourceID: UUID = UUID(),
        seriesID: String = "",
        payload: Data = Data(),
        payloadVersion: Int = CachedSeriesEpisodeList.currentPayloadVersion,
        fetchedAt: Date = Date(),
        requestedAt: Date? = nil
    ) {
        self.sourceID = sourceID
        self.seriesID = seriesID
        self.payload = payload
        self.payloadVersion = payloadVersion
        self.fetchedAt = fetchedAt
        self.requestedAt = requestedAt
    }
}
