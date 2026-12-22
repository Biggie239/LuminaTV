import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Der Deckel des Heilwegs, als reine `DownloadHealingEpoch`-Einheitstests (B-676 PR B, B-719
/// PR 1, ADR 0004) — ohne Coordinator-Harness.
///
/// **Drei getrennte Deckel, seit B-719 PR 1:**
/// ① **Je Zeile und Epoche höchstens ein Heilversuch** (`healed`, unverändert seit PR B).
/// ② **Die Fähigkeitsprüfung läuft höchstens einmal je Epoche** (`nat64Capability`) — der
///    eigentliche Ersatz für den Sofort-Widerruf des Merkers: Ohne NAT64-Präfig sieht kein Anbieter
///    in dieser Epoche auch nur eine Anfrage.
/// ③ **Je Quelle und Epoche höchstens eine Anbieterkette**, wenn die Fähigkeitsprüfung ein
///    NAT64-Präfix meldet, die Quelle selbst aber ihre eigenen Gründe hat (`recordSynthesisDoesNotHelp`).
///
/// **Eigener Typschnitt aus zwei Gründen.** Der Ablauf von Ende zu Ende steht in
/// `DownloadHealingTests`. Und seit dieser Umbau echte Coordinator-Läufe brauchte, wuchs diese
/// Datei über die SwiftLint-Schwelle für Datei- und Typlänge — die End-zu-Ende-Nachweise zu ①–③
/// (B-739-Requeue, Fähigkeitsprüfung, Epochen-Rotation) stehen seither in
/// `DownloadHealingDrosselTests`, demselben Muster wie `DownloadHealingEpochGenerationTests`
/// neben dieser Datei.
///
/// **Umbenannt gegenüber der PR-B/PR-2-Fassung dieser Datei** (B-719 PR 1): Die alte
/// Epochen-Hinweis-Erzählung (`healingReason`, `.ownDeadline`/`.epochHint`) ist mit dem Umbau
/// entfallen — jede Zeile im teuren Netz versucht den Heilweg jetzt beim ersten Start selbst.
/// Betroffene Tests sind auf das neue Verhalten gezogen und umbenannt; keiner ist ersatzlos
/// entfallen.
///
/// **Zwei Tests mit PR 2 ersatzlos entfallen:** `seedingAndRevokingTheAffinityHintStillWorkInIsolation`
/// und `seedingNeverDowngradesAProvenHint` prüften `DownloadHealingEpoch.seedHints`/
/// `revokeSeededHint` — der Rückbau des Kaltstart-Merkers hat beide Methoden samt der Menge
/// `helpedSources` entfernt (ADR 0004, Addendum 2026-08-16). Ihr Gegenstand existiert nicht mehr.
@Suite struct DownloadHealingBudgetTests {

    // MARK: - ① Der Zeilen-Deckel: höchstens ein Heilversuch je Zeile und Epoche

    @Test func aRowsHealingBudgetIsSpentOncePerEpoch() {
        // Nach einem verbrauchten Heilversuch — gleich, wie er ausging — bekommt dieselbe Zeile in
        // derselben Epoche keinen zweiten. Sonst entstünde aus dem Heilweg eine Schleife mit
        // Anbieteranfragen.
        var epoch = DownloadHealingEpoch()
        let rowID = UUID()
        #expect(epoch.wouldHealAfterOwnDeadline(rowID: rowID))

        epoch.recordHealed(rowID: rowID, succeeded: false, observedIn: epoch.generation)
        #expect(epoch.wouldHealAfterOwnDeadline(rowID: rowID) == false)
        #expect(epoch.trackedRows == 1)
    }

    @Test func aHealingResultFromAPastEpochIsDroppedAndSpendsNoBudget() {
        // Das Urteil „die Synthese hilft/hilft nicht" stammt hier aus dem alten Netz. Ungeprüft
        // übernommen, verbrauchte es ein Budget, das die neue Epoche noch gar nicht vergeben hatte.
        let past = DownloadHealingEpoch().generation
        var epoch = DownloadHealingEpoch()
        let rowID = UUID()

        #expect(epoch.recordHealed(rowID: rowID, succeeded: true, observedIn: past) == false)
        #expect(epoch.wouldHealAfterOwnDeadline(rowID: rowID))
        #expect(epoch.trackedRows == 0)
    }

    @Test func everyEpochHasItsOwnIdentity() {
        // Die prüfenden Türen tragen nur, wenn zwei Epochen wirklich unterscheidbar sind.
        #expect(DownloadHealingEpoch().generation != DownloadHealingEpoch().generation)
        let epoch = DownloadHealingEpoch()
        #expect(epoch.generation == epoch.generation)
    }

    // MARK: - B-739: Der Hinweis (heute: der vorgezogene Heilweg) verbraucht den Rohversuch nicht

    @Test func recordingAStalledRawAttemptAnswersTheOutstandingAttemptQuestion() {
        // `recordStalled` und `stillOwesAnAttempt` hängen an derselben Buchführung — liefen sie
        // auseinander, schickte die eine Auskunft eine Zeile in einen Heilweg, den die andere
        // längst für verbraucht hält.
        var epoch = DownloadHealingEpoch()
        let rowID = UUID()
        #expect(epoch.rawAttemptConsumed(rowID: rowID) == false)

        epoch.recordStalled(rowID: rowID, observedIn: epoch.generation)
        #expect(epoch.rawAttemptConsumed(rowID: rowID))
        // Der Rohversuch ist verbraucht, der Heilversuch steht noch aus — die Zeile schuldet also
        // weiterhin etwas.
        #expect(epoch.stillOwesAnAttempt(rowID: rowID))

        epoch.recordHealed(rowID: rowID, succeeded: false, observedIn: epoch.generation)
        #expect(epoch.stillOwesAnAttempt(rowID: rowID) == false)
    }

    @Test func aStalledMarkFromAPastEpochIsDropped() {
        // Zwischen der Beobachtung und ihrer Niederschrift liegt in jedem Fall ein Wartepunkt: die
        // dauerhafte Speicherung des Fristablaufs und der Abbruch beim Transport. Ein Netzwechsel
        // darin macht die Beobachtung wertlos — sie handelt von einem Netz, in dem das Gerät nicht
        // mehr ist.
        let past = DownloadHealingEpoch().generation
        var epoch = DownloadHealingEpoch()
        let rowID = UUID()

        #expect(epoch.recordStalled(rowID: rowID, observedIn: past) == false)
        #expect(epoch.rawAttemptConsumed(rowID: rowID) == false)
        #expect(epoch.trackedRows == 0)
    }

    // MARK: - ② Die Fähigkeitsprüfung: höchstens eine Ermittlung je Epoche

    @Test func theCapabilityIsUnknownUntilItIsRecorded() {
        var epoch = DownloadHealingEpoch()
        #expect(epoch.cachedNAT64Capability() == nil)

        // Lokale Variable statt Aufruf im Makro: `#expect` reicht den Empfänger unveränderlich
        // weiter, und `recordNAT64Capability` mutiert die Epoche.
        let recorded = epoch.recordNAT64Capability(true, observedIn: epoch.generation)
        #expect(recorded)
        #expect(epoch.cachedNAT64Capability() == true)
    }

    @Test func theFirstAnsweringCapabilityWinsARace() {
        // Zwei Zeilen können gleichzeitig ohne Antwort losgelaufen sein — die zuerst
        // zurückkehrende Ermittlung entscheidet, eine zweite überschreibt sie nicht.
        var epoch = DownloadHealingEpoch()
        epoch.recordNAT64Capability(false, observedIn: epoch.generation)
        epoch.recordNAT64Capability(true, observedIn: epoch.generation)
        #expect(epoch.cachedNAT64Capability() == false)
    }

    @Test func aCapabilityFromAPastEpochIsDropped() {
        let past = DownloadHealingEpoch().generation
        var epoch = DownloadHealingEpoch()

        #expect(epoch.recordNAT64Capability(true, observedIn: past) == false)
        #expect(epoch.cachedNAT64Capability() == nil)
    }

    // MARK: - ③ Das Negativ-Urteil: höchstens eine Kette je Quelle und Epoche

    @Test func synthesisMayHelpBySourceUntilProvenOtherwise() {
        var epoch = DownloadHealingEpoch()
        let sourceID = UUID()
        #expect(epoch.synthesisMayStillHelp(sourceID: sourceID))

        epoch.recordSynthesisDoesNotHelp(sourceID: sourceID, observedIn: epoch.generation)
        #expect(epoch.synthesisMayStillHelp(sourceID: sourceID) == false)
    }

    @Test func aNegativeVerdictNeverReachesAnotherSource() {
        // **Auf die Quelle gescopet**: Ohne diese Grenze bremste ein Anbieter mit
        // Problemen fälschlich auch jeden anderen.
        var epoch = DownloadHealingEpoch()
        let troubled = UUID()
        let untouched = UUID()
        epoch.recordSynthesisDoesNotHelp(sourceID: troubled, observedIn: epoch.generation)

        #expect(epoch.synthesisMayStillHelp(sourceID: untouched))
        // Ohne Quellenkennung gibt es nichts zu deckeln — der Zeilen-Deckel trägt diesen Fall
        // bereits für sich allein.
        #expect(epoch.synthesisMayStillHelp(sourceID: nil))
    }

    @Test func aNegativeVerdictFromAPastEpochIsDropped() {
        let past = DownloadHealingEpoch().generation
        var epoch = DownloadHealingEpoch()
        let sourceID = UUID()

        #expect(epoch.recordSynthesisDoesNotHelp(sourceID: sourceID, observedIn: past) == false)
        #expect(epoch.synthesisMayStillHelp(sourceID: sourceID))
    }

}
