import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 6c, Plan §24.6 F-08/F-09 und §24.15 A-8: Die Probe des Formulars wendet die Weiterleitungsregel der Quelle an
/// (`EPGRedirectPolicy`) und liest nie mehr als 64 KiB — über ein `URLProtocol`, ohne Netz.
@Suite struct EPGAddressProbeRedirectTests {
    private func probe() -> EPGAddressProbe {
        EPGAddressProbe.redirectRuleProbe {
            let configuration = EPGAddressProbe.sessionConfiguration()
            configuration.protocolClasses = [StubExternalProtocol.self]
            return configuration
        }
    }

    private func chain(hops: Int, end: StubExternalProtocol.Behavior = .body("<tv/>")) -> URL {
        var next = StubExternalProtocol.register(end)
        for _ in 0..<hops { next = StubExternalProtocol.register(.redirect(to: next)) }
        return next
    }

    // MARK: - F-08: Weiterleitungsregel

    @Test func theProbeFollowsTheRedirectRule() async {
        let target = StubExternalProtocol.register(.body("<tv/>"), scheme: "https")
        let serverChange = StubExternalProtocol.register(.redirect(to: target), scheme: "https")
        #expect(await probe().probe(serverChange.absoluteString) == .reachable, "sicherer Serverwechsel")

        let upgrade = StubExternalProtocol.register(.redirect(to: target), scheme: "http")
        #expect(await probe().probe(upgrade.absoluteString) == .reachable, "HTTP nach HTTPS")

        let plain = StubExternalProtocol.register(.body("<tv/>"), scheme: "http")
        let downgrade = StubExternalProtocol.register(.redirect(to: plain), scheme: "https")
        #expect(await probe().probe(downgrade.absoluteString) == .insecureRedirect, "HTTPS nach HTTP")
    }

    @Test func aForeignSchemeRedirectIsRefused() async throws {
        let ftp = try #require(URL(string: "ftp://epg.example.test/x.xml"))
        let start = StubExternalProtocol.register(.redirect(to: ftp), scheme: "https")
        #expect(await probe().probe(start.absoluteString) == .insecureRedirect)
        let file = try #require(URL(string: "file:///etc/hosts"))
        let viaFile = StubExternalProtocol.register(.redirect(to: file), scheme: "https")
        #expect(await probe().probe(viaFile.absoluteString) == .insecureRedirect)
    }

    @Test func theProbeAllowsFiveHopsAndRefusesTheSixth() async {
        #expect(await probe().probe(chain(hops: 5).absoluteString) == .reachable)
        #expect(await probe().probe(chain(hops: 6).absoluteString) == .insecureRedirect)
        #expect(await probe().probe(chain(hops: 12).absoluteString) == .insecureRedirect)
    }

    @Test func aRefusedRedirectNeverRevealsTheTargetOrTheAddress() async {
        let plain = StubExternalProtocol.register(.body("<tv/>"), scheme: "http")
        let start = StubExternalProtocol.register(.redirect(to: plain), scheme: "https")
        let outcome = await probe().probe(start.absoluteString)
        #expect(outcome == .insecureRedirect)
        #expect(!"\(String(describing: outcome))".contains("stub.test"))
    }

    // MARK: - F-09: 64 KiB

    @Test func theProbeNeverReadsBeyondItsLimit() async throws {
        let big = StubExternalProtocol.register(.chunks(count: 80, size: 4_096, announcesLength: false))
        let configuration = EPGAddressProbe.sessionConfiguration()
        configuration.protocolClasses = [StubExternalProtocol.self]
        let data = try await EPGAddressProbe.prefix(
            of: big, limit: EPGAddressProbe.byteLimit, configuration: configuration, delegate: nil
        )
        #expect(data.count == EPGAddressProbe.byteLimit, "320 KiB angeboten, genau 64 KiB gelesen")
        #expect(await probe().probe(big.absoluteString) == .reachable)
    }

    @Test func theProbeStopsTheTransportAtItsLimit() async throws {
        let trickle = StubExternalProtocol.register(.trickle(count: 200, size: 4_096, announcedLength: nil))
        #expect(await probe().probe(trickle.absoluteString) == .reachable)
        // Das Beenden des Transports kommt asynchron (`stopLoading`): gedeckelt abwarten.
        #expect(await coordinatorWaitUntil { StubExternalProtocol.trickleRecord(for: trickle)?.stoppedEarly == true },
                "die Sitzung bricht den Transport am Deckel ab")
        let record = try #require(StubExternalProtocol.trickleRecord(for: trickle))
        #expect(!record.finishedNormally)
        #expect(record.deliveredChunks < 200)
    }

    @Test func theRedirectProbeStillTimesOutWithAVerdict() async {
        let hang = StubExternalProtocol.register(.hang)
        let quick = EPGAddressProbe(
            fetchPrefix: { url, limit in
                let configuration = EPGAddressProbe.sessionConfiguration()
                configuration.protocolClasses = [StubExternalProtocol.self]
                return try await EPGAddressProbe.prefix(
                    of: url, limit: limit, configuration: configuration, delegate: EPGAddressProbe.RedirectRuleDelegate()
                )
            },
            timeout: .milliseconds(200)
        )
        #expect(await quick.probe(hang.absoluteString) == .unreachable)
    }
}
