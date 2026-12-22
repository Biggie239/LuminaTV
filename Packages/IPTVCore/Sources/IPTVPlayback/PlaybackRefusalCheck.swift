import Foundation

/// Warum ein Titel nicht abspielbar war — soweit die **Antwort des Anbieters** es hergibt (B-662).
///
/// **Der gemessene Befund, den das beantwortet:** Rund jeder sechste Titel eines Anbieters liefert
/// kein Video, sondern eine Fehlerseite. Das ist kein Fehler der App. Tückisch daran ist, dass er
/// vorab nicht erkennbar ist: Auf die reine Existenzfrage (`HEAD`) antwortet derselbe Titel mit
/// `200`, erst der echte Abruf wird abgewiesen — in der Nachmessung reproduzierbar mit **406**.
///
/// **Deshalb ist das hier eine Nachbetrachtung, keine Vorprüfung.** Sie läuft ausschließlich,
/// nachdem die Wiedergabe bereits gescheitert ist — im gesunden Fall entsteht keine einzige
/// zusätzliche Anfrage.
public enum PlaybackRefusalCheck {

    /// Was die Antwort über den Titel aussagt.
    public enum Verdict: Sendable, Equatable {
        /// Der Anbieter stellt **diesen Titel** nicht bereit.
        case providerRefusesTitle
        /// Die Antwort erklärt nichts. **Der Regelfall**, und bewusst so: Eine falsche Erklärung
        /// ist schlimmer als keine, weil sie die Nutzerin von der echten Ursache wegführt.
        case inconclusive
        /// **400: Die Anfrage wurde abgewiesen** (B-966). Allein kein Urteil über den Titel — 400 kann
        /// ebenso eine kaputte Anfrage sein —, deshalb wertet die allgemeine Nachfrage es wie
        /// `.inconclusive`. Nur die Nachfrage aus der Wartekarte (früher Fehler bei Grenze 1) liest es
        /// als toten Titel: Dort antwortete Testanbieter A für einen Film ohne Datei gemessen mit 400
        /// (nach einer Weiterleitung), Nutzerentscheid 2026-12-15.
        case badRequest
        /// **458: Der Zugang ist noch belegt** (B-966). Gemessen bei Testanbieter A nach einem Netzwechsel,
        /// während die alte Verbindung den einzigen Zugang hielt. Nie ein Urteil über den Titel.
        case accountBusy
    }

    /// **Eine Positivliste, und das ist die ganze Sicherheit dieser Prüfung**.
    ///
    /// Die erste Fassung fragte umgekehrt — „alles im 4xx-Bereich außer 401/403 ist eine
    /// Titel-Ablehnung", plus „Status 200 mit HTML zählt auch". Beides ging über den gemessenen
    /// Befund hinaus und fing dabei genau die Fälle mit ein, die an anderer Stelle sorgfältig
    /// ausgeschlossen waren:
    ///
    /// - **429 (Drosselung)** hätte unter Drosselung *jeden* Titel als „nicht verfügbar" gemeldet —
    ///   ausgerechnet unter den Bedingungen, wegen derer es das Anfragebudget überhaupt gibt
    ///   (B-664).
    /// - **408 (Zeitüberschreitung)** beschreibt die Anfrage, nicht den Titel.
    /// - **Status 200 mit HTML** kann ebenso gut eine abgelaufene Sitzung oder erschöpfte
    ///   Zugangsdaten sein — `DownloadPayloadCheck` dokumentiert genau diesen Fall. Der Medientyp
    ///   belegt nur, dass die Antwort **kein Medium** ist, nicht dass **dieser Titel** fehlt. Wer
    ///   dort „Titel nicht verfügbar" läse, käme nie auf seine Zugangsdaten (dieselbe Begründung
    ///   wie bei 401/403).
    ///
    /// Aufgenommen ist deshalb nur, was sich auf **die angefragte Ressource** bezieht: nicht
    /// gefunden, dauerhaft entfernt, in dieser Form nicht auslieferbar (der gemessene Fall), aus
    /// rechtlichen Gründen gesperrt. Alles andere schweigt — auch um den Preis, einen echten Fall
    /// gelegentlich nicht zu erklären.
    private static let titleSpecificStatusCodes: Set<Int> = [
        404, // Not Found
        406, // Not Acceptable — der reproduzierbar gemessene Fall
        410, // Gone
        451  // Unavailable For Legal Reasons
    ]

