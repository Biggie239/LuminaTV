import Foundation
import IPTVModels

/// Wie sich die App beim Anbieter zu erkennen gibt (B-654).
///
/// **Warum es das überhaupt gibt.** Einen Hintergrund-Download führt nicht die App aus, sondern
/// ein Systemdienst — und die Client-Kennung, die eine gewöhnliche Anfrage automatisch mitbekommt,
/// fehlt dabei. Anbieter, die eine Kennung verlangen, weisen solche Anfragen ab. Am 2026-08-06 von
/// außen gemessen: Dieselbe Adresse, dasselbe Konto, dasselbe Netz liefert mit **jeder beliebigen**
/// Kennung Video und antwortet ohne Kennung mit HTTP 401 und null Bytes. Genau dieses Bild zeigte
/// die Download-Zeile am Gerät, im WLAN wie im Mobilfunk.
///
/// **Die Nachbedingung trägt die Korrektheit: Die Kennung ist niemals leer.** Eine aus leeren
/// Bundle-Angaben zusammengesetzte Kennung wäre exakt der Fehler, den diese Datei behebt — ein
/// leeres Feld wird genauso abgewiesen wie ein fehlendes. Deshalb entscheidet hier nicht der
/// Aufrufer, sondern die Funktion selbst, was bei unbrauchbarer Eingabe herauskommt.
///
/// Die Kennung nennt bewusst den **eigenen** Namen (Produktentscheid des Users, 2026-08-06). Sich
/// als ein fremder Player auszugeben wäre bei diesem Anbieter genauso wirksam, aber es wäre eine
/// Falschangabe — und sie fiele auf die Füße, sobald ein Anbieter gezielt einen fremden Player
/// drosselt.
public enum DownloadClientIdentity {

    /// Greift, wenn das Bundle keine brauchbare Angabe liefert. Der Name ist der Produktname, nicht
    /// der technische Target-Name — nach außen tritt die App als LuminaTV auf.
    static let fallbackName = "LuminaTV"
    static let fallbackVersion = "1.0"

    /// Die Kopfzeilen, die jede Download-Sitzung mitsendet.
    ///
    /// Bewusst ein Wörterbuch statt einer nackten Zeichenkette: Der Adapter setzt es unverändert,
    /// ohne selbst zu wissen, welcher Schlüssel gemeint ist.
    public static func headers(name: String, version: String) -> [String: String] {
        ["User-Agent": userAgent(name: name, version: version)]
    }

    public static func userAgent(name: String, version: String) -> String {
        "\(token(name, fallback: fallbackName))/\(token(version, fallback: fallbackVersion))"
    }

    /// Ein Bestandteil der Kennung — garantiert nicht leer und ohne Zeichen, die ihn zerlegen.
    ///
    /// Das Trennzeichen zwischen Name und Version ist der Schrägstrich, und Leerzeichen beginnen in
    /// einer Client-Kennung den nächsten Bestandteil. Beide dürfen deshalb nicht **innerhalb** eines
    /// Bestandteils stehen; ein Anzeigename wie „Lumina TV" ergäbe sonst eine Kennung, die formal
    /// etwas anderes bedeutet, als sie soll.
    private static func token(_ raw: String, fallback: String) -> String {
        let allowed = raw.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" || $0 == "_"
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
        return cleaned.isEmpty ? fallback : cleaned
    }
}
