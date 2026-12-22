import Foundation
import SwiftData
import Testing
import IPTVEPG
import IPTVModels
import IPTVProviders
@testable import IPTVSync

/// B-905 PR 4, Plan §4.4: die Räumregeln R1 und R2 als wiederholbare reine Funktion
/// (`EPGStorePolicy.pendingClear`) und ihre Ausführung (`clearOwnStoreIfDue`) — nie `removeAll`, nie der
/// Altpool, die Stellvertreter-Ausnahme, eine Herkunft, die den nächsten Durchlauf nicht erneut räumen
/// lässt. Dazu die Fehlerklasse C: C3 bis C7, C10, C11, C14, C18 bis C21, C24 und C25.
@Suite struct EPGStoreClearingTests {
    typealias Origin = M3UEPGAddressResolution.Origin

    // MARK: - Die reine Funktion

    @Test func theRulesApplyOnlyWhileThereIsSomethingToClear() {
        let providers: [EPGStorePolicy.ProviderSwitch] = [.unset, .explicitOn, .explicitOff]
        let adoptions: [EPGStorePolicy.Adoption] = [
            .notAdopted, .deleted, .disabled, .enabled(effective: true, hasOwnMarker: false),
            .enabled(effective: true, hasOwnMarker: true), .enabled(effective: false, hasOwnMarker: false)
        ]
        for provider in providers {
            for adoption in adoptions {
                for hasMarker in [true, false] {
                    for isCustom in [true, false] {
                        let facts = EPGStorePolicy.Facts(
                            provider: provider, adoption: adoption, ownStoreHasMarker: hasMarker, ownDataIsCustom: isCustom
                        )
                        #expect(EPGStorePolicy.pendingClear(facts, ownStoreHoldsProgrammes: false) == nil)
                        #expect(EPGStorePolicy.pendingClear(facts, ownStoreHoldsProgrammes: true) == EPGStorePolicy.clearRule(facts))
                    }
                }
            }
        }
    }

    // MARK: - R2

