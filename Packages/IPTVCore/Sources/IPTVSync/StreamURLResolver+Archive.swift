import Foundation
import IPTVModels
import IPTVProviders

/// Archiv-Adresse für „laufende Sendung von vorn" (B-891) — eigene Datei, weil
/// `StreamURLResolver.swift` an der 400-Zeilen-Grenze steht.
extension StreamURLResolver {
    /// Löst die Timeshift-Adresse eines Xtream-Live-Senders für einen Abschnitt der Sendung auf.
    ///
    /// Nur Xtream: Eine M3U-Quelle kennt keinen Archivpfad und scheitert mit `.unsupportedKind`,
    /// ebenso ein Item, das kein Live-Sender ist. Die Zugangsdaten kommen zur Laufzeit aus der
    /// Schlüsselbund-Ablage, genau wie beim Live-Weg; Fehlerfälle sind dieselben
    /// (`missingCredential`, `credentialUnavailable`, `invalidSource`).
    ///
    /// **ADR 0002 — kein Logger, nichts persistieren:** Die Adresse trägt die Zugangsdaten im
    /// Klartext-Pfad und lebt nur im Arbeitsspeicher des Aufrufers.
    public func resolveArchiveStream(
        item: PlayableItem,
        source: SourceSnapshot,
        start: Date,
        durationMinutes: Int,
        serverTimeZone: TimeZone
    ) throws -> URL {
        guard source.kind == .xtream else {
            // M3U hat keinen Archivpfad; Stalker hat gar keinen Wiedergabeweg.
            throw source.kind == .m3uURL ? ResolveError.unsupportedKind : ResolveError.invalidSource
        }
        guard item.kind == .live else { throw ResolveError.unsupportedKind }
        guard let streamID = Int(item.streamID) else { throw ResolveError.invalidSource }

        let client: XtreamClient
        do {
            client = try ProviderAccess.xtreamClient(source: source, store: store, transport: transport)
        } catch XtreamAccessError.missingCredential {
            throw ResolveError.missingCredential
        } catch let XtreamAccessError.credentialUnavailable(status) {
            throw ResolveError.credentialUnavailable(status)
        } catch {
            throw ResolveError.invalidSource
        }

        do {
            return try client.archiveURL(
                streamID: streamID, start: start, durationMinutes: durationMinutes,
                serverTimeZone: serverTimeZone
            )
        } catch {
            throw ResolveError.invalidSource
        }
    }
}
