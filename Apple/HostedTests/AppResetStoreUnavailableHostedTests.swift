import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-886: Karte „Die App-Daten lassen sich nicht öffnen" — reine Ableitungen ohne App-Start.
@Suite struct AppResetStoreUnavailableHostedTests {
    private struct Unlesbar: Error {}

    private static let lokal = AppResetPersistedState(
        isRunning: true, lastCompletedStep: .disableCloudSync, scope: .ownLocal
    )
    private static let cloud = AppResetPersistedState(
        isRunning: true, lastCompletedStep: .deleteSynced, scope: .own(broadcastWipesDeviceState: false)
    )
    private static let fern = AppResetPersistedState(
        isRunning: true, lastCompletedStep: .deleteSynced, scope: .remoteFull(number: 3)
    )

    private func offer(
        _ marker: AppResetStoreUnavailable.Marker, failedRetries: Int = 1, containerWasLive: Bool = false
    ) -> AppResetStoreUnavailableOffer {
        AppResetStoreUnavailableOffer(
            AppResetStoreUnavailable(
                marker: marker, failedRetries: failedRetries, containerWasLive: containerWasLive
            )
        )
    }

    // MARK: Lage aus dem Zettel

    @Test func einLaufenderZettelIstEinUnterbrochenerReset() {
        #expect(AppResetStoreUnavailable.marker { Self.lokal } == .running(Self.lokal))
    }

    @Test func einStillerZettelHeisstDerResetHatNichtBegonnen() {
        #expect(AppResetStoreUnavailable.marker { .idle } == .idle)
    }

    @Test func einLesefehlerIstEinUnlesbarerZettel() {
        #expect(AppResetStoreUnavailable.marker { throw Unlesbar() } == .unreadable)
    }

    // MARK: Knöpfe

    /// Erst nach einem gescheiterten Wiederholen — ein vorübergehender Ladefehler soll nicht
    /// gleich zum Löschen einladen.
    @Test func dasNotloeschenErscheintErstNachEinemGescheitertenWiederholen() {
        #expect(!offer(.running(Self.lokal), failedRetries: 0).offersEmergencyWipe)
        #expect(offer(.running(Self.lokal), failedRetries: 1).offersEmergencyWipe)
        #expect(!offer(.unreadable, failedRetries: 0).offersEmergencyWipe)
        #expect(offer(.unreadable, failedRetries: 1).offersEmergencyWipe)
    }

    /// Lebte im Prozess schon ein Container, hielte er die Store-Dateien offen.
    @Test func unterEinemLebendenContainerWirdNieGeloescht() {
        #expect(!offer(.running(Self.lokal), failedRetries: 3, containerWasLive: true).offersEmergencyWipe)
    }

    /// Kein laufender Zettel: Es wurde nichts gelöscht — zurück in die App statt Notlöschen.
    @Test func ohneLaufendenZettelGibtEsAbbrechenAberKeinNotloeschen() {
        let angebot = offer(.idle, failedRetries: 5)
        #expect(angebot.allowsCancel)
        #expect(!angebot.offersEmergencyWipe)
        #expect(angebot.policy == nil)
        #expect(!offer(.running(Self.lokal)).allowsCancel)
        #expect(!offer(.unreadable).allowsCancel)
    }

    @Test func einFernlaufStelltDenErklaerendenVorsatzVoran() {
        #expect(offer(.running(Self.fern)).isRemoteRun)
        #expect(!offer(.running(Self.lokal)).isRemoteRun)
    }

    // MARK: Policy und Folgen (Nutzerentscheide F1/F2)

    @Test func beiBekanntemScopeBleibtDerAbgleichAus() {
        for state in [Self.lokal, Self.cloud, Self.fern] {
            #expect(offer(.running(state)).policy?.keepsCloudSyncDisabled == true)
        }
        #expect(offer(.running(Self.lokal)).consequence == .syncStaysOff(cloudDeletionWanted: false))
        #expect(offer(.running(Self.cloud)).consequence == .syncStaysOff(cloudDeletionWanted: true))
        #expect(offer(.running(Self.fern)).consequence == .syncStaysOff(cloudDeletionWanted: false))
    }

    /// Die PIN folgt dem Plan des unterbrochenen Laufs: eigene Läufe löschen sie, Fernläufe nicht.
    @Test func diePinFolgtDemPlanDesUnterbrochenenLaufs() {
        #expect(offer(.running(Self.lokal)).policy?.deletesParentalControl == true)
        #expect(offer(.running(Self.cloud)).policy?.deletesParentalControl == true)
        #expect(offer(.running(Self.fern)).policy?.deletesParentalControl == false)
    }

