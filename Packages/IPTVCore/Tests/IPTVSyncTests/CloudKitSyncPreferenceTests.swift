import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

@Suite struct CloudKitSyncPreferenceTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "CloudKitSyncPreferenceTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    /// Werkszustand ist „an“, und zwar ohne dass irgendwo ein Wert stehen muss. Diese Regel
    /// trägt zwei Fälle auf einmal: die Neuinstallation und die vom Reset gelöschte Domain.
    @Test func syncIsEnabledWhenNothingWasEverStored() throws {
        let preference = CloudKitSyncPreference(defaults: try makeDefaults())

        #expect(preference.isSyncEnabled)
        #expect(preference.activeSyncEnabled())
    }

    @Test func turningSyncOffIsStoredAndReadBack() throws {
        let defaults = try makeDefaults()
        let preference = CloudKitSyncPreference(defaults: defaults)

        preference.setSyncEnabled(false)

        #expect(!preference.isSyncEnabled)
        #expect(defaults.bool(forKey: CloudKitSyncPreference.syncDisabledKey))
    }

    /// Ein neuer Prozess auf demselben Bestand startet ausgeschaltet — sonst wäre der
    /// Schalter nach dem Neustart wirkungslos, also das Gegenteil seiner Zusage.
    @Test func aFreshProcessAdoptsTheStoredChoice() throws {
        let defaults = try makeDefaults()
        CloudKitSyncPreference(defaults: defaults).setSyncEnabled(false)

        let neuerProzess = CloudKitSyncPreference(defaults: defaults)

        #expect(!neuerProzess.activeSyncEnabled())
        #expect(!neuerProzess.isSyncEnabled)
    }

    /// Der Kern des Entwurfs: Nach dem ersten Zugriff steht der Modus fest. Ohne diese
    /// Zusage bekäme ein späterer Container-Aufbau im selben Prozess eine andere
    /// `cloudKitDatabase` auf derselben Store-Datei.
    @Test func theActiveModeIsFrozenAtItsFirstRead() throws {
        let preference = CloudKitSyncPreference(defaults: try makeDefaults())
        #expect(preference.activeSyncEnabled())

        preference.setSyncEnabled(false)

        #expect(!preference.isSyncEnabled)
        #expect(preference.activeSyncEnabled())
    }

    /// Die Anzeige „wirkt beim nächsten Start“ lebt vom Unterschied zwischen gewünscht und
    /// wirksam — und verschwindet wieder, wenn der Nutzer es sich anders überlegt. Ein
    /// Hinweis, der nach dem Zurückschalten stehen bliebe, verspräche eine Umstellung, die
    /// gar nicht kommt.
    @Test func theDesiredValueDivergesAndConvergesAgainWhileTheModeStaysPut() throws {
        let preference = CloudKitSyncPreference(defaults: try makeDefaults())
        #expect(preference.activeSyncEnabled())

        preference.setSyncEnabled(false)
        #expect(preference.isSyncEnabled != preference.activeSyncEnabled())

        preference.setSyncEnabled(true)
        #expect(preference.isSyncEnabled == preference.activeSyncEnabled())
    }

    /// Der Schlüssel liegt in der Domain, die der Reset in Schritt 6 löscht. Ein Schreiben
    /// unter engagierter Sperre wäre der Nachzügler, den das Nachfegen nicht mehr kennt.
    @Test func writingIsRefusedWhileAResetHoldsTheGate() throws {
        let defaults = try makeDefaults()
        let gate = ActivityQuiesce()
        gate.engage()

        ActivityQuiesce.$current.withValue(gate) {
            CloudKitSyncPreference(defaults: defaults).setSyncEnabled(false)
        }

        #expect(defaults.object(forKey: CloudKitSyncPreference.syncDisabledKey) == nil)
    }

    @Test func localResetCanPersistAndActivateTheDisabledModeWhileTheGateIsClosed() throws {
        let defaults = try makeDefaults()
        let preference = CloudKitSyncPreference(defaults: defaults)
        #expect(preference.activeSyncEnabled())
        let gate = ActivityQuiesce()
        gate.engage()

        ActivityQuiesce.$current.withValue(gate) {
            preference.disableForLocalReset()
        }

        #expect(!preference.isSyncEnabled)
        #expect(!preference.activeSyncEnabled())
    }

    /// B-886: Werkszustand nach dem Notlöschen — diese Sitzung lokal, der gewünschte Zustand
    /// (Schlüssel fehlt = an) bleibt unberührt, damit der nächste Start wieder abgleicht.
    @Test func sessionLocalModeLeavesTheStoredWishUntouched() throws {
        let defaults = try makeDefaults()
        let preference = CloudKitSyncPreference(defaults: defaults)
        #expect(preference.activeSyncEnabled())

        preference.useLocalModeForThisSession()

        #expect(!preference.activeSyncEnabled())
        #expect(preference.isSyncEnabled)
        #expect(defaults.object(forKey: CloudKitSyncPreference.syncDisabledKey) == nil)
        #expect(CloudKitSyncPreference(defaults: defaults).activeSyncEnabled())
    }

    @Test func localDefaultsResetKeepsOnlyTheCloudSyncBarrier() throws {
        let domain = "CloudKitSyncPreferenceTests.local-reset.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: domain) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.set("dark", forKey: "appearanceMode")
        let reset = PersistentDomainReset(defaults: defaults, domainName: domain)

        reset.removePersistentDomainKeepingSyncDisabled()

        #expect(defaults.bool(forKey: CloudKitSyncPreference.syncDisabledKey))
        #expect(defaults.object(forKey: "appearanceMode") == nil)
        #expect(reset.remainingLocalResetCount() == 0)
    }

    /// Geprüft wird die Konfiguration, nicht ein fertiger Container: Der fertige Container
    /// schriebe auf den Produktionspfad des Testprozesses, und der `.private`-Zweig verlangt
    /// ohnehin die iCloud-Entitlements (siehe `makeInMemoryContainer`-Doku).
    @Test func theSyncedConfigurationCarriesTheMirrorOnlyWhenEnabled() {
        let an = ModelContainerFactory.makeSyncedConfiguration(syncEnabled: true)
        let aus = ModelContainerFactory.makeSyncedConfiguration(syncEnabled: false)

        #expect(an.cloudKitContainerIdentifier == ModelContainerFactory.cloudKitContainerID)
        #expect(aus.cloudKitContainerIdentifier == nil)
        #expect(an.name == aus.name)
    }
}
