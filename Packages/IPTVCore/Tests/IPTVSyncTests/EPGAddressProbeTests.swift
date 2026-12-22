import Foundation
import Testing
@testable import IPTVSync

struct EPGAddressProbeTests {
    @Test func emptyAddressIsSkipped() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, _ in Data("<tv/>".utf8) })
        #expect(await probe.probe("") == .skipped)
        #expect(await probe.probe("   ") == .skipped)
    }

    /// Der Zeitablauf-GEWINN war ungetestet. `race` nimmt das erste fertige
    /// Kind; der Abbruch-Test bricht nach 50 ms ab, waehrend der Standard-Zeitablauf bei 8 s liegt —
    /// der Zweig „Schlaf lief durch, also `.unreachable`" wurde also nie betreten. Lieferte er
    /// irrtuemlich `nil`, bliebe der Abbruch-Test gruen, und eine haengende Adresse zeigte dem
    /// Nutzer nie „nicht erreichbar". Deshalb hier ein haengender Abruf mit kurzem Zeitablauf.
    @Test func hangingProbeTimesOutWithAVerdict() async {
        let probe = EPGAddressProbe(
            fetchPrefix: { _, _ in
                try await Task.sleep(for: .seconds(60))
                return Data()
            },
            timeout: .milliseconds(50)
        )
        #expect(await probe.probe("https://guide.example/xmltv.php") == .unreachable)
    }

    @Test func invalidAddressIsInvalidInput() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, _ in Data() })
        #expect(await probe.probe("kein url") == .invalidInput)
        #expect(await probe.probe("ftp://guide.example/x.xml") == .invalidInput)
    }

    @Test func reachablePrefixIsReachable() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, limit in
            #expect(limit == EPGAddressProbe.byteLimit)
            return Data("<tv></tv>".utf8)
        })
        #expect(await probe.probe("https://guide.example/xmltv.php") == .reachable)
    }

    @Test func fetchErrorIsUnreachable() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, _ in throw URLError(.timedOut) })
        #expect(await probe.probe("https://guide.example/xmltv.php") == .unreachable)
    }

    @Test func emptyBodyIsUnreachable() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, _ in Data() })
        #expect(await probe.probe("https://guide.example/xmltv.php") == .unreachable)
    }

    /// Ein Abbruch ist KEIN Befund. Vorher lieferte `probe` dafür `.unreachable`
    /// und behauptete damit etwas über die Erreichbarkeit, das niemand geprüft hatte; sichtbar war
    /// das nur deshalb nicht, weil die Aufrufstelle es per `Task.isCancelled` verwarf. Jetzt sagt
    /// der Rückgabewert selbst die Wahrheit: `nil`.
    ///
    /// Der Test prüft beides zusammen — den neuen Rückgabewert UND den Vertrag, auf dem der
    /// zusätzliche Guard in `SourceEditView` beruht (nach einem Abbruch bleibt `Task.isCancelled`
    /// wahr). Ohne echtes Netz ist das der einzige Weg, den Abbruchpfad zu treffen.
    @Test func cancelledProbeYieldsNoVerdictAndKeepsIsCancelledTrue() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, _ in
            try await Task.sleep(for: .seconds(60))
            return Data()
        })
        let task = Task { () -> (EPGAddressProbeOutcome?, Bool) in
            let outcome = await probe.probe("https://guide.example/xmltv.php")
            return (outcome, Task.isCancelled)
        }
        // Kurze Verzögerung, damit `fetchPrefix` sicher schon im Schlaf hängt, bevor abgebrochen wird.
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let (outcome, wasCancelled) = await task.value

        #expect(outcome == nil)
        #expect(wasCancelled)
    }

    /// Gegenprobe zum Test darüber: Ein echter Netzfehler ist weiterhin ein BEFUND und darf nicht
    /// mit einem Abbruch verwechselt werden — sonst hätte der Umbau die Aussage nur verschoben.
    @Test func genuineNetworkFailureStillYieldsAVerdict() async {
        let probe = EPGAddressProbe(fetchPrefix: { _, _ in throw URLError(.cannotConnectToHost) })
        #expect(await probe.probe("https://guide.example/xmltv.php") == .unreachable)
    }

    /// Arbeitsliste PR 4, Punkt 10: der vorherige Test stringifizierte nur die vier wertfreien
    /// Fälle — das ist zur Übersetzungszeit garantiert und kann nie fehlschlagen. Dieser Test
    /// schickt stattdessen eine ECHTE, credential-behaftete Adresse durch `probe` und prüft, dass
    /// weder die Adresse noch die darin enthaltenen Zugangsdaten im Ergebnis auftauchen (ADR 0002).
    @Test func credentialBearingAddressNeverLeaksIntoOutcome() async throws {
        let credentialAddress = "https://guide.example/xmltv.php?username=demo&password=secret"
        let probe = EPGAddressProbe(fetchPrefix: { url, _ in
            #expect(url.absoluteString == credentialAddress)
            return Data("<tv></tv>".utf8)
        })

        let outcome = try #require(await probe.probe(credentialAddress))

        #expect(outcome == .reachable)
        // Bewusst der AUSGEPACKTE Wert: `"\(Optional(...))"` haette die Pruefung mit der
        // `Optional(...)`-Huelle verwaessert, statt den Befund selbst zu betrachten.
        let described = "\(outcome)"
        #expect(!described.contains("demo"))
        #expect(!described.contains("secret"))
        #expect(!described.contains("guide.example"))
    }
}
