import Foundation
import Testing
@testable import IPTVModels

/// Die drei Pufferstufen des VLC-Wegs (B-671).
///
/// **Was hier wirklich abgesichert wird:** Nicht die Zahlen selbst — die sind ein Produktentscheid
/// und dürfen sich ändern —, sondern die Eigenschaften, ohne die die Einstellung ihr Versprechen
/// bricht: Die Stufen müssen sich unterscheiden, sie müssen in der Reihenfolge wachsen, in der die
/// Bedienoberfläche sie anbietet, und die Werkseinstellung muss das heutige Verhalten sein.
@Suite struct PlaybackBufferLevelTests {

    @Test func theFactorySettingKeepsTodaysBehaviour() {
        // Der Entscheid war ausdrücklich: Wer nichts umstellt, bekommt exakt den Start, den er
        // kennt. Eine andere Werkseinstellung wäre eine Änderung für alle, die nie danach gefragt
        // haben — der Grund, aus dem diese Zeile hier steht.
        #expect(PlaybackBufferLevel.default == .fastStart)
    }

    @Test func moreBufferingMeansAHigherValueInTheOrderTheUserSees() {
        // **Die eigentliche Zusage der Einstellung:** Wer eine Stufe weiter nach „stabil" geht,
        // bekommt mehr Vorlauf — nicht weniger und nicht gleich viel. Ohne diese Ordnung wäre die
        // Beschriftung eine Lüge, egal wie die Zahlen lauten.
        let werte = PlaybackBufferLevel.allCases.map(\.networkCachingMilliseconds)
        #expect(werte == werte.sorted())
        #expect(Set(werte).count == werte.count, "Zwei Stufen mit demselben Wert wären nicht unterscheidbar")
    }

    @Test func theOrderOfTheCasesIsTheOrderOfTheChoice() {
        // Die Bedienoberflächen beider Plattformen zeigen `allCases` unverändert an. Vertauschte
        // Fälle hießen: Die Wahl steht in einer anderen Reihenfolge da, als sie gemeint ist.
        #expect(PlaybackBufferLevel.allCases == [.fastStart, .standard, .stable])
    }

    @Test func everyLevelBuffersSomething() {
        // Eine Stufe mit 0 wäre kein Startverhalten, sondern ein abgeschalteter Puffer.
        for level in PlaybackBufferLevel.allCases {
            #expect(level.networkCachingMilliseconds > 0, "Stufe ohne Vorlauf: \(level)")
        }
    }
}
