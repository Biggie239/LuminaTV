import Foundation
import OSLog

/// Verschluckt keinen Fehlschlag mehr spurlos (B-768).
///
/// Mehrere Stellen werten einen Fehler bewusst NICHT als nutzer-sichtbaren Fehlschlag —
/// Fortschritt, Favoriten und Verstecken sind Komfort, kein Kernfeature; ein Schreibfehler
/// bedeutet nur „diese Karte fehlt/bleibt sichtbar", kein Retry-UI. Bisher verschwand der Fehler
/// dabei komplett (`try?` oder ein leerer `catch`) — am Gerät war ein wiederkehrender Fehlschlag
/// von einem einmaligen nicht zu unterscheiden.
///
/// **Warum die Funktion hier wohnt und nicht je Ziel einmal**:
/// Sie stand kurzzeitig zweimal byte-identisch im Repo, einmal im App-Ziel und einmal im
/// Player-Sitzungsmodul. Beide schrieben denselben Kanal im selben Format — bis zur ersten
/// Änderung an einer der Kopien. `IPTVSync` ist der gemeinsame Nenner: Alle Aufrufer importieren
/// es ohnehin, und die Fehlschläge, um die es geht, sind Schreibvorgänge dieses Moduls.
///
/// **Nur Typ und Fehlercode, nie Freitext** (dieselbe Regel wie `CloudKitSyncFailureDetail`):
/// `localizedDescription` und andere Fremdtexte aus SwiftData/CloudKit können Werte aus
/// Formularen oder Datensätzen tragen. `type(of: error)` und `NSError.domain`/`.code` sind
/// dagegen Framework-Konstanten und dürfen deshalb `privacy: .public` tragen (ADR 0002).
public func logQuietFailure(_ error: any Error, _ what: StaticString) {
    let nsError = error as NSError
    Log.quietFailure.debug(
        """
        \(what, privacy: .public) failed \
        type=\(String(describing: type(of: error)), privacy: .public) \
        domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)
        """
    )
}