    @Test func r2ClearsTheProgrammeOverTheEmptyPathAndTouchesNothingElse() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        let markerBefore = try fx.meta(fx.playlist.id)?.activeProgrammeGeneration

        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .cleared(.r2))

        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 0)
        #expect(try fx.rowCount(sourceID: nil) == 1, "C14: Der Altpool bleibt")
        #expect(try fx.channelCount() == 1, "nie removeAll: der Katalog der Playlist bleibt")
        let meta = try #require(try fx.meta(fx.playlist.id))
        #expect(meta.activeProgrammeGeneration != nil && meta.activeProgrammeGeneration != markerBefore, "ein Umschwenk")
        #expect(meta.epgOriginRaw == nil, "die Herkunft geht mit den Daten")
        #expect(meta.programmeChannelListGeneration == meta.activeProgrammeGeneration, "leere Liste mit Marke")
        #expect(meta.lastProgrammeRefreshAt == nil, "ein leerer Bestand ist nicht erneuert")
    }

    @Test func aRepeatedPassDoesNotClearAgain() async throws {
        let fx = try await AdoptionFixture.withStore(origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .cleared(.r1))
        let markerAfterFirst = try fx.meta(fx.playlist.id)?.activeProgrammeGeneration

        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)

        #expect(try fx.meta(fx.playlist.id)?.activeProgrammeGeneration == markerAfterFirst, "kein neuer Umschwenk")
        #expect(try fx.facts().ownDataIsCustom == false, "R1 trifft nicht mehr zu")
        #expect(try fx.rowCount(sourceID: nil) == 1)
    }

    @Test func aClearedStoreIsDueForTheNextProviderRefreshAtOnce() async throws {
        let fx = try await AdoptionFixture.withStore(origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .delete)
        _ = try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id)

        let state = try await fx.cache.programmeRefreshState(sourceID: fx.playlist.id)

        #expect(state.lastRefreshAt == nil)
        #expect(EPGRefreshPolicy.isDue(lastRefreshAt: state.lastRefreshAt, lastAttemptAt: nil, now: epgT0))
    }

    @Test func nothingIsClearedWithoutChangeRowsOrForAnUnknownPlaylist() async throws {
        let fx = try await AdoptionFixture.withStore(origin: .custom)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1, "ohne Änderungszeilen bleibt alles wie heute")

        try fx.removePlaylist()
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: UUID()) == .notDue)
    }

    // MARK: - C3 bis C7: die Übernahme

    @Test func c3AnAdoptionDoesNotHideAStoreWithoutAMarker() async throws {
        let fx = try AdoptionFixture()
        try fx.insertLegacyRow("gl", "Generationslos", sourceID: fx.playlist.id)
        try fx.insertLegacyRow("alt", "Altpool", sourceID: nil)
        #expect(try await fx.readNow("gl") == "Generationslos")

        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        #expect(try EPGStorePolicy.reads(fx.facts()))
        #expect(try await fx.readNow("gl") == "Generationslos", "weiter über den heutigen Pfad")
        #expect(try await fx.readNow("alt") == "Altpool", "auch der Altpool")
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
    }

    @Test func c4AnAdoptionDoesNotClearBeforeTheFirstSuccessfulReplacement() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
        let markerBefore = try fx.meta(fx.playlist.id)?.activeProgrammeGeneration

        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)

        #expect(try await fx.readNow("das.de") == "Programm")
        #expect(try fx.meta(fx.playlist.id)?.activeProgrammeGeneration == markerBefore)
        // Erst der gelungene Ersatzabruf macht den Ersatz sichtbar — dann gilt R2.
        #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .cleared(.r2))
        #expect(try fx.rowCount(sourceID: nil) == 1, "C14")
    }

    @Test func c5AFailedFirstFetchLeavesTheOldStoreReadable() async throws {
        let fx = try await AdoptionFixture.withStore()
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))

        #expect(try await fx.refreshSource(fail: true) == .failed(.download))

        #expect(try fx.meta(fx.entryID)?.activeProgrammeGeneration == nil, "kein Marker, also kein sichtbarer Ersatz")
        #expect(try fx.facts().adoption == .enabled(effective: true, hasOwnMarker: false))
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try await fx.readNow("das.de") == "Programm")
    }

    @Test func c6SwitchingTheSourceOffHidesButNeverClears() async throws {
        let fx = try await AdoptionFixture.withStore()

        try await fx.adoption.adopt(playlist: fx.playlist, action: .setEnabled(false))

        #expect(try EPGStorePolicy.reads(fx.facts()) == false, "ausgeblendet, ausdrücklich")
        #expect(try await fx.readNow("das.de") == nil)
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1, "räumen nein")
    }

    @Test func c7DeletingClearsOnlyDataFromACustomAddress() async throws {
        let custom = try await AdoptionFixture.withStore(origin: .custom)
        try await custom.adoption.adopt(playlist: custom.playlist, action: .delete)
        #expect(try await custom.cache.clearOwnStoreIfDue(playlist: custom.playlist.id) == .cleared(.r1))
        #expect(try custom.rowCount(sourceID: custom.playlist.id) == 0)
        #expect(try custom.rowCount(sourceID: nil) == 1, "C14: auch R1 lässt den Altpool stehen")
        #expect(try custom.channelCount() == 1)

        let provider = try await AdoptionFixture.withStore(origin: .playlistHeader)
        try await provider.adoption.adopt(playlist: provider.playlist, action: .delete)
        #expect(try await provider.cache.clearOwnStoreIfDue(playlist: provider.playlist.id) == .notDue)
        #expect(try await provider.readNow("das.de") == "Programm", "Anbieterdaten bleiben lesbar")
    }

    // MARK: - C10: die Stellvertreter-Ausnahme

    @Test func c10TheProxyOfAnotherPlaylistIsNeverCleared() async throws {
        let fx = try await AdoptionFixture.withStore(origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .rename("Übernommen"))
        try await fx.device.repository.setProviderEnabled(playlist: fx.playlist.id, enabled: false)
        let facts = try fx.facts()
        #expect(EPGStorePolicy.providerIsEffectivelyOn(facts) == false)
        #expect(EPGStorePolicy.servesAsProxy(facts), "E ist wirksam, ohne Marker, und der Bestand ist custom")

        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue)
        #expect(try fx.rowCount(sourceID: fx.playlist.id) == 1)

        // Hat E ihren eigenen Bestand, braucht niemand mehr den Stellvertreter.
        #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .cleared(.r2))
    }

    // MARK: - C11: der Anbieter wird wieder eingeschaltet

    @Test func c11ASwitchedBackOnProviderReplacesOldDataOnlyWithASuccessfulImport() async throws {
        let fx = try await AdoptionFixture.withStore(origin: .custom)
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(false))
        try await fx.adoption.adopt(playlist: fx.playlist, action: .setProviderEnabled(true))
        // „Erst Quelle laden" (Nutzerentscheid): P trägt `custom` und ist Stellvertreter von E, deren
        // Adresse hier liegt — erst nach dem Laden von E darf ein Anbieter-Import ersetzen. Das Warten
        // selbst prüft `EPGProxyHoldTests`.
        #expect(try await fx.refreshSource() == .updated(count: 2, truncated: false))
        let marker = try fx.meta(fx.playlist.id)?.activeProgrammeGeneration

        #expect(try await fx.cache.clearOwnStoreIfDue(playlist: fx.playlist.id) == .notDue, "Einschalten räumt nicht")
        #expect(try await fx.readNow("das.de") == "Programm")

        // Ein gescheiterter Anbieter-Import ändert nichts.
        let failing = SourceImporter(
            transport: HTTPTransportForTests.failing(except: AdoptionFixture.playlistURL, playlist: Self.m3u),
            store: fx.credentials, cache: fx.cache
        )
        let failed = try await failing.import(fx.playlist)
        #expect(failed.partialFailures == [.epg])
        #expect(try fx.meta(fx.playlist.id)?.activeProgrammeGeneration == marker)
        #expect(try await fx.readNow("das.de") == "Programm")

        // Erst der gelungene ersetzt.
        let working = SourceImporter(
            transport: HTTPTransportForTests.working(playlist: Self.m3u, guide: Self.guide("Neu")),
            store: fx.credentials, cache: fx.cache
        )
        let succeeded = try await working.import(fx.playlist)
        #expect(succeeded.partialFailures.isEmpty)
        #expect(try await fx.readNow("das.de") == "Neu")
    }

    static let m3u = """
    #EXTM3U url-tvg="https://guide.example/header.xml"
    #EXTINF:-1 tvg-id="das.de",Das Erste
    http://host/stream/1.ts
    """

    static func guide(_ title: String) -> String {
        let start = EPGExternalFixtures.xmltvDate(EPGReadOrderFixture.at(-10))
        let stop = EPGExternalFixtures.xmltvDate(EPGReadOrderFixture.at(50))
        return "<tv><programme start=\"\(start)\" stop=\"\(stop)\" channel=\"das.de\"><title>\(title)</title></programme></tv>"
    }
}

/// Transporte für die Import-Tests dieser Datei.
enum HTTPTransportForTests {
    /// Alles außer der Playlist scheitert.
    static func failing(except playlistURL: String, playlist: String) -> HTTPTransport {
        HTTPTransport { url in
            if url.absoluteString == playlistURL { return Data(playlist.utf8) }
            throw TransportFailure()
        }
    }

    static func working(playlist: String, guide: String) -> HTTPTransport {
        HTTPTransport { url in Data((url.host == "guide.example" ? guide : playlist).utf8) }
    }
}
