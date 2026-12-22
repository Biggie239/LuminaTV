import Foundation
import Synchronization
import Testing
@testable import IPTVProviders

/// B-788 — der Xtream-Client ist der einzige Ort, der Leitungszeit und JSON-Zeit überhaupt
/// auseinanderhalten kann. Von außen ist beides ein einziger `await`; ohne diese Trennung wäre
/// aus einem langsamen Xtream-Import nicht ablesbar, ob der Anbieter oder der eigene Dekodierer
/// bremst.
@Suite struct XtreamClientTimingTests {
    /// Sammelt die gemeldeten Phasen ein. `Mutex` statt `var`-Capture, weil der Empfänger
    /// `@Sendable` ist (Swift 6 strict concurrency).
    private final class Protokoll: Sendable {
        private let box = Mutex<[ProviderTimingPhase]>([])
        var phasen: [ProviderTimingPhase] { box.withLock { $0 } }
        var sink: ProviderTimingSink { { phase, _ in self.box.withLock { $0.append(phase) } } }
    }

    private func client(_ protokoll: Protokoll, liefert data: Data) -> XtreamClient {
        XtreamClient(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret",
            transport: HTTPTransport { _ in data },
            timing: protokoll.sink
        )
    }

    @Test func einAbrufMeldetHolenUndLesenGetrennt() async throws {
        let protokoll = Protokoll()
        let leer = Data("[]".utf8)

        _ = try await client(protokoll, liefert: leer).liveCategories()

        #expect(protokoll.phasen == [.holen, .lesen])
    }

    /// Die großen Bestände — Live, Filme, Serien — laufen über den toleranten Array-Weg. Nur den
    /// strengen `decode` zu messen hieße, ausgerechnet die teuren Dekodierungen auszulassen.
    @Test func auchDerToleranteArrayWegWirdGemessen() async throws {
        let protokoll = Protokoll()
        let leer = Data("[]".utf8)

        _ = try await client(protokoll, liefert: leer).liveStreams()

        #expect(protokoll.phasen == [.holen, .lesen])
    }

    /// Ein Panel, das statt einer leeren Liste `false` schickt, durchläuft im Client mehrere
    /// Anläufe. Auch dieser Weg darf keine Lesezeit verschlucken.
    @Test func auchDieToleranteSonderantwortMeldetLesezeit() async throws {
        let protokoll = Protokoll()

        let ergebnis = try await client(protokoll, liefert: Data("false".utf8)).liveStreams()

        #expect(ergebnis.isEmpty)
        #expect(protokoll.phasen == [.holen, .lesen])
    }

    @Test func ohneEmpfaengerVerhaeltSichDerClientUnveraendert() async throws {
        let ohne = XtreamClient(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret",
            transport: HTTPTransport { _ in Data("[]".utf8) }
        )

        #expect(try await ohne.liveCategories().isEmpty)
    }

    /// `measuring(into:)` darf nichts außer dem Empfänger verändern — sonst führte die Messung
    /// still einen zweiten, anders konfigurierten Client ein.
    @Test func measuringLaesstAlleUebrigenFelderUnangetastet() throws {
        let original = XtreamClient(
            host: "provider.example", port: 8080, username: "demo_user", password: "secret",
            transport: HTTPTransport { _ in Data() }, https: true
        )

        let gemessen = original.measuring(into: Protokoll().sink)

        #expect(gemessen.host == original.host)
        #expect(gemessen.port == original.port)
        #expect(gemessen.username == original.username)
        #expect(gemessen.password == original.password)
        #expect(gemessen.https == original.https)
        // Belegt am beobachtbaren Ergebnis statt an den Feldern: Die Adresse trägt Schema, Host,
        // Port und Zugangsdaten zugleich.
        #expect(try gemessen.xmltvURL() == original.xmltvURL())
    }
}
