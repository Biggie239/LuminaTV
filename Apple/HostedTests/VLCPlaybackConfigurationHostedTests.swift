import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

/// B-785: Der EINZIGE Pfad, auf dem die erweiterten Regler ueberhaupt
/// wirken.
///
/// Die vorherigen Tests prueften nur Aufzaehlungen und ein Textliteral — sie waeren gruen
/// geblieben, wenn jemand den Aufruf aus dem Ladevorgang entfernt, die Aufloesung aus den
/// Einstellungen kaputtgemacht oder die drei Halbbild-Stellungen falsch zugeordnet haette. Genau
/// diese drei Faelle deckt diese Suite ab.
///
/// Jeder Test bekommt eine EIGENE Defaults-Suite: Er darf die Einstellungen des laufenden
/// Simulators weder lesen noch hinterlassen. `removePersistentDomain` statt `removeSuite` —
/// letzteres nimmt die Suite nur aus der Suchliste, die Domain bliebe auf der Platte liegen
/// (Muster `PlayerAutoRotateHostedTests`).
@Suite struct VLCPlaybackConfigurationHostedTests {
    private func withDefaults(_ pruefung: (UserDefaults) -> Void) {
        let name = "b785-vlc-config-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        pruefung(defaults)
    }

    /// Der Werkszustand: KEINE Hardware-Option und die Automatik von B-670. Das ist die Zusage
    /// „ab Werk VLCs eigene Vorgabe" — sie darf nicht an einem Erststart-Schreibvorgang haengen.
    @Test func unbelegteEinstellungenSetzenKeineHardwareOption() {
        withDefaults { defaults in
            let konfiguration = VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil)

            #expect(konfiguration.mediaOptions.contains(":avcodec-hw=none") == false)
            #expect(konfiguration.deinterlace == .auto)
        }
    }

    /// Ein Rohwert aus einer aelteren oder neueren Fassung darf keine Einstellung erzeugen, die es
    /// nicht gibt — er faellt auf denselben Werkszustand zurueck.
    @Test func unbekannteRohwerteFallenAufDieVorgabeZurueck() {
        withDefaults { defaults in
            defaults.set("turbo", forKey: HardwareDecodingPreference.key)
            defaults.set("turbo", forKey: DeinterlacePreference.key)
            let konfiguration = VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil)

            #expect(konfiguration.mediaOptions.contains(":avcodec-hw=none") == false)
            #expect(konfiguration.deinterlace == .auto)
        }
    }

    /// Nur das Abschalten ist eine Nutzerentscheidung — und nur sie wird als Option geschrieben.
    @Test func abschaltenErzwingtSoftwareDekodierung() {
        withDefaults { defaults in
            defaults.set(HardwareDecodingSetting.disabled.rawValue, forKey: HardwareDecodingPreference.key)

            #expect(VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil).mediaOptions.contains(":avcodec-hw=none"))
        }
    }

    @Test func immerAnUndImmerAusErreichenDieJeweiligenVLCModi() {
        withDefaults { defaults in
            defaults.set(DeinterlaceSetting.alwaysOn.rawValue, forKey: DeinterlacePreference.key)
            #expect(VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil).deinterlace == .on)

            defaults.set(DeinterlaceSetting.alwaysOff.rawValue, forKey: DeinterlacePreference.key)
            #expect(VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil).deinterlace == .off)
        }
    }

    /// Die Puffergroesse geht denselben Weg — sie war vorher als einzelne Zeile im Ladevorgang
    /// verstreut und damit ebenfalls ungeprueft.
    @Test func diePuffergroesseGehtAlsMedienOptionMit() {
        withDefaults { defaults in
            defaults.set(PlaybackBufferLevel.stable.rawValue, forKey: PlaybackBufferSetting.key)

            #expect(VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil).mediaOptions.contains(
                ":network-caching=\(PlaybackBufferLevel.stable.networkCachingMilliseconds)"
            ))
        }
    }

    /// B-893: User-Agent und Referer der Playlist gehen als Medien-Option an VLC; ohne Header
    /// ändert sich die Optionsliste nicht.
    @Test func anfrageHeaderGehenAlsMedienOptionMit() throws {
        let hints = try #require(StreamRequestHints(userAgent: "Test/1.0", referer: "https://example.com/p"))
        withDefaults { defaults in
            let mit = VLCPlaybackConfiguration.resolve(from: defaults, requestHints: hints).mediaOptions
            #expect(mit.contains(":http-user-agent=Test/1.0"))
            #expect(mit.contains(":http-referrer=https://example.com/p"))

            let ohne = VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nil).mediaOptions
            #expect(ohne.contains { $0.hasPrefix(":http-") } == false)
        }
    }

    @Test func nurEinGesetzterHeaderWirdAlsOptionGeschrieben() throws {
        let nurAgent = try #require(StreamRequestHints(userAgent: "Nur/1", referer: nil))
        withDefaults { defaults in
            let optionen = VLCPlaybackConfiguration.resolve(from: defaults, requestHints: nurAgent).mediaOptions
            #expect(optionen.contains(":http-user-agent=Nur/1"))
            #expect(optionen.contains { $0.hasPrefix(":http-referrer") } == false)
        }
    }
}
