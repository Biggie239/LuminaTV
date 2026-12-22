import Foundation
import IPTVModels

/// **Die eine Antwort auf „lohnt sich für diesen Systemfehler ein späterer Versuch?"** (B-700).
///
/// Die Frage stand zweimal im Code, mit zwei verschiedenen Listen: einmal am Transfer
/// (`DownloadTransferAssessment.failureReason`), einmal an der Auflösung
/// (`DownloadCoordinator.failureReason`). Die zweite Liste kannte `.internationalRoamingOff`
/// nicht. Bei ausgeschaltetem Roaming beschuldigte der Auflöse-Weg deshalb die Übertragung
/// („Übertragung fehlgeschlagen"), während derselbe Systemfehler am Transfer den Grund nannte
/// („Keine Verbindung"). Beide Wege lesen jetzt dieselbe Liste — die Abweichung kann nicht mehr
/// dadurch entstehen, dass jemand nur eine von zwei Stellen pflegt.
///
/// **Nicht zu verwechseln mit `NoConnectionClassification`** (IPTVModels). Jene beantwortet „hat
/// dieses Gerät gerade keinen Weg ins Netz?" und lässt `.cannotFindHost`/`.cannotConnectToHost`
/// bewusst draußen: Ein unerreichbarer Anbieter bei bester Verbindung ist nicht offline. Hier
/// zählen beide mit, weil die Frage eine andere ist — ein unerreichbarer Wirt ist morgen
/// vielleicht erreichbar, ein späterer Versuch also sinnvoll. Zwei Fragen, zwei Mengen; sie
/// zusammenzulegen wäre eine falsche Vereinfachung.
///
/// **Was hier bewusst NICHT steht:** `.cancelled`, `.cannotCreateFile` und `.cannotWriteToFile`.
/// Die beiden Datei-Codes entstehen erst beim Ablegen einer empfangenen Datei; für sie ist
/// „kein Speicherplatz" die genauere Auskunft als „keine Verbindung". `.cancelled` bleibt hier
/// draußen, weil ein Abbruch keine Netzaussage ist. **Ausdrücklich nicht ausgeschlossen ist, dass
/// `.cancelled` auch den Auflöse-Weg erreicht** — `ResolveError.network` verpackt jeden Code des
/// Playlist-Abrufs. Dort führt er wie bisher auf den allgemeinen Grund; das war schon vor B-700
/// so und ist kein Rückschritt.
///
/// **`.dnsLookupFailed` gehört dazu, und zwar aus demselben Grund wie `.cannotFindHost`**:
/// Beide sagen „der Name war nicht auflösbar", und beide
/// können morgen wieder gehen. Der Code fehlte vorher in **beiden** Listen — also keine Divergenz,
/// sondern eine gemeinsame, unbegründete Lücke. Sie hier zu schließen ändert nur den angezeigten
/// Satz, weil sich `.networkUnavailable` und `.transferFailed` an jeder Verhaltensstelle gleich
/// verhalten.
///
/// **Weiterhin draußen — mit Begründung:** `.secureConnectionFailed` und `.resourceUnavailable`.
/// Beide können ein dauerhaftes Anbieterproblem sein; „keine Verbindung" wäre dann die falsche
/// Auskunft.
///
/// Der Fehlercode ist bereits sanitiert (ADR 0002) — hier kommt nie ein roher `Error` an, dessen
/// `userInfo` die gescheiterte Adresse samt Zugangsdaten trüge.
public enum DownloadNetworkFailureClassification {

    /// Der geteilte Grund, oder `nil`, wenn dieser Code keiner der geteilten Netzfälle ist.
    ///
    /// `nil` (kein Code bekannt) ergibt ebenfalls `nil`: Unwissen ist keine Netzaussage. Der
    /// Aufrufer entscheidet, was daraus folgt — an beiden heutigen Aufrufstellen `.transferFailed`.
    public static func reason(for code: URLError.Code?) -> DownloadFailureReason? {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            return .networkUnavailable
        case .timedOut:
            return .timedOut
        default:
            return nil
        }
    }
}
