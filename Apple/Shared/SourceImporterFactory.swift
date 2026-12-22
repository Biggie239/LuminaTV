import Foundation
import IPTVProviders
import IPTVSync

/// **Wo der Importer seine Plattform-Naht bekommt** (B-744).
///
/// Eine eigene Datei und keine drei Zeilen im `ImportFlowController`: Der trägt bereits die
/// gesamte Ablaufsteuerung eines Import-Laufs und stand mit der Fallunterscheidung über seiner
/// Zeilengrenze. Die Frage „welcher Transportweg gilt auf dieser
/// Plattform" ist ohnehin keine Ablaufsteuerung.
enum SourceImporterFactory {

    /// Der Importer für den Produktionsbetrieb.
    ///
    /// **iOS zieht die M3U-Playlist über eine Hintergrund-Übertragung**, damit sie das Einfrieren
    /// der App überlebt — am Gerät gemessen: 5 Sekunden Abwesenheit überlebt der Import, 90
    /// Sekunden nicht.
    ///
    /// **tvOS bleibt bewusst beim bisherigen Weg.** Die Naht bleibt dort `nil`, und ohne sie ist
    /// das Verhalten Byte für Byte das alte. Der Fehlermodus existiert auf der Apple TV
    /// grundsätzlich auch (TV-Taste mitten im Import), ist dort aber nie gemessen worden, und die
    /// Plattform bringt eigene Fragen mit. Ausdrücklich benannt statt stiller Beifang.
    ///
    /// `transport`: Die stille Programm-Erneuerung (B-858) übergibt ihre eigene Netzregel.
    static func live(cache: ChannelCacheRepository, transport: HTTPTransport = .live) -> SourceImporter {
        #if os(iOS)
        let playlistTransfer: (any PlaylistFileTransferring)? = PlaylistTransferService.shared
        #else
        let playlistTransfer: (any PlaylistFileTransferring)? = nil
        #endif
        return SourceImporter(
            transport: transport,
            store: SourceCredentialStore.live(),
            cache: cache,
            playlistTransfer: playlistTransfer
        )
    }
}
