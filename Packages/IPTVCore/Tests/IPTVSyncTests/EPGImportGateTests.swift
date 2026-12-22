import Foundation
import SwiftData
import Testing
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 4, Plan §5.2 „Rückweg" und §13: Mit geschlossenem Freigabeschalter gehen voller Import und
/// stille Erneuerung genau den Weg von `release/2.0` vor B-905 — auch wenn Änderungszeilen (Übernahme,
/// „Anbieter ausdrücklich aus") vorliegen. Räumen und Apple-TV-Nachzug laufen dann nicht. Mit offenem
/// Schalter gilt die Tabelle aus §4.4 (dieselben Zeilen wie `theFullImportWritesOnlyWhatTheTableAllows`).
extension EPGImportTableTests {
    /// Jede Tabellenzeile, einmal bei offenem und einmal bei geschlossenem Schalter.
    struct GateCase: Sendable, CustomTestStringConvertible {
        let row: Row
        let gateIsOpen: Bool
        var testDescription: String { "\(row.rawValue), Schalter \(gateIsOpen ? "offen" : "zu")" }

        /// Geschlossen ist der Weg immer der Altweg — das Altfeld wird gelesen wie heute.
        var expected: EPGStorePolicy.ImportWrite { gateIsOpen ? row.expected : .legacyPath }
    }

    static let gateCases: [GateCase] = Row.allCases.flatMap { row in
        [true, false].map { GateCase(row: row, gateIsOpen: $0) }
    }

    @Test(arguments: gateCases)
    func theFullImportFollowsTheTableOnlyWhileTheGateIsOpen(_ item: GateCase) async throws {
        let fx = try await prepare(item.row, withList: true)
        fx.cache.setSourcesGateForTesting(item.gateIsOpen)
        let before = try await state(fx)
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        let summary = try await importer.import(fx.playlist)

        let after = try await state(fx)
        #expect(summary.partialFailures.isEmpty)
        switch item.expected {
        case .legacyPath:
            #expect(requests.count(host: Self.customHost) == 1, "Altweg: das Altfeld wird gelesen")
            #expect(requests.count(host: Self.headerHost) == 0)
            #expect(after.titles == ["Eigen"])
            #expect(after.origin == "custom")
            #expect(after.marker != before.marker)
        case .providerFeeds:
            #expect(requests.count(host: Self.customHost) == 0)
            #expect(requests.count(host: Self.headerHost) == 1)
            #expect(after.titles == ["Anbieter"])
        case .nothing:
            #expect(requests.count(host: Self.customHost) == 0)
            #expect(requests.count(host: Self.headerHost) == 0)
            #expect(after == before)
        }
    }

    @Test(arguments: gateCases)
    func theSilentRefreshFollowsTheTableOnlyWhileTheGateIsOpen(_ item: GateCase) async throws {
        let derivable = "https://provider.example/get.php?username=u&password=p&type=m3u"
        let fx = try await prepare(item.row, withList: true, playlistURL: derivable)
        fx.cache.setSourcesGateForTesting(item.gateIsOpen)
        let before = try await state(fx)
        let requests = Requests()
        let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)

        let outcome = try await importer.refreshProgrammes(fx.playlist)

        let after = try await state(fx)
        switch item.expected {
        case .legacyPath:
            #expect(outcome == .refreshed(programmeCount: 1))
            #expect(requests.count(host: Self.customHost) == 1, "Altweg: das Altfeld wird gelesen")
            #expect(after.titles == ["Eigen"])
        case .providerFeeds:
            #expect(outcome == .refreshed(programmeCount: 1))
            #expect(requests.count(host: Self.customHost) == 0)
            #expect(after.titles == ["Abgeleitet"])
        case .nothing:
            #expect(outcome == .nothingToWrite, "PR 5b (E-7): die Tabelle sagt „nichts“, kein Fehler")
            #expect(requests.all.isEmpty)
            #expect(after == before)
        }
    }

    /// Gegenprobe: Ohne Zeilen ist der Schalter für den Import unerheblich — beide Stellungen schreiben
    /// dasselbe auf demselben Weg, wie heute.
    @Test func withoutRowsBothGatePositionsImportTheSame() async throws {
        var results: [[String]] = []
        for gateIsOpen in [true, false] {
            let fx = try await prepare(.defaultNotAdopted, withList: true)
            fx.cache.setSourcesGateForTesting(gateIsOpen)
            let requests = Requests()
            let importer = SourceImporter(transport: transport(requests), store: fx.credentials, cache: fx.cache)
            let summary = try await importer.import(fx.playlist)
            #expect(summary.partialFailures.isEmpty)
            #expect(try await fx.rows().isEmpty)
            let after = try await state(fx)
            results.append(after.titles + [after.origin ?? "-"] + requests.all.map(\.absoluteString).sorted())
        }
        #expect(results[0] == results[1])
    }

    /// Geschlossen räumt keine Regel, auch wenn R1 oder R2 bei offenem Schalter fällig wären. R1 braucht
    /// Daten mit Herkunft `custom`; R2 Anbieterdaten (mit `custom` wäre P Stellvertreter der Quelle).
    @Test(arguments: [
        (EPGAdoptionAction.delete, M3UEPGAddressResolution.Origin.custom),
        (.setProviderEnabled(false), .playlistHeader)
    ])
    func aClosedGateNeverClears(_ action: EPGAdoptionAction, _ origin: M3UEPGAddressResolution.Origin) async throws {
        let fx = try await AdoptionFixture.withStore(origin: origin)
        try await fx.adoption.adopt(playlist: fx.playlist, action: action)
        #expect(EPGStorePolicy.clearRule(try fx.facts()) != nil, "Ausgangslage: bei offenem Schalter fällig")
        fx.cache.setSourcesGateForTesting(false)

        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        let rule = try #require(EPGStorePolicy.clearRule(try fx.facts()))
        let order = try await fx.cache.beginProgrammeAttempt(
            storeID: fx.playlist.id, purpose: .clear(rule), at: epgT0, orderGuard: fx.cache.orderCheck
        )
        #expect(order == nil, "auch ein unmittelbar angemeldeter Räumauftrag wird nicht zugelassen")
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1, "der Bestand bleibt")

        fx.cache.setSourcesGateForTesting(true)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .cleared(rule))
    }

    /// Ein Import-Auftrag, der bei geschlossenem Schalter angemeldet wurde, bleibt bis zum Marker auf dem
    /// Altweg zugelassen — eine „Anbieter aus"-Zeile aus iCloud während des Downloads stoppt ihn nicht.
    @Test func aClosedGateImportIsNotStoppedByARowArrivingDuringTheDownload() async throws {
        let fx = try await prepare(.defaultNotAdopted, withList: true)
        fx.cache.setSourcesGateForTesting(false)
        let adoption = fx.adoption
        let playlist = fx.playlist
        let importer = SourceImporter(
            transport: HTTPTransport { url in
                if url.host == Self.customHost {
                    try await adoption.adopt(playlist: playlist, action: .setProviderEnabled(false))
                }
                return Data((url.host == Self.customHost ? Self.xmltv("Eigen") : Self.m3u).utf8)
            },
            store: fx.credentials, cache: fx.cache
        )

        let summary = try await importer.import(fx.playlist)

        #expect(summary.partialFailures.isEmpty)
        #expect(try await state(fx).titles == ["Eigen"])
        #expect(try await fx.rows().isEmpty == false, "die Zeile ist da, der Rückweg liest sie nur nicht")
    }
}
