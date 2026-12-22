import Foundation
import IPTVModels

/// Prüft an einer HTTP-Antwort, ob das Geladene überhaupt eine Mediendatei sein KANN
/// (B-624).
///
/// **Warum das nicht an der angefragten Adresse hängen darf:** Der Transferdienst entscheidet vor
/// dem Start allein anhand der Endung, ob eine Datei oder ein HLS-Paket geladen wird. Was danach
/// tatsächlich zurückkommt, kann etwas ganz anderes sein — und ein Datei-Transfer mit Status 200
/// galt bislang bedingungslos als fertiger Download. Zwei belegte Fälle:
///
/// - Viele Anbieter liefern ihre Wiedergabeadressen ohne Endung aus und antworten mit einer
///   HLS-/DASH-Playlist oder leiten auf eine um. Gespeichert würde nur das Inhaltsverzeichnis,
///   die eigentlichen Bruchstücke blieben im Netz.
/// - Ist ein Token abgelaufen oder die Sitzung erschöpft, antworten Anbieter regelmäßig mit
///   Status 200 und einer HTML- oder JSON-Fehlerseite statt mit einem Fehlerstatus.
///
/// In beiden Fällen stünde die Zeile als „Verfügbar offline", während die Wiedergabe ohne Netz
/// zwangsläufig scheitert. Ein sichtbarer Fehlschlag ist die ehrlichere Auskunft.
///
/// **Bewusst eine Negativliste:** Geprüft wird auf bekannte Nicht-Medien, nicht auf eine Liste
/// erlaubter Medientypen. Anbieter liefern Filme regelmäßig als `application/octet-stream` oder
/// ganz ohne Typangabe aus; eine Positivliste würde genau diese gültigen Downloads abweisen. Ein
/// fälschlich abgewiesener Download ist für den Nutzer teurer als ein durchgerutschter Sonderfall.
///
/// **Warum als eigener Typ im Paket:** Die Entscheidung ist eine reine Rechnung auf drei Werten
/// und gehört damit dorthin, wo sie geprüft werden kann — die App-Targets haben kein Test-Target.
public enum DownloadPayloadCheck {
    /// Warum die Antwort nicht als fertige Offline-Datei zählt. Die Fälle sind getrennt, weil sie
    /// dem Nutzer Unterschiedliches sagen: Ein Format ist dauerhaft ungeeignet, eine Fehlerseite
    /// ist ein vorübergehender Zustand, den ein erneuter Versuch auflösen kann.
    public enum Rejection: Sendable, Equatable {
        /// Nur ein Inhaltsverzeichnis (HLS/DASH) — die Bruchstücke liegen woanders.
        case manifest
        /// Erkennbar kein Medium, etwa eine HTML- oder JSON-Fehlerseite mit Status 200.
        case notMedia
    }

    private static let manifestMIMETypes: Set<String> = [
        "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl",
        "audio/x-mpegurl", "application/dash+xml", "video/vnd.mpeg.dash.mpd"
    ]

    private static let manifestExtensions: Set<String> = ["m3u8", "m3u", "mpd"]

    /// Typen, die niemals ein Medium tragen.
    ///
    /// **`application/xml` gehört dazu** (Korrektur meiner eigenen
    /// Begründung): Ich hatte den Typ zunächst ausgenommen, weil DASH gelegentlich so ausgeliefert
    /// wird und „oben bereits als Verzeichnis erfasst" sei. Das stimmt nur, wenn Adresse oder
    /// Dateiname `.mpd` verraten — bei einem endungslosen Endpunkt tut das keiner von beiden, und
    /// die Antwort rutschte als Medium durch. XML ist nie ein Medien-Container; ob dahinter ein
    /// DASH-Verzeichnis oder eine Fehlerseite steckt, ist von hier aus nicht zu entscheiden und
    /// für die Ablehnung auch nicht nötig. Sie fällt als `notMedia` aus, also wiederholbar — ein
    /// echtes DASH scheitert beim nächsten Versuch erneut, eine Fehlerseite kann verschwinden.
    private static let nonMediaMIMETypes: Set<String> = [
        "text/html", "application/xhtml+xml", "text/plain", "text/xml", "application/xml",
        "application/json", "text/json", "text/css", "text/javascript"
    ]

    /// `finalURL` ist die ZIELadresse der Antwort, nicht die angefragte — nach einer Umleitung
    /// stehen dort unterschiedliche Werte, und nur die Zieladresse sagt, was tatsächlich ankam.
    /// `nil` bedeutet: Es spricht nichts dagegen, das Geladene als Mediendatei zu übernehmen.
    public static func rejection(
        mimeType: String?, finalURL: URL?, suggestedFilename: String?
    ) -> Rejection? {
        let type = mimeType.map(normalized)
        if let type, manifestMIMETypes.contains(type) { return .manifest }
        if isManifestExtension(finalURL?.pathExtension) { return .manifest }
        if isManifestExtension(suggestedFilename.map { URL(filePath: $0).pathExtension }) { return .manifest }
        if let type, nonMediaMIMETypes.contains(type) { return .notMedia }
        return nil
    }

    /// **Beide Angaben zählen, nicht die erstbeste**: Die frühere Fassung
    /// nahm die Endung der Zieladresse und sah den vorgeschlagenen Dateinamen nur an, wenn dort
    /// gar keine stand. Endpunkte wie `play.php` tragen aber eine Endung — nur eben eine
    /// nichtssagende —, und genau sie liefern die Playlist oft unter einem `Content-Disposition`
    /// wie `stream.m3u8` aus. Die Adresse verdeckte damit den einzigen Hinweis, den es gab.
    private static func isManifestExtension(_ pathExtension: String?) -> Bool {
        guard let pathExtension, !pathExtension.isEmpty else { return false }
        return manifestExtensions.contains(pathExtension.lowercased())
    }

    /// `Content-Type` bringt oft Parameter mit (`…mpegurl; charset=UTF-8`); ohne diese Kürzung
    /// ginge die Erkennung genau bei den Anbietern daneben, die sie mitschicken.
    private static func normalized(_ mimeType: String) -> String {
        mimeType.split(separator: ";", maxSplits: 1).first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? mimeType.lowercased()
    }
}
