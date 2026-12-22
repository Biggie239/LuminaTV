import Foundation
import SwiftData
import IPTVMetadata

/// Wo der Abschnitts-Dienst (IntroDB) der App herkommt (B-907 PR 5b, Grenzliste Zeile 24).
///
/// **Im Testmodus nie der echte Dienst:** In DEBUG liefert die Fabrik `nil`, sobald ein Testläufer die App
/// startet (`XCTestConfigurationFilePath`) oder irgendein Startargument mit `-UITest` beginnt. Tests, UI-Tests
/// und die CI erreichen `introdb.app` so nie; der DEBUG-Testanbieter (`UITestEpisodeSegments`) braucht ohnehin
/// keinen Dienst. In Release gibt es diese Weiche nicht.
///
/// **Ein Freigabefenster statt drei Pegeln** (Neuaufbau): Netz, Phase und Quellenliste liegen in
/// einem `EpisodeSegmentClearance` unter einer Sperre; der Dienst wirkt nur in dessen `perform`. Der Schalter
/// (`SkipOfferSetting`) wird im selben Abschnitt gelesen, sein Schreiber nimmt dieselbe Sperre.
///
/// **Ein neuer Dienst beginnt unbestätigt:** `make` schließt als Erstes die Quellenliste (`publishSources(nil)`),
/// auch im Testmodus. Ein „Neu aufbauen“ nach einem Reset öffnet so nie mit der Liste des alten Containers; erst
/// die Quellen-Naht bestätigt sie aus dem neuen.
enum EpisodeSegmentServiceFactory {
    #if DEBUG
    static let uiTestArgumentPrefix = "-UITest"
    static let xctestEnvironmentKey = "XCTestConfigurationFilePath"
    #endif

    static func make(
        modelContainer: ModelContainer,
        clearance: EpisodeSegmentClearance,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> EpisodeSegmentService? {
        // Ein neuer Dienst beginnt unbestätigt — auch im Testmodus, in dem es keinen gibt.
        clearance.publishSources(nil)
        #if DEBUG
        if isTestMode(arguments: arguments, environment: environment) { return nil }
        #endif
        return EpisodeSegmentService.live(
            modelContainer: modelContainer,
            isEnabled: { SkipOfferSetting.isEnabled() },
            clearance: clearance
        )
    }

    #if DEBUG
    static func isTestMode(arguments: [String], environment: [String: String]) -> Bool {
        environment[xctestEnvironmentKey] != nil || arguments.contains { $0.hasPrefix(uiTestArgumentPrefix) }
    }
    #endif
}
