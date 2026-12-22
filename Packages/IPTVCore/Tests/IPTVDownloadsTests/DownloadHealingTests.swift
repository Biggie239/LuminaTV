import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Synthese-Heilversuch von Ende zu Ende (B-676 PR B, B-719 PR 1, ADR 0004).
///
/// **Die Zusage seit B-719 PR 1:** Im teuren Netz (Mobilfunk-Sitzung, teure Netzlage) nimmt **jeder
/// Start** zuerst den Heilweg — Weiterleitung im App-Prozess vorauflösen, das IPv4-Literal
/// übersetzen, mit umgeschriebener Adresse starten. Bringt der Heilweg nichts, startet dieselbe
/// Zeile **im selben Zug direkt** statt zu warten; `healedURL` gibt niemals `nil` zurück. Erst wenn
/// auch dieser direkte Versuch stumm bleibt, greift die Erste-Byte-Frist und die Zeile wartet
/// sichtbar auf WLAN.
///
/// Die Gegenprobe steht in jedem Test mit drin: Im gesunden Fall (WLAN, oder ein Netz ohne
/// NAT64-Präfix) darf der Heilweg **gar nichts** tun — keine Vorauflösung, keine Anfrage, keine
/// Umschreibung (B-664).
///
/// **Umbenannt gegenüber der PR-B-Fassung dieser Datei** (B-719 PR 1): Die alte Erzählung „roher
/// Erstversuch → stumme Minute → Heilweg" ist mit dem Umbau sachlich falsch geworden — jeder Start
/// im teuren Netz versucht jetzt zuerst zu heilen. Betroffene Tests sind umbenannt und auf das neue
/// Verhalten gezogen; keiner ist ersatzlos entfallen.
@Suite struct DownloadHealingTests {

    private let redirectTarget = "http://203.0.113.7:15001/stream/1.mkv"
    private let synthesizedHost = "64:ff9b::cb00:7107"

