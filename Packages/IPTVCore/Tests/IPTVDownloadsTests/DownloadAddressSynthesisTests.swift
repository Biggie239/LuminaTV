import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die reinen Adressfunktionen des Synthese-Heilversuchs (B-676, PR B).
///
/// **Warum die Klassifikation strikt sein muss:** Sie entscheidet, ob eine Adresse überhaupt
/// umgeschrieben werden darf. Jede Großzügigkeit hier ist ein stiller Umbau einer Adresse, die der
/// Anbieter so gemeint hat, wie sie dasteht — und ein falsch umgeschriebenes Ziel ist schlimmer als
/// gar kein Heilversuch, weil der Rückfall aus PR A ohnehin darunter liegt.
@Suite struct DownloadAddressSynthesisTests {

    // MARK: - Was als IPv4-Literal gilt

    @Test func aStrictDottedQuadIsRecognised() throws {
        let url = try #require(URL(string: "http://203.0.113.7:15001/movie/file.mkv"))
        #expect(DownloadAddressSynthesis.strictIPv4Literal(of: url) == "203.0.113.7")
    }

    @Test func aHostnameIsNeverALiteral() throws {
        // Namen übersetzt der DNS64-Resolver des Netzes von selbst — genau deshalb funktionieren
        // sie im Mobilfunk bereits heute, und genau deshalb hat der Heilweg dort nichts zu suchen.
        for host in ["example.invalid", "203.0.113.7.nip.io", "v4-203-0-113-7.example"] {
            let url = try #require(URL(string: "http://\(host):15001/f.mkv"))
            #expect(DownloadAddressSynthesis.strictIPv4Literal(of: url) == nil)
        }
    }

    @Test func almostLiteralsAreRejected() {
        // Vier Zahlen allein genügen nicht: Zu viele oder zu wenige Gruppen, Werte über 255,
        // führende Nullen (die manche Auflöser oktal lesen) und leere Gruppen sind alle **keine**
        // eindeutigen Adressen. Im Zweifel nicht umschreiben.
        //
        // Geprüft wird hier die Zeichenketten-Regel und nicht der Umweg über eine Adresse: Ein
        // Teil dieser Hosts ergibt gar keine gültige URL — dann prüfte der Test das Scheitern von
        // `URL(string:)` statt der Regel, um die es geht.
        for host in [
            "203.0.113", "203.0.113.7.8", "203.0.113.256", "203.0.113.07",
            "203.0.113.", ".0.113.7", "203.0.113.a", "0203.0.113.7", "203.0.113.7 ",
            "", "203.0.113.-1", "203.0.113.7.", "1.2.3.4.5"
        ] {
            #expect(
                DownloadAddressSynthesis.isStrictIPv4Literal(host) == false,
                "Host \(host) darf nicht als Literal durchgehen"
            )
        }
    }

    @Test func anAlmostLiteralHostIsAlsoRejectedThroughItsURL() throws {
        // Die Adress-Variante an zwei Fällen, die als URL überhaupt zustande kommen — damit die
        // Verdrahtung zwischen `strictIPv4Literal(of:)` und der Regel mitgeprüft ist.
        for host in ["203.0.113", "203.0.113.256"] {
            let url = try #require(URL(string: "http://\(host)/f.mkv"))
            #expect(DownloadAddressSynthesis.strictIPv4Literal(of: url) == nil)
        }
    }

    @Test func plainZeroesAndTheBroadcastEdgeStayLiterals() throws {
        // Einzelne Nullen sind gültig — verboten sind nur FÜHRENDE Nullen. Die Grenzwerte gehören
        // dazu, damit die Regel nicht heimlich enger ist als ihre Beschreibung.
        for host in ["0.0.0.0", "255.255.255.255", "10.0.0.1"] {
            let url = try #require(URL(string: "http://\(host)/f.mkv"))
            #expect(DownloadAddressSynthesis.strictIPv4Literal(of: url) == host)
        }
    }

    @Test func anIPv6TargetIsNotAnIPv4Literal() throws {
        let url = try #require(URL(string: "http://[2001:db8::1]:15001/f.mkv"))
        #expect(DownloadAddressSynthesis.strictIPv4Literal(of: url) == nil)
    }

    // MARK: - Was umgeschrieben werden darf

    @Test func onlyPlainHTTPIsRewritten() throws {
        // **HTTPS-Ziele nie.** Das Zertifikat lautet auf den ursprünglichen Namen oder die
        // ursprüngliche Adresse; eine umgeschriebene Adresse ließe die Prüfung scheitern — und ein
        // Heilversuch, der die Verschlüsselung beschädigt, ist kein Heilversuch.
        let secure = try #require(URL(string: "https://203.0.113.7:15001/f.mkv"))
        #expect(DownloadAddressSynthesis.rewritten(secure, toIPv6: "64:ff9b::cb00:7107") == nil)
    }

    @Test func theRewriteKeepsPortPathAndQuery() throws {
        // Alles außer dem Host bleibt Zeichen für Zeichen stehen: Port, Pfad und Query tragen bei
        // tokenisierten Anbietern die Berechtigung, und ein verlorenes Query-Zeichen wäre ein
        // 401 statt eines Films.
        let url = try #require(URL(string: "http://203.0.113.7:15001/movie/a%20b.mkv?t=abc&x=1"))
        let rewritten = try #require(
            DownloadAddressSynthesis.rewritten(url, toIPv6: "64:ff9b::cb00:7107")
        )
        #expect(rewritten.absoluteString == "http://[64:ff9b::cb00:7107]:15001/movie/a%20b.mkv?t=abc&x=1")
    }

    @Test func theRewriteWorksWithoutAnExplicitPort() throws {
        let url = try #require(URL(string: "http://203.0.113.7/f.mkv"))
        let rewritten = try #require(
            DownloadAddressSynthesis.rewritten(url, toIPv6: "64:ff9b::cb00:7107")
        )
        #expect(rewritten.absoluteString == "http://[64:ff9b::cb00:7107]/f.mkv")
    }

    @Test func aSynthesisThatIsNotAnIPv6AddressIsRefused() throws {
        // Die Naht liefert eine Zeichenkette; was sie liefert, wird nicht geglaubt, sondern geprüft.
        // Sonst entstünde aus einer Fehlantwort eine syntaktisch gültige, inhaltlich falsche Adresse.
        let url = try #require(URL(string: "http://203.0.113.7/f.mkv"))
        for synthesized in ["", "203.0.113.7", "nicht-.eine::adresse", "2001:db8::1]"] {
            #expect(DownloadAddressSynthesis.rewritten(url, toIPv6: synthesized) == nil)
        }
    }

    @Test func aRewrittenAddressIsNeverRewrittenAgain() throws {
        // Der Heilweg läuft genau einmal je Zeile und Netz-Epoche. Diese Eigenschaft sichert das
        // zusätzlich an der Adresse selbst ab: Was schon eine v6-Adresse trägt, ist kein Literal.
        let url = try #require(URL(string: "http://203.0.113.7:15001/f.mkv"))
        let rewritten = try #require(
            DownloadAddressSynthesis.rewritten(url, toIPv6: "64:ff9b::cb00:7107")
        )
        #expect(DownloadAddressSynthesis.strictIPv4Literal(of: rewritten) == nil)
    }
}