    /// Ordnet die Antwort auf den Nachfrage-Abruf ein.
    ///
    /// **Der Medientyp fließt bewusst NICHT ein** (s. Liste oben): Er unterscheidet nur
    /// Medium von Nicht-Medium, und eine Nicht-Medium-Antwort kann jede Ursache haben.
    public static func verdict(statusCode: Int) -> Verdict {
        if titleSpecificStatusCodes.contains(statusCode) { return .providerRefusesTitle }
        switch statusCode {
        case 400: return .badRequest
        case 458: return .accountBusy
        default: return .inconclusive
        }
    }
}

/// Die **eine** Nachfrage nach einem gescheiterten Start (B-662).
///
/// **Das Budget ist Teil der Zusage, nicht eine Optimierung:** genau eine Anfrage, kurzer
/// Zeitdeckel, keine Wiederholung, keine Zwischenspeicherung, und nur der Antwortkopf wird gelesen
/// — der Rumpf wird nie heruntergeladen. Zusätzliche Anfragen an denselben Anbieter haben dieses
/// Projekt schon einen ganzen Tag Beweislage gekostet (B-664); eine Diagnose, die selbst zur Last
/// wird, ist keine.
///
/// **Nur für Netzadressen.** Ein lokal heruntergeladener Titel hat keinen Anbieter, den man fragen
/// könnte — dort entsteht nie eine Anfrage.
public struct PlaybackRefusalProbe: Sendable {

    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 5) {
        self.timeout = timeout
    }

    /// `nil` heißt: Es wurde **gar nicht** gefragt — die Adresse ist keine Netzadresse, oder der
    /// Aufruf wurde abgebrochen. Der Aufrufer unterscheidet das bewusst von `.inconclusive`
    /// („gefragt, aber die Antwort erklärt nichts").
    public func verdict(for url: URL) async -> PlaybackRefusalCheck.Verdict? {
        guard let schema = url.scheme?.lowercased(), schema == "http" || schema == "https" else {
            return nil
        }
        let konfiguration = URLSessionConfiguration.ephemeral
        konfiguration.timeoutIntervalForRequest = timeout
        // **Beide Deckel, und das ist kein Gürtel-und-Hosenträger**:
        // `timeoutIntervalForRequest` begrenzt nur die PAUSE zwischen zwei Datenpaketen — ein
        // Anbieter, der langsam tröpfelt oder über mehrere träge Weiterleitungen führt, hält die
        // Anfrage damit beliebig lange am Leben. Die Gesamtdauer steckt in
        // `timeoutIntervalForResource` und stünde sonst auf ihrem sehr langen Standardwert. Ohne
        // diese Zeile war die Zusage „kurzer Zeitdeckel" nur behauptet.
        konfiguration.timeoutIntervalForResource = timeout
        konfiguration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        konfiguration.httpShouldSetCookies = false
        let sitzung = URLSession(configuration: konfiguration)
        defer { sitzung.invalidateAndCancel() }

        var anfrage = URLRequest(url: url)
        // **Die Anfrage muss ein echter Abruf sein.** Der Befund zeigt sich ausgerechnet NICHT bei
        // `HEAD`: Dort antwortet derselbe Titel mit 200. Die Bereichsangabe hält die Antwort
        // trotzdem klein, und gelesen wird ohnehin nur der Kopf.
        anfrage.httpMethod = "GET"
        anfrage.setValue("bytes=0-1", forHTTPHeaderField: "Range")

        do {
            let (bytes, antwort) = try await sitzung.bytes(for: anfrage)
            // Der Rumpf wird bewusst NICHT gelesen — die Aussage steht vollständig im Kopf.
            bytes.task.cancel()
            guard let http = antwort as? HTTPURLResponse else { return .inconclusive }
            return PlaybackRefusalCheck.verdict(statusCode: http.statusCode)
        } catch {
            // **Ein Fehlschlag der Nachfrage erklärt nichts** und darf nichts behaupten: Er kann
            // ebenso gut an der Verbindung liegen wie am Anbieter. Dann bleibt es beim Text, den
            // die Wiedergabe-Engine gemeldet hat.
            return Task.isCancelled ? nil : .inconclusive
        }
    }
}