    @Test func einUnlesbarerZettelFuehrtInDenWerkszustand() {
        let angebot = offer(.unreadable)
        #expect(angebot.policy == .unreadableMarker)
        #expect(angebot.consequence == .factoryState)
    }

    /// Ein schon begonnenes Notlöschen behält seine gespeicherte Policy — auch wenn der Zettel
    /// (überschrieben aus einem unlesbaren) keinen Scope mehr trägt.
    @Test func eineGespeichertePolicyGewinnt() {
        let ueberschrieben = AppResetPersistedState(
            isRunning: true, lastCompletedStep: nil, emergencyWipe: .unreadableMarker
        )
        let angebot = offer(.running(ueberschrieben))
        #expect(angebot.policy == .unreadableMarker)
        #expect(angebot.consequence == .factoryState)
    }

    // MARK: Warntext

    @MainActor
    @Test func derWarntextNenntIcloudUndPinPassendZurLage() {
        #expect(AppResetEmergencyText.warning(for: offer(.running(Self.lokal))) == [
            AppResetEmergencyText.warningBase, AppResetEmergencyText.syncStaysOff,
            AppResetEmergencyText.pinDeleted
        ])
        #expect(AppResetEmergencyText.warning(for: offer(.running(Self.cloud))) == [
            AppResetEmergencyText.warningBase, AppResetEmergencyText.syncStaysOff,
            AppResetEmergencyText.cloudDeletionIncomplete, AppResetEmergencyText.pinDeleted
        ])
        #expect(AppResetEmergencyText.warning(for: offer(.running(Self.fern))) == [
            AppResetEmergencyText.warningBase, AppResetEmergencyText.syncStaysOff,
            AppResetEmergencyText.pinKept
        ])
        #expect(AppResetEmergencyText.warning(for: offer(.unreadable)) == [
            AppResetEmergencyText.warningBase, AppResetEmergencyText.factoryState,
            AppResetEmergencyText.pinDeleted
        ])
    }

    /// Alle neuen Schlüssel stehen in beiden Sprachen im Katalog — der Extraktor findet
    /// `LocalizedStringKey`-Werte nicht, deshalb von Hand gepflegt.
    @Test(arguments: [
        "Die App-Daten lassen sich nicht öffnen",
        "Trotzdem alles löschen",
        "Trotzdem alles löschen?",
        "Alles löschen",
        "Gerätedaten werden gelöscht…",
        "Eine eingerichtete Jugendschutz-PIN bleibt bestehen.",
        "Eine eingerichtete Jugendschutz-PIN samt Sperrliste wird ebenfalls gelöscht."
    ])
    func alleSchluesselSindInDeutschUndEnglischUebersetzt(schluessel: String) throws {
        for sprache in ["en", "de"] {
            let pfad = try #require(Bundle.main.path(forResource: sprache, ofType: "lproj"))
            let bundle = try #require(Bundle(path: pfad))
            let wert = bundle.localizedString(forKey: schluessel, value: "∅", table: nil)
            #expect(wert != "∅", "\(sprache) fehlt: \(schluessel)")
            if sprache == "en" { #expect(wert != schluessel, "en nicht übersetzt: \(schluessel)") }
        }
    }

    // MARK: UI-Test-Fixture

    @Test func dasFixtureLiestNurGueltigeStartargumente() {
        #expect(UITestInterruptedResetFixture.requestedMode(in: ["-UITestInterruptedReset", "local"]) == .local)
        #expect(UITestInterruptedResetFixture.requestedMode(in: ["-UITestInterruptedReset", "flagged"]) == .flagged)
        #expect(UITestInterruptedResetFixture.requestedMode(in: ["-UITestInterruptedReset", "irgendwas"]) == nil)
        #expect(UITestInterruptedResetFixture.requestedMode(in: ["-UITestInterruptedReset"]) == nil)
        #expect(UITestInterruptedResetFixture.requestedMode(in: []) == nil)
    }

    @Test func dasFixtureLegtLaufendeZettelAn() {
        #expect(UITestInterruptedResetFixture.state(for: .local).isRunning)
        #expect(UITestInterruptedResetFixture.state(for: .local).emergencyWipe == nil)
        #expect(UITestInterruptedResetFixture.state(for: .cloud).scope == .own(broadcastWipesDeviceState: false))
        #expect(UITestInterruptedResetFixture.state(for: .flagged).emergencyWipe != nil)
    }
}
