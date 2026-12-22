import Foundation
import IPTVModels
import IPTVSync

/// Das Urteil über eine abgeschlossene Systemantwort: übernehmen oder sichtbar ablehnen.
public enum DownloadTransferVerdict: Sendable, Equatable {
    /// Übernehmen. Die Endung stammt aus der Antwort; `nil` heißt „keine brauchbare gefunden",
    /// den Rückgriff auf den Katalogwert der Zeile macht die Registry-Tür.
    case accept(containerExtension: String?)
    case reject(DownloadFailureReason)
}

/// Die Beurteilung einer Systemantwort — **als reine Rechnung im Paket, nicht im App-Target.**
///
/// Der URLSession-Adapter selbst ist nicht testbar: Das App-Target hat kein Test-Target. Alles,
/// was an ihm entscheidbar ist, liegt deshalb hier. Zurück bleibt dort nur das Übersetzen von
/// Rückrufen in Ereignisse — und genau das ist die Absicht: Was geprüft werden kann, gehört
/// dorthin, wo es geprüft wird.
///
/// **Die zweite Aufgabe ist Geheimnisschutz (ADR 0002).** `failureReason(for:)` ist die einzige
/// Stelle im gesamten Download-Pfad, die einen Systemfehler zu sehen bekommt, und sie liest
/// ausschließlich den Fehlercode. Weder `localizedDescription` noch `userInfo` werden berührt:
/// Dort steht unter `NSErrorFailingURLKey` die vollständige Adresse samt Zugangsdaten. Oberhalb
/// dieser Funktion existieren nur noch die geschlossenen Fälle von `DownloadFailureReason`.
public enum DownloadTransferAssessment {

    /// Reihenfolge: Status prüfen → Inhalt prüfen → Endung ableiten.
    ///
    /// Der Status kommt zuerst, weil eine Fehlerantwort unabhängig von ihrem Inhalt keine Datei
    /// ist. Danach entscheidet die Negativliste aus `DownloadPayloadCheck`, ob überhaupt ein
    /// Medium ankam — sie ist bewusst keine Positivliste, weil Anbieter Filme regelmäßig ohne
    /// Typangabe ausliefern.
    public static func verdict(
        statusCode: Int?, mimeType: String?, finalURL: URL?, suggestedFilename: String?
    ) -> DownloadTransferVerdict {
        if let statusCode, !(200..<300).contains(statusCode) {
            return .reject(.transferFailed)
        }
        switch DownloadPayloadCheck.rejection(
            mimeType: mimeType, finalURL: finalURL, suggestedFilename: suggestedFilename
        ) {
        case .manifest:
            return .reject(.unsupportedFormat)
        case .notMedia:
            return .reject(.notMedia)
        case nil:
            return .accept(
                containerExtension: containerExtension(
                    finalURL: finalURL, suggestedFilename: suggestedFilename
                )
            )
        }
    }

    /// **Der vorgeschlagene Dateiname schlägt die Adresse.** Er ist die Absicht des Anbieters;
    /// die Adresse trägt bei Endpunkten wie `play.php` eine Endung, die nichts über den Inhalt
    /// sagt. Dieselbe Rangfolge wie in der Verzeichnis-Erkennung, aus demselben Grund.
    ///
    /// **Beide Quellen laufen durch die Allowlist**. Ohne sie wäre jeder Text
    /// hinter dem letzten Punkt eine „Endung": `play.php` legte den Film als `.php` ab und
    /// leitete die Wiedergabe fehl, und `session.<access-token>` schriebe Bruchstücke des Tokens
    /// in einen dauerhaften Dateinamen — der Bruch von ADR 0002 an genau der Stelle, die ihn
    /// sichern soll. `URLResponse.suggestedFilename` schützt davor nicht: Fehlt ein echter
    /// `Content-Disposition`-Name, bildet das System ihn aus eben dieser Adresse.
    ///
    /// Der Import-Pfad hat diese Sicherung seit einem gleichlautenden Fund auf PR #208; sie
    /// hier nicht wiederzuverwenden war der eigentliche Fehler.
    private static func containerExtension(
        finalURL: URL?, suggestedFilename: String?
    ) -> String? {
        if let fromName = MediaContainerExtension.known(
            suggestedFilename.map { URL(filePath: $0).pathExtension }
        ) {
            return fromName
        }
        return MediaContainerExtension.known(finalURL?.pathExtension)
    }

    /// Übersetzt den Systemfehler in einen typisierten Grund — **ohne ihn je zu lesen.**
    ///
    /// Ein selbst ausgelöster Abbruch braucht hier keinen Sonderfall: Sein Ereignis prallt an der
    /// Registry-Tür ohnehin als `staleAttempt` ab, weil die Zeile den Versuch dann nicht mehr
    /// trägt. Als `transferInterrupted` gemeldet zu werden ist für den verbleibenden Fall — einen
    /// vom System abgebrochenen Transfer — die richtige Auskunft.
    public static func failureReason(for error: any Error) -> DownloadFailureReason {
        guard let urlError = error as? URLError else { return .transferFailed }
        // Die geteilten Netzfälle stehen seit B-700 an EINER Stelle, weil die Auflösung dieselbe
        // Frage stellt und ihre eigene Liste auseinandergelaufen war. Die Reihenfolge ist
        // unkritisch: Die drei unten behandelten Codes kommen dort nicht vor.
        //
        // **Nicht mit `NoConnectionClassification` zusammenlegen** (B-653, ausdrücklich geprüft) —
        // die Begründung steht an beiden Typen.
        if let shared = DownloadNetworkFailureClassification.reason(for: urlError.code) {
            return shared
        }
        switch urlError.code {
        case .cancelled:
            return .transferInterrupted
        case .cannotCreateFile, .cannotWriteToFile:
            return .storageUnavailable
        default:
            return .transferFailed
        }
    }
}
