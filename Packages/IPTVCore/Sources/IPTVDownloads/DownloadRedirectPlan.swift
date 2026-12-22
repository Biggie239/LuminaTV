import Foundation
import IPTVModels

/// Was eine einzelne Antwort der Vorauflösung bedeutet (B-676, ADR 0004).
///
/// **Typisiert und nicht als Optional**, weil die Fälle Verschiedenes nach sich ziehen: `refused`
/// darf nie wiederholt werden, `noRedirect` heißt „hier gibt es nichts zu heilen", und `unusable`
/// ist die ehrliche Sammelantwort für alles, worüber diese Stelle nichts weiß.
public enum DownloadRedirectStep: Sendable, Equatable {
    /// Weiterleitung mit brauchbarem Ziel — der nächste Sprung.
    case follow(URL)
    /// Der Endpunkt liefert direkt. Dann gibt es keine Weiterleitung, also auch kein Literal, das
    /// der Heilweg übersetzen könnte.
    case noRedirect
    /// Der Anbieter weist ab (401/403). **Nie wiederholen** — die B-654-Lehre: Ein zweiter Anlauf
    /// gegen eine ablehnende Gegenstelle kostet Budget und kann eine IP-bezogene Sperre auslösen.
    case refused
    /// Alles andere: keine Location, kaputte Location, unerwarteter Status.
    case unusable
}

/// Die Vorauflösung der Weiterleitung als reine Rechnung.
///
/// Der Netzzugriff selbst liegt hinter einer Naht; hier steht nur, was aus einer Antwort folgt und
/// wann die Kette endet. Beides ist genau der Teil, an dem ein Fehler nicht auffällt — eine falsch
/// gelesene Location führt den Heilweg auf ein fremdes Ziel.
public enum DownloadRedirectPlan {

    /// Wie viele Sprünge die Vorauflösung höchstens macht.
    ///
    /// **Ein Deckel, kein Optimum.** Drei deckt jede Kette ab, die in der Messung vom 2026-08-08
    /// vorkam (Anbieter → Auslieferungsrechner ist einer), und begrenzt zugleich, was eine
    /// fehlkonfigurierte Gegenstelle an Anfragen auslösen kann (B-664). Was darüber liegt, endet
    /// im sichtbaren Rückfall statt in einer Schleife.
    public static let hopLimit = 3

    /// Wie lange ein einzelner Sprung dauern darf.
    ///
    /// Deutlich kürzer als die Erste-Byte-Frist: Dieser Weg läuft **im App-Prozess**, wo dieselben
    /// Ziele in der Messung in Millisekunden antworteten. Er ist der schnelle Teil des
    /// Heilversuchs, und die Nutzerin wartet zu diesem Zeitpunkt schon eine Minute.
    public static let hopTimeout: TimeInterval = 15

    /// Die Deutung einer Antwort.
    ///
    /// **Die Location wird gegen die angefragte Adresse aufgelöst**, weil sie relativ sein darf.
    /// Ohne diese Auflösung entstünde aus `/stream/x.mkv` eine unbrauchbare Adresse — und der
    /// Heilweg endete grundlos im Rückfall.
    public static func step(statusCode: Int, location: String?, from url: URL) -> DownloadRedirectStep {
        switch statusCode {
        case 401, 403:
            return .refused
        case 200..<300:
            return .noRedirect
        case 300..<400:
            // **Getrimmt, bevor entschieden wird.** Eine Location aus reinem Leerraum löst sich
            // gegen die angefragte Adresse zu genau dieser Adresse auf — der Sprung ginge auf sich
            // selbst und der Heilweg drehte im Kreis, statt ehrlich aufzugeben.
            let trimmed = location?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let trimmed, !trimmed.isEmpty,
                  let target = URL(string: trimmed, relativeTo: url)?.absoluteURL,
                  target.host != nil, let scheme = target.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return .unusable }
            // Ein Sprung auf dieselbe Adresse ist keiner. Der Hop-Deckel fängt eine Schleife
            // ohnehin, aber sie hier zu erkennen kostet nichts und spart zwei Anfragen.
            guard target != url.absoluteURL else { return .unusable }
            return .follow(target)
        default:
            return .unusable
        }
    }
}
