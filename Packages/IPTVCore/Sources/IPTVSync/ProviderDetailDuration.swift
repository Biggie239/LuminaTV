import Foundation
import SwiftData
import IPTVModels

/// Liest die Laufzeit eines Films aus dem Anbieter-Cache (`CachedProviderDetail.durationSeconds`)
/// — für die **Soll-Laufzeit** der Wiedergabe (B-930 V1.2, `MediaItem.expectedDuration`).
///
/// Nur lesend und nur ein Wert: Die Soll-Laufzeit dient allein dem Ende-Urteil und der Ansatzstelle
/// eines Neuansatzes, nie der Anzeige oder dem Fortsetzpunkt (U4). Ein eigener Kontext je Lesen, damit
/// weder der Hauptkontext der App noch ein laufender Schreiber berührt wird; der Zugriff ist
/// indexgestützt (Quelle, Stream) und auf eine Zeile gedeckelt (Regel 7).
///
/// Kein Wert ist ein Normalfall (Film noch nie geöffnet, Anbieter ohne Angabe): `nil`, nie ein Fehler.
public enum ProviderDetailDuration {
    /// Die Laufzeit in Sekunden, wenn der Anbieter eine brauchbare (> 0) gemeldet hat.
    @MainActor
    public static func seconds(in container: ModelContainer, sourceID: UUID, streamID: String) -> TimeInterval? {
        var descriptor = FetchDescriptor<CachedProviderDetail>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.streamID == streamID }
        )
        descriptor.fetchLimit = 1
        let context = ModelContext(container)
        guard let seconds = (try? context.fetch(descriptor))?.first?.durationSeconds, seconds > 0 else { return nil }
        return TimeInterval(seconds)
    }
}
