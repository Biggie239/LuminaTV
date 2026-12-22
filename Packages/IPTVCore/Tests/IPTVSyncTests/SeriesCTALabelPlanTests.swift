import Foundation
import Testing
@testable import IPTVSync

/// B-586: Welche Bausteine der Serien-CTA trägt. Die Übersetzung liegt in der App — hier steht die
/// Entscheidung, und genau die war der Grund für den Befund (Beschriftung sprengte die Kapsel).
struct SeriesCTALabelPlanTests {
    // MARK: - Restminuten

    @Test func rundetRestminutenAufUndNieAufNull() {
        #expect(SeriesCTALabelPlan.remainingMinutes(fromSeconds: 3000) == 50)
        // Aufrunden: 50,1 Minuten sind „noch 51 Min", nicht 50.
        #expect(SeriesCTALabelPlan.remainingMinutes(fromSeconds: 3006) == 51)
        // Untergrenze: aus „noch 20 Sekunden" darf nie „noch 0 Min" werden.
        #expect(SeriesCTALabelPlan.remainingMinutes(fromSeconds: 20) == 1)
    }

    @Test func ohneRestzeitKeineMinuten() {
        #expect(SeriesCTALabelPlan.remainingMinutes(fromSeconds: nil) == nil)
        #expect(SeriesCTALabelPlan.remainingMinutes(fromSeconds: 0) == nil)
        // Negative Werte sind Datenmüll, dürfen aber keine Beschriftung erzeugen.
        #expect(SeriesCTALabelPlan.remainingMinutes(fromSeconds: -120) == nil)
    }

    // MARK: - Sichtbare Form

    @Test func fortsetzenTraegtDieRestzeit() {
        let form = SeriesCTALabelPlan.visible(
            action: .resume, remainingSeconds: 3000, isAccessibilitySize: false
        )
        #expect(form == .resume(remainingMinutes: 50))
    }

    /// Der Kern des Produktentscheids: Bei den größten Schriftgrößen entfällt die Restzeit, weil
    /// auch die kurze Form dort nicht mehr in eine Zeile passt.
    @Test func groesteSchriftLaesstDieRestzeitWeg() {
        let form = SeriesCTALabelPlan.visible(
            action: .resume, remainingSeconds: 3000, isAccessibilitySize: true
        )
        #expect(form == .resume(remainingMinutes: nil))
    }

    @Test func abspielenUndVonVornTragenNieEineRestzeit() {
        #expect(
            SeriesCTALabelPlan.visible(action: .play, remainingSeconds: 3000, isAccessibilitySize: false)
                == .play
        )
        #expect(
            SeriesCTALabelPlan.visible(action: .restart, remainingSeconds: 3000, isAccessibilitySize: false)
                == .restart
        )
    }

    // MARK: - VoiceOver

    /// VoiceOver darf nichts verlieren: Die Restzeit bleibt auch bei größter Schrift im
    /// gesprochenen Text — dort gibt es keinen Platzmangel.
    @Test func voiceOverBehaeltDieRestzeitAuchBeiGrosserSchrift() {
        let spoken = SeriesCTALabelPlan.verbose(action: .resume, remainingSeconds: 3000)
        let visible = SeriesCTALabelPlan.visible(
            action: .resume, remainingSeconds: 3000, isAccessibilitySize: true
        )

        #expect(spoken == .resume(remainingMinutes: 50))
        #expect(visible == .resume(remainingMinutes: nil))
        #expect(spoken != visible, "genau darin liegt der Unterschied")
    }
}
