import Foundation
import IPTVModels

/// Die reinen Adressfunktionen des Synthese-Heilversuchs (B-676, ADR 0004).
///
/// **Was hier entschieden wird und warum es hier liegt:** Ob eine Adresse überhaupt umgeschrieben
/// werden darf, und wie die umgeschriebene aussieht. Beides ist reine Rechnung ohne Netz, ohne Uhr
/// und ohne Zustand — und beides ist der Teil des Heilwegs, an dem ein Fehler nicht auffällt,
/// sondern still eine andere Adresse anfragt, als der Anbieter gemeint hat. Deshalb liegt es im
/// Paket, wo es geprüft wird, und nicht im App-Target, das kein Test-Target hat.
///
/// **Die Grundhaltung ist Strenge, nicht Großzügigkeit.** Jeder Zweifelsfall endet mit „nicht
/// umschreiben" und damit im sichtbaren Rückfall aus der Erste-Byte-Frist. Das ist kein Verlust:
/// Der Rückfall liegt ohnehin darunter, und eine falsch umgeschriebene Adresse wäre schlimmer als
/// gar kein Heilversuch.
public enum DownloadAddressSynthesis {

    /// Der Host dieser Adresse **genau dann**, wenn er ein striktes IPv4-Zahlen-Literal ist.
    ///
    /// **Strikt heißt: vier Dezimalgruppen, je 0–255, ohne führende Nullen.** Die führenden Nullen
    /// sind kein Formalismus — manche Auflöser lesen `0203` oktal, und eine Adresse, über deren
    /// Bedeutung sich zwei Beteiligte uneinig sein können, darf nicht umgeschrieben werden.
    ///
    /// **Warum nur Literale überhaupt in Frage kommen:** Namen übersetzt der DNS64-Resolver des
    /// Netzes von selbst — genau deshalb funktionieren sie im Mobilfunk bereits heute. Der Heilweg
    /// hat dort nichts zu suchen und würde nur eine funktionierende Auflösung durch eine eigene
    /// ersetzen.
    public static func strictIPv4Literal(of url: URL) -> String? {
        guard let host = url.host(percentEncoded: false), isStrictIPv4Literal(host) else {
            return nil
        }
        return host
    }

    /// Dieselbe Prüfung ohne Adresse — für Aufrufer, die nur eine Zeichenkette in der Hand haben.
    ///
    /// Bewusst von Hand statt über `inet_pton`: Jenes akzeptiert je nach Plattform auch verkürzte
    /// und oktale Schreibweisen und wäre damit genau die Großzügigkeit, die hier nicht sein darf.
    public static func isStrictIPv4Literal(_ host: String) -> Bool {
        let groups = host.split(separator: ".", omittingEmptySubsequences: false)
        guard groups.count == 4 else { return false }
        return groups.allSatisfy { group in
            guard !group.isEmpty, group.count <= 3,
                  group.allSatisfy(\.isASCII), group.allSatisfy(\.isNumber),
                  let value = Int(group), value <= 255 else { return false }
            // Führende Null nur, wenn die Gruppe genau „0" ist.
            return group.count == 1 || group.first != "0"
        }
    }

    /// Dieselbe Adresse mit synthetisiertem IPv6-Host — oder `nil`, wenn sie nicht umgeschrieben
    /// werden darf.
    ///
    /// **Zwei Tore, und beide sind Ablehnungsgründe, keine Reparaturen:**
    ///
    /// 1. **Nur Klartext-HTTP.** Bei HTTPS lautet das Zertifikat auf den ursprünglichen Namen oder
    ///    die ursprüngliche Adresse; eine umgeschriebene Adresse ließe die Prüfung scheitern. Ein
    ///    Heilversuch, der die Verschlüsselung beschädigt, ist keiner.
    /// 2. **Die gelieferte Synthese wird geprüft, nicht geglaubt.** Die Naht dahinter gibt eine
    ///    Zeichenkette zurück; aus einer Fehlantwort entstünde sonst eine syntaktisch gültige,
    ///    inhaltlich falsche Adresse.
    ///
    /// Alles außer dem Host bleibt Zeichen für Zeichen stehen — Port, Pfad und Query tragen bei
    /// tokenisierten Anbietern die Berechtigung.
    public static func rewritten(_ url: URL, toIPv6 address: String) -> URL? {
        guard url.scheme?.lowercased() == "http" else { return nil }
        guard isIPv6Literal(address) else { return nil }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        // **Die Klammern gehören ausdrücklich dazu.** `URLComponents` setzt sie nicht selbst; eine
        // ungeklammerte v6-Adresse im Host ergibt eine ungültige Adresse, und `components.url`
        // liefert dann `nil`. Am Doppelpunkt der Adresse endete sonst der Host und begänne der Port.
        components.host = "[\(address)]"
        return components.url
    }

    /// Ob die Zeichenkette eine IPv6-Adresse ist — über `inet_pton`, das für v6 keine
    /// Kurzschreibweisen mit abweichender Bedeutung kennt.
    ///
    /// Eine Zonen-Kennung (`%en0`) wird abgelehnt: Sie gilt nur lokal und hätte in einer Adresse,
    /// die an einen Systemdienst weitergereicht wird, keine verlässliche Bedeutung.
    static func isIPv6Literal(_ address: String) -> Bool {
        guard !address.isEmpty, !address.contains("%") else { return false }
        var buffer = in6_addr()
        return address.withCString { inet_pton(AF_INET6, $0, &buffer) == 1 }
    }
}
