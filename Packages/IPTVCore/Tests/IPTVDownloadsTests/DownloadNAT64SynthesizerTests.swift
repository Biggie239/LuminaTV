import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Adress-Synthese über `getaddrinfo` (B-676, ADR 0004).
///
/// **Was diese Suite prüfen kann und was nicht — ausdrücklich:** Ob auf einem NAT64-Netz wirklich
/// eine v6-Adresse zurückkommt, entscheidet das Netz des ausführenden Rechners; das ist Gegenstand
/// der Gerätematrix am Kontrollserver, nicht eines Unit-Tests. Hier wird das geprüft, was
/// netzunabhängig gilt: dass der Aufruf **lokal** bleibt (ein Literal löst keine Namensanfrage
/// aus), dass er nur strikte Literale annimmt, dass er auf einem gewöhnlichen Netz ehrlich `nil`
/// sagt statt eine v4-Adresse durchzureichen — und dass seine Frist hält.
@Suite struct DownloadNAT64SynthesizerTests {

    private let synthesizer = DownloadNAT64Synthesizer()

    @Test func anythingButAStrictLiteralIsRefusedWithoutAsking() async {
        // Der Riegel davor ist kein Formalismus: Ohne ihn stünde eine beliebige Zeichenkette in
        // einer Namensauflösung — und die befragt dann tatsächlich das Netz. Ein Name gehört nie
        // in diesen Weg, er wird vom Resolver des Netzes ohnehin übersetzt.
        for input in ["example.invalid", "203.0.113", "203.0.113.07", "", "2001:db8::1"] {
            #expect(await synthesizer.synthesizedIPv6(forIPv4Literal: input, timeout: 1) == nil)
        }
    }

    @Test func aPlainNetworkAnswersHonestlyWithoutSynthesis() async {
        // Auf einem Rechner ohne NAT64 — jedem Entwicklungsrechner und jedem CI-Läufer — gibt es
        // keine v6-Entsprechung für ein v4-Literal. Die richtige Antwort ist dann `nil`, **nicht**
        // die durchgereichte v4-Adresse: Nur so endet der Heilweg dort folgenlos im Rückfall,
        // statt eine Adresse umzuschreiben, die gar nicht übersetzt wurde.
        //
        // Sollte dieser Test je auf einem NAT64-Läufer laufen, ist ein Ergebnis auch in Ordnung —
        // dann muss es aber eine echte v6-Adresse sein. Beides zusammen ist die netzunabhängige
        // Zusage.
        let synthesized = await synthesizer.synthesizedIPv6(
            forIPv4Literal: "203.0.113.7", timeout: 2
        )
        if let synthesized {
            #expect(DownloadAddressSynthesis.isIPv6Literal(synthesized))
        }
    }

    @Test func theLookupStaysLocalAndReturnsWellBeforeItsDeadline() async {
        // Ein Zahlen-Literal löst keine Namensanfrage aus; der Aufruf ist eine lokale Rechnung über
        // das Präfix des Netzes. Die Frist ist das Sicherheitsnetz für den blockierenden C-Aufruf,
        // nicht der Normalfall — bliebe sie es, liefe der Heilweg regelmäßig in seine eigene
        // Obergrenze und der Nutzer wartete zweimal umsonst.
        let start = ContinuousClock.now
        _ = await synthesizer.synthesizedIPv6(forIPv4Literal: "203.0.113.7", timeout: 5)
        #expect(start.duration(to: .now) < .seconds(2))
    }

    @Test func anExpiredDeadlineEndsTheAttemptInsteadOfWaiting() async {
        // Bei einer Frist von null Sekunden kommt die Antwort sofort — **welche** von beiden das
        // Rennen gewinnt, ist bewusst nicht behauptet: Auf einem NAT64-Läufer kann die lokale
        // Auflösung schneller sein als die Frist, und ein Test, der hier `nil` verlangte, wäre auf
        // genau dem Netz falsch, für das dieser Code existiert.
        //
        // Zugesagt ist das, was die Aufrufstelle braucht: Es wird nicht gewartet, und was
        // herauskommt, ist entweder nichts oder eine gültige v6-Adresse.
        let start = ContinuousClock.now
        let synthesized = await synthesizer.synthesizedIPv6(
            forIPv4Literal: "203.0.113.7", timeout: 0
        )
        #expect(start.duration(to: .now) < .seconds(1))
        if let synthesized {
            #expect(DownloadAddressSynthesis.isIPv6Literal(synthesized))
        }
    }

    // MARK: - Die Fähigkeitsprüfung (B-719 PR 1, ①)

    @Test func theDiscoveryStaysWithinItsDeadline() async {
        // Dieselbe Rennen-gegen-die-Frist-Konstruktion wie beim Heilweg selbst — hier mit dem
        // Discovery-Hostnamen statt einem Literal.
        let start = ContinuousClock.now
        _ = await synthesizer.offersNAT64Prefix(timeout: 0)
        #expect(start.duration(to: .now) < .seconds(1))
    }
}
