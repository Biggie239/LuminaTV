import Foundation

/// **Die eine Antwort auf „bedeutet dieser Systemfehler, dass dieses Gerät gerade keinen Weg ins
/// Netz hat?"** (B-653).
///
/// Vorher stand die Frage dreimal im Code, jedes Mal als Vergleich gegen **einen** Code
/// (`.notConnectedToInternet`). Das ist zu eng: Wer den Flugmodus einschaltet, **während** eine
/// Anfrage läuft, bekommt vom System `.networkConnectionLost` — und genau dieser Ablauf ist der
/// ursprüngliche B-653-Befund. Mit dem Ein-Code-Vergleich fiel die Oberfläche dort auf die
/// allgemeine Meldung zurück, also auf den Zustand, den B-653 beheben soll.
///
/// **Was bewusst NICHT dazugehört — und warum.** `.cannotFindHost` und `.cannotConnectToHost`
/// bedeuten „der Anbieter ist nicht erreichbar", nicht „ich bin offline"; sie treten regelmäßig
/// bei bester Verbindung auf. Für sie ist „Verbindung zur Quelle fehlgeschlagen" die richtige
/// Auskunft, nicht „Keine Internetverbindung". Genau daran unterscheidet sich diese Menge von der
/// des Download-Kerns (`DownloadNetworkFailureClassification` in IPTVSync, seit B-700 die einzige
/// Liste beider Download-Wege): Dort beantwortet `networkUnavailable` die Frage „darf/soll dieser
/// Transfer später erneut versuchen?" — und darauf lautet die Antwort auch bei einem
/// unerreichbaren Wirt „ja". Zwei verschiedene Fragen, zwei Mengen; sie zusammenzulegen wäre eine
/// falsche Vereinfachung.
///
/// **Der bewusst getragene Restfehler:** `.networkConnectionLost` entsteht auch, wenn eine
/// Gegenstelle bei bester Verbindung die Leitung fallen lässt. Dann steht ein etwas zu bestimmter
/// Satz auf dem Bildschirm — daneben ein „Erneut versuchen", das sofort hilft. Der umgekehrte
/// Fehler kostet den ganzen B-653-Ablauf. Der Tausch ist damit eindeutig.
public enum NoConnectionClassification {

    /// `true`, wenn der Code bedeutet, dass dieses Gerät keinen Weg ins Netz hatte.
    /// `nil` (kein Code bekannt) ist ausdrücklich `false` — Unwissen ist keine Offline-Aussage.
    public static func indicatesNoConnection(_ code: URLError.Code?) -> Bool {
        guard let code else { return false }
        switch code {
        case .notConnectedToInternet, .networkConnectionLost,
             .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }
}