    /// Legt eine mobilfunk-freigegebene Zeile im teuren Netz an — der gemeinsame Ausgangspunkt.
    /// Anders als vor B-719 PR 1 braucht es hier **keinen** Fristablauf mehr: Der erste Start selbst
    /// nimmt schon den Heilweg.
    private func startOnCellular(_ harness: DownloadHarness) async throws -> DownloadSnapshot {
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)
        return row
    }

    // MARK: - Der gesunde Fall kostet nichts (Test 7 aus dem Plan)

    @Test func aWiFiTransferNeverTouchesTheHealingPath() async throws {
        // Umbenannt aus `aHealthyTransferNeverTouchesTheHealingPath`: Im teuren Netz greift der
        // Heilweg jetzt planmäßig beim ersten Start — „gesund" heißt seit B-719 PR 1 nicht mehr
        // „Mobilfunk ohne vorherigen Fristablauf", sondern **außerhalb** des teuren Pfads. Der Guard
        // am Kopf von `healedURL` ist dabei unverändert.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.unrestricted)
        await waitUntil("Transfer läuft") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }

        // **Null Zusatzanfragen im gesunden Fall** — die Regel aus B-664.
        #expect(await harness.redirects.probedURLs.isEmpty)
        #expect(await harness.synthesizer.requestedLiterals.isEmpty)
        #expect(await harness.synthesizer.capabilityQueries == 0)
        let started = try #require(try await harness.snapshot(row.id))
        #expect(started.cellularSynthesized == false)
    }

    // MARK: - Der erste Start heilt sofort (Test 2 aus dem Plan)

    @Test func theFirstAttemptHealsWithoutAPriorDeadline() async throws {
        // **Der Kern von B-719 PR 1.** Kein Fristablauf mehr vor dem ersten Heilversuch — das
        // nagelt die entfallene stumme Minute fest. `deadlines.fire()` kommt in diesem Test bewusst
        // nicht vor.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift nur, wenn das Netz ein NAT64-Praefix anbietet.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)

        let row = try await startOnCellular(harness)

        await waitUntil("Der erste Start läuft bereits mit übersetzter Adresse") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.cellularSynthesized && snapshot.status == .downloading
        }
        let healed = try #require(try await harness.snapshot(row.id))
        #expect(healed.status == .downloading)
        #expect(healed.cellularStalled == false)
        // Übersetzt wurde genau das Ziel der Weiterleitung, nicht die Anbieteradresse.
        #expect(await harness.synthesizer.requestedLiterals == ["203.0.113.7"])
        // Genau EIN Systemauftrag — kein roher Versuch ist ihm vorausgegangen.
        #expect(await harness.transport.begunAttempts.count == 1)
    }

    @Test func thePreresolutionSendsTheClientIdentity() async throws {
        // **Ohne Kennung antwortet der Anbieter mit 401** (B-654, von außen gemessen). Eine
        // Vorauflösung ohne sie fragte etwas anderes als der Transfer danach und wäre wertlos.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift nur, wenn das Netz ein NAT64-Praefix anbietet.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)
        _ = try await startOnCellular(harness)

        await waitUntil("Die Vorauflösung hat gefragt") {
            await harness.redirects.sentHeaders.isEmpty == false
        }
        let headers = try #require(await harness.redirects.sentHeaders.first)
        let agent = try #require(headers["User-Agent"])
        #expect(agent.isEmpty == false)
        #expect(agent.contains("/"))
    }

    // MARK: - Scheitert der Heilweg, startet die Zeile direkt (Test 1 aus dem Plan, die Regression)

    @Test func aNetworkWithoutNAT64StartsDirectlyWithoutAnyProviderRequest() async throws {
        // **Test 1, die Regression, die dieser Umbau verhindert.** Ohne den harten
        // Immer-roh-Rückfall landete jede Zeile in einem Netz ohne NAT64 ohne einen einzigen
        // Versuch sichtbar in „Wartet auf WLAN". Die Fähigkeitsprüfung versperrt hier schon den
        // ersten Schritt: kein Anbieter sieht je eine Anfrage.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        await harness.synthesizer.setNAT64Capable(false)

        let row = try await startOnCellular(harness)

        await waitUntil("Der Start läuft direkt an") {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let running = try #require(try await harness.snapshot(row.id))
        #expect(running.cellularSynthesized == false)
        #expect(running.cellularStalled == false)
        #expect(await harness.redirects.probedURLs.isEmpty)
        #expect(await harness.synthesizer.requestedLiterals.isEmpty)
        #expect(await harness.synthesizer.capabilityQueries == 1)
    }

    // MARK: - Jeder Fehlerpfad endet zuerst direkt, dann — bleibt auch das stumm — im Warten

    @Test func aRefusingProviderFallsBackToRawThenWaitsIfThatStaysSilentToo() async throws {
        try await expectDirectFallbackThenVisibleWait(
            probe: DownloadRedirectProbe(statusCode: 401, location: nil), synthesis: nil
        )
    }

    @Test func aDirectAnswerWithoutRedirectFallsBackToRawThenWaitsIfThatStaysSilentToo() async throws {
        try await expectDirectFallbackThenVisibleWait(
            probe: DownloadRedirectProbe(statusCode: 200, location: nil), synthesis: nil
        )
    }

    @Test func aTargetThatIsNoLiteralFallsBackToRawThenWaitsIfThatStaysSilentToo() async throws {
        // Einen Namen übersetzt der DNS64-Resolver des Netzes selbst — hier gibt es nichts zu
        // heilen, und der Rückfall ist die wahre Auskunft.
        try await expectDirectFallbackThenVisibleWait(
            probe: DownloadRedirectProbe(
                statusCode: 302, location: "http://cdn.example.invalid:15001/f.mkv"
            ),
            synthesis: nil
        )
    }

    @Test func aNetworkThatDoesNotSynthesizeTheLiteralFallsBackToRaw() async throws {
        // Anders als Test 1: Die Fähigkeitsprüfung meldet hier ein NAT64-Präfix (Standardstellung
        // der Attrappe), aber die eigentliche Literal-Synthese liefert nichts — der seltene, aber
        // reale Fall eines Netzes, das `ipv4only.arpa` synthetisiert, das konkrete Ziel aber nicht.
        try await expectDirectFallbackThenVisibleWait(
            probe: DownloadRedirectProbe(statusCode: 302, location: redirectTarget),
            synthesis: nil
        )
    }

    @Test func anUnansweredPreresolutionFallsBackToRawThenWaitsIfThatStaysSilentToo() async throws {
        try await expectDirectFallbackThenVisibleWait(probe: nil, synthesis: nil)
    }

    /// Der gemeinsame Nachweis aller Fehlerpfade: Die Zeile startet **sofort direkt**, statt zu
    /// warten — und wartet erst sichtbar auf WLAN, wenn auch dieser direkte Versuch stumm bleibt.
    private func expectDirectFallbackThenVisibleWait(
        probe: DownloadRedirectProbe?, synthesis: String?,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift nur, wenn das Netz ein NAT64-Praefix anbietet.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers(probe.map { [$0] } ?? [])
        await harness.synthesizer.setResult(synthesis)

        let row = try await startOnCellular(harness)

        // **Die Regel des Plans:** kein sichtbares Warten hier — die Zeile hat noch keinen echten
        // Versuch hinter sich, also startet sie direkt.
        await waitUntil("Der direkte Rückfall läuft sofort an", sourceLocation: sourceLocation) {
            (try? await harness.snapshot(row.id))?.status == .downloading
        }
        let fallenBack = try #require(
            try await harness.snapshot(row.id), sourceLocation: sourceLocation
        )
        #expect(fallenBack.cellularSynthesized == false, sourceLocation: sourceLocation)
        #expect(fallenBack.cellularStalled == false, sourceLocation: sourceLocation)
        #expect(await harness.transport.begunAttempts.count == 1, sourceLocation: sourceLocation)

        // Erst wenn AUCH dieser direkte Versuch stumm bleibt, greift die Erste-Byte-Frist
        // (Test 4 aus dem Plan).
        await harness.deadlines.fire()

        await waitUntil("Zeile wartet sichtbar auf WLAN", sourceLocation: sourceLocation) {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .queued && snapshot.cellularStalled
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        #expect(waiting.currentAttemptID != nil, sourceLocation: sourceLocation)
        #expect(waiting.cellularSynthesized == false, sourceLocation: sourceLocation)
        // Genau ein Versuch, kein zweiter — der direkte Rückfall war bereits der einzige.
        #expect(await harness.transport.begunAttempts.count == 1, sourceLocation: sourceLocation)
        try await harness.expectNoStalledOccupiedRows(sourceLocation: sourceLocation)
    }

    // MARK: - Auch das laute Scheitern des Heilversuchs endet im Warten

    @Test func aFailingSynthesizedTransferWaitsForWiFiInsteadOfFailing() async throws {
        // **Der häufigste laute Fall**: Der umgeschriebene Auftrag läuft an und bricht
        // sofort ab, noch vor der Frist. Als „Fehlgeschlagen" wäre das die falsche Auskunft — im
        // WLAN läuft derselbe Download.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift nur, wenn das Netz ein NAT64-Praefix anbietet.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)
        let row = try await startOnCellular(harness)
        await waitUntil("Der Heilversuch läuft") {
            (try? await harness.snapshot(row.id))?.cellularSynthesized == true
        }
        let healed = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        harness.transport.emit(.transferFailed(attemptID: healed, reason: .transferFailed))

        await waitUntil("Zeile wartet sichtbar auf WLAN") {
            guard let snapshot = try? await harness.snapshot(row.id) else { return false }
            return snapshot.status == .queued && snapshot.cellularStalled
        }
        let waiting = try #require(try await harness.snapshot(row.id))
        #expect(waiting.failureReason == nil)
        // Die Marke stirbt mit ihrem Versuch — der nächste Anlauf im WLAN ist wieder roh.
        #expect(waiting.cellularSynthesized == false)
    }

    @Test func aContentProblemStillFailsVisibly() async throws {
        // Die Gegenprobe, ohne die der Test oben zu viel verspräche: Was der Anbieter inhaltlich
        // liefert, ändert sich im WLAN nicht. Eine Fehlerseite bleibt eine Fehlerseite — hier wäre
        // „Wartet auf WLAN" eine Hoffnung, die niemand einlöst.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift nur, wenn das Netz ein NAT64-Praefix anbietet.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)
        let row = try await startOnCellular(harness)
        await waitUntil("Der Heilversuch läuft") {
            (try? await harness.snapshot(row.id))?.cellularSynthesized == true
        }
        let healed = try #require(try await harness.snapshot(row.id)?.currentAttemptID)

        harness.transport.emit(.transferFailed(attemptID: healed, reason: .notMedia))

        await waitUntil("Zeile scheitert sichtbar") {
            (try? await harness.snapshot(row.id))?.status == .failed
        }
        #expect(try await harness.snapshot(row.id)?.failureReason == .notMedia)
    }

    // MARK: - Die Adressform übersteht den Kaltstart

    @Test func theAddressFormIsRecordedBeforeTheTaskExists() async throws {
        // **Das Absturzfenster**: Stirbt der Prozess zwischen Auftragserzeugung und
        // Startvermerk, adoptiert der Startabgleich den lebenden Auftrag — und seine Meldung trägt
        // keine Adressform. Sie muss also schon an der Zeile stehen, bevor der Auftrag entsteht.
        let harness = try DownloadHarness()
        let task = Task { await harness.coordinator.run() }
        defer { harness.transport.finish(); task.cancel() }

        // B-719 PR 1: Der Heilweg greift nur, wenn das Netz ein NAT64-Praefix anbietet.
        await harness.synthesizer.setNAT64Capable(true)
        await harness.redirects.setAnswers([
            DownloadRedirectProbe(statusCode: 302, location: redirectTarget)
        ])
        await harness.synthesizer.setResult(synthesizedHost)

        let gate = TestSignal()
        await harness.transport.setBeginGate(gate)

        // Seit B-719 PR 1 heilt schon der ERSTE Start — kein roher Vorlauf mehr nötig, um an das
        // Fenster um die Auftragserzeugung heranzukommen.
        let row = try await harness.enqueue(allowsCellular: true)
        await harness.coordinator.networkClassChanged(.expensive)

        await waitUntil("Der synthetisierte Auftrag wird gerade erzeugt") {
            await harness.transport.begunAttempts.count == 1
        }
        // Der Vermerk ist noch nicht geschrieben — die Zeile trägt die Adressform trotzdem schon.
        let duringBegin = try #require(try await harness.snapshot(row.id))
        #expect(duringBegin.status == .preparing)
        #expect(duringBegin.cellularSynthesized)
        await gate.open()
    }
}
