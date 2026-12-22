import Foundation
import Testing
@testable import IPTVProviders

/// Der Abbruch darf auf dem Xtream-Weg nicht eingewickelt werden (B-612 PR 3).
///
/// **Der Fund war eine Lücke zwischen zwei richtigen Stellen.** Der Import-Koordinator übersetzte
/// einen abgebrochenen Netzabruf bereits korrekt — aber Xtream-Anfragen laufen an ihm vorbei,
/// direkt über den Client. Dort wurde jeder Nicht-Xtream-Fehler in `.transport` verpackt, auch ein
/// Abbruch. Beim Importer war er dann nicht mehr von einem echten Netzproblem zu unterscheiden:
/// Die Oberfläche meldete einen Fehler, obwohl der Nutzer selbst abgebrochen hatte.
///
/// **Warum der Test am Client hängt und nicht am Importer:** Hier ist die einzige
/// Verpackungsstelle des Xtream-Pfads. Wird sie geschützt, gilt die Zusage auch für jeden
/// künftigen Endpunkt, ohne dass jemand daran denken muss.
@Suite struct XtreamClientCancellationTests {
    private func makeClient(_ transportError: Error) -> XtreamClient {
        XtreamClient(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret",
            transport: HTTPTransport { _ in throw transportError }
        )
    }

    /// Ein `CancellationError` kommt unverändert wieder heraus.
    @Test func einAbbruchWirdNichtInTransportEingewickelt() async {
        let client = makeClient(CancellationError())
        await #expect(throws: CancellationError.self) { _ = try await client.authenticate() }
    }

    /// **Die Gegenprobe trägt die eigentliche Aussage.** Ein echter Netzfehler muss weiterhin als
    /// `.transport` ankommen — sonst hätte der Fix aus jedem Fehler einen Abbruch gemacht und
    /// echte Probleme stumm geschluckt.
    @Test func einEchterNetzfehlerBleibtEinTransportfehler() async {
        let client = makeClient(URLError(.notConnectedToInternet))
        await #expect(throws: XtreamError.self) { _ = try await client.authenticate() }
    }

    /// Und die Zusage gilt für jeden Endpunkt, nicht nur für die Anmeldung — das ist der Grund,
    /// warum die Übersetzung an der gemeinsamen Stelle sitzt.
    @Test func dieZusageGiltFuerJedenEndpunkt() async {
        let client = makeClient(CancellationError())
        await #expect(throws: CancellationError.self) { _ = try await client.liveStreams() }
    }
}
