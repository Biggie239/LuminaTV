import Foundation
import Testing
@testable import IPTVMetadata

/// B-907 PR 5b: Das eine Freigabefenster (`EpisodeSegmentClearance`). Jeder Eingang des
/// Alphabets (Netz, Phase, Quellenliste, Löschweg, Schalter) hat hier seinen Test an der Schreibstelle `perform`.
@Suite struct EpisodeSegmentClearanceTests {
    private let source = UUID()

    /// Wartet höchstens `rounds` mal 2 ms, solange `condition` gilt. Nie Voraussetzung für ein grünes Ergebnis:
    /// Die Behauptungen stehen danach.
    private func pollWhile(_ rounds: Int, _ condition: () -> Bool) {
        for _ in 0..<rounds where condition() { Thread.sleep(forTimeInterval: 0.002) }
    }

    /// Ein offenes Fenster für `source`: online, Vordergrund, Quelle bestätigt.
    private func openClearance() -> EpisodeSegmentClearance {
        let clearance = EpisodeSegmentClearance()
        clearance.noteOnline(true)
        clearance.enterForeground(confirmedSources: [source])
        return clearance
    }

    // MARK: A11 — ein neues Fenster ist zu

    @Test func aNewClearanceIsClosed() {
        let clearance = EpisodeSegmentClearance()
        for need in [EpisodeSegmentNeed.local, .network] {
            #expect(!clearance.isOpen(need, sourceID: source))
            var ran = false
            #expect(!clearance.perform(need, sourceID: source) { ran = true })
            #expect(!ran)
        }
        #expect(clearance.isInBackground, "bis zur ersten Phase im Vordergrund gilt „Hintergrund“")
    }

    // MARK: B1 — ein unbekannter Pfad zählt als offline

    @Test func anUnknownPathCountsAsOffline() {
        let clearance = EpisodeSegmentClearance()
        clearance.enterForeground(confirmedSources: [source])
        #expect(!clearance.isOpen(.network, sourceID: source), "ohne gemeldeten Netzstand geht nichts hinaus")
        #expect(clearance.isOpen(.local, sourceID: source), "Lesen aus dem Speicher braucht kein Netz")
        clearance.noteOnline(false)
        #expect(!clearance.isOpen(.network, sourceID: source))
        clearance.noteOnline(true)
        #expect(clearance.isOpen(.network, sourceID: source))
    }

    // MARK: B2 — online öffnet nur das Netz

    @Test func comingOnlineNeverConfirmsSources() {
        let clearance = EpisodeSegmentClearance()
        clearance.enterForeground(confirmedSources: nil)
        clearance.noteOnline(false)
        clearance.noteOnline(true)
        for need in [EpisodeSegmentNeed.local, .network] {
            #expect(!clearance.isOpen(need, sourceID: source), "online allein öffnet keine Quelle")
        }
    }

    // MARK: Jede Schreiber-Leser-Kombination

    enum Writer: CaseIterable, Sendable {
        case background, offline, listWithoutSource, unconfirmedList, closedSource, switchWrite
    }

    @Test(arguments: Writer.allCases)
    func everyCloserReturnsOnlyAfterTheRunningSectionAndNothingStartsAfterIt(writer: Writer) {
        let clearance = openClearance()
        let source = source
        // Der Abschnitt läuft und hält die Sperre, bis der Test ihn freigibt.
        let inside = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = IntroDBTestFlag(false)
        DispatchQueue.global().async {
            clearance.perform(.network, sourceID: source) {
                inside.signal()
                release.wait()
                // B-989: noch innerhalb des Abschnitts, also unter der Sperre setzen. Nach `perform` gesetzt, lag die
                // Meldung hinter der Freigabe der Sperre, und ein schneller Schließer las sie gelegentlich noch als `false`.
                finished.value = true
            }
        }
        inside.wait()

        let closerReturned = IntroDBTestFlag(false)
        let sectionWasFinishedWhenTheCloserReturned = IntroDBTestFlag(false)
        let closerStarted = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            closerStarted.signal()
            switch writer {
            case .background: clearance.enterBackground()
            case .offline: clearance.noteOnline(false)
            case .listWithoutSource: clearance.publishSources([])
            case .unconfirmedList: clearance.publishSources(nil)
            case .closedSource: clearance.closeSource(source)
            case .switchWrite: clearance.writeSwitch {}
            }
            sectionWasFinishedWhenTheCloserReturned.value = finished.value
            closerReturned.value = true
        }
        closerStarted.wait()
        // Dem Schließer Gelegenheit geben, vorbeizuziehen (nur ein Gegenbeweis, nie Voraussetzung für Grün).
        pollWhile(50) { !closerReturned.value }
        #expect(!closerReturned.value, "der Schließer wartet auf den laufenden Abschnitt")
        release.signal()
        pollWhile(2_000) { !closerReturned.value }
        #expect(closerReturned.value)
        #expect(sectionWasFinishedWhenTheCloserReturned.value, "er kehrt erst nach dem Abschnitt zurück")

        // Danach beginnt kein Abschnitt mehr — außer beim Schalter, der nichts schließt.
        var ran = false
        let started = clearance.perform(.network, sourceID: source) { ran = true }
        if writer == .switchWrite {
            #expect(started && ran, "das Schreiben des Schalters schließt das Fenster nicht")
        } else {
            #expect(!started && !ran, "nach dem Schließer beginnt kein Abschnitt mehr")
        }
    }

    // MARK: Lesen und Veröffentlichen der Quellen

    @Test func everyReaderStateIsCoveredByTheGrid() {
        // Netz (unbekannt, offline, online) × Phase × Liste (unbestätigt, ohne, mit Quelle) × Bedarf.
        for online in [nil, false, true] as [Bool?] {
            for background in [false, true] {
                for listed in [nil, [], [source]] as [Set<UUID>?] {
                    let clearance = EpisodeSegmentClearance()
                    if let online { clearance.noteOnline(online) }
                    clearance.enterForeground(confirmedSources: listed)
                    if background { clearance.enterBackground() }
                    let confirmed = listed?.contains(source) == true
                    #expect(clearance.isOpen(.local, sourceID: source) == confirmed)
                    #expect(clearance.isOpen(.network, sourceID: source) == (confirmed && online == true && !background))
                    var ran = false
                    let performed = clearance.perform(.network, sourceID: source) { ran = true }
                    #expect(performed == ran && performed == clearance.isOpen(.network, sourceID: source))
                }
            }
        }
    }

    // MARK: C5 — eine neue Quelle öffnet mit der nächsten bestätigten Liste

    @Test func aNewSourceOpensWithTheNextConfirmedList() {
        let clearance = openClearance()
        let added = UUID()
        #expect(!clearance.isOpen(.local, sourceID: added), "bis zur Bestätigung ist die neue Quelle zu")
        clearance.publishSources([source, added])
        #expect(clearance.isOpen(.local, sourceID: added))
        #expect(clearance.isOpen(.local, sourceID: source))
    }

    @Test func aFailedReadClosesEverySourceAndOnlyAConfirmedListReopensThem() {
        let clearance = openClearance()
        clearance.publishSources(nil)
        #expect(!clearance.isOpen(.local, sourceID: source))
        clearance.noteOnline(true)
        #expect(!clearance.isOpen(.local, sourceID: source), "das Netz bestätigt keine Quelle")
        clearance.publishSources([source])
        #expect(clearance.isOpen(.network, sourceID: source))
    }

    // MARK: Phase

    @Test func theBackgroundClosesTheNetworkOnlyAndLeavesLocalReading() {
        let clearance = openClearance()
        clearance.enterBackground()
        #expect(!clearance.isOpen(.network, sourceID: source))
        #expect(clearance.isOpen(.local, sourceID: source), "Lokal Räumen und Lesen bleibt im Hintergrund erlaubt")
        clearance.enterForeground(confirmedSources: [source])
        #expect(clearance.isOpen(.network, sourceID: source))
    }

    @Test func enteringTheForegroundSetsTheListAndOpensInOneStep() {
        let clearance = EpisodeSegmentClearance()
        clearance.noteOnline(true)
        clearance.enterForeground(confirmedSources: [source])
        #expect(clearance.isOpen(.network, sourceID: source))
        #expect(!clearance.isInBackground)
        clearance.enterBackground()
        clearance.enterForeground(confirmedSources: nil)
        #expect(!clearance.isInBackground, "die Phase öffnet das Fenster auch bei einem Lesefehler …")
        #expect(!clearance.isOpen(.local, sourceID: source), "… aber nie eine Quelle")
    }

    // MARK: K1 — lokaler Löschweg und Vorab-Sperre

    @Test func aSourceBeingDeletedStaysClosedAgainstAConcurrentPublication() {
        let clearance = openClearance()
        clearance.closeSource(source)
        #expect(!clearance.isOpen(.local, sourceID: source))
        clearance.publishSources([source])
        #expect(!clearance.isOpen(.local, sourceID: source), "eine Lesung vor dem Lösch-Commit öffnet sie nicht")
        clearance.enterBackground()
        clearance.enterForeground(confirmedSources: [source])
        #expect(!clearance.isOpen(.local, sourceID: source), "auch eine Rückkehr in den Vordergrund nicht")
        clearance.releaseSource(source)
        #expect(!clearance.isOpen(.local, sourceID: source), "das Freigeben allein öffnet nichts")
        clearance.publishSources([source])
        #expect(clearance.isOpen(.local, sourceID: source), "erst die neue Bestätigung aus dem Bestand öffnet sie")
    }

    @Test func aStaleReadTokenAfterADeletionCannotReopenTheDeletedSource() {
        let clearance = openClearance()
        let live = source
        let removed = UUID()
        clearance.publishSources([live, removed])

        let beforeDelete = clearance.beginSourceRead()
        clearance.closeSource(removed)
        let duringDelete = clearance.beginSourceRead()
        clearance.releaseSource(removed)

        #expect(!clearance.publishSources([live, removed], ifVersion: beforeDelete),
                "Stand vor dem Löschen wird abgelehnt")
        #expect(!clearance.publishSources([live, removed], ifVersion: duringDelete),
                "Stand während des Löschens wird nach releaseSource ebenfalls abgelehnt")
        #expect(!clearance.isOpen(.local, sourceID: removed), "gelöschte Quelle bleibt zu")
        #expect(clearance.isOpen(.local, sourceID: live), "lebende Quelle bleibt offen")

        let fresh = clearance.beginSourceRead()
        #expect(clearance.publishSources([live], ifVersion: fresh), "frischer Stand wird übernommen")
        #expect(!clearance.isOpen(.local, sourceID: removed))
        #expect(clearance.isOpen(.local, sourceID: live))
    }

    @Test func enteringForegroundWithAStaleReadTokenKeepsEverySourceClosed() {
        let clearance = openClearance()
        let live = source
        let removed = UUID()
        clearance.publishSources([live, removed])
        clearance.enterBackground()

        let stale = clearance.beginSourceRead()
        clearance.closeSource(removed)
        clearance.releaseSource(removed)

        #expect(!clearance.enterForeground(confirmedSources: [live, removed], ifVersion: stale))
        #expect(!clearance.isInBackground, "Phase ist im Vordergrund …")
        #expect(!clearance.isOpen(.local, sourceID: removed), "… aber die gelöschte Quelle bleibt zu")
        #expect(!clearance.isOpen(.local, sourceID: live), "… und alle Quellen bleiben bis zum Abgleich zu")

        let fresh = clearance.beginSourceRead()
        #expect(clearance.publishSources([live], ifVersion: fresh))
        #expect(clearance.isOpen(.network, sourceID: live))
        #expect(!clearance.isOpen(.local, sourceID: removed))
    }

    @Test func restrictingToTheVisibleListClosesOnlyTheMissingSources() {
        let clearance = openClearance()
        let other = UUID()
        clearance.publishSources([source, other])
        clearance.restrictSources(to: [source])
        #expect(clearance.isOpen(.local, sourceID: source), "lebende Quellen bleiben offen")
        #expect(!clearance.isOpen(.local, sourceID: other))
        clearance.restrictSources(to: [source, other])
        #expect(!clearance.isOpen(.local, sourceID: other), "Einschränken öffnet nie etwas")
    }

    @Test func restrictingAnUnconfirmedListStaysUnconfirmed() {
        let clearance = EpisodeSegmentClearance()
        clearance.restrictSources(to: [source])
        clearance.enterForeground(confirmedSources: nil)
        #expect(!clearance.isOpen(.local, sourceID: source))
    }

    // MARK: Schalter

    @Test func theSwitchWriterRunsUnderTheSameLockAsASection() {
        let clearance = openClearance()
        let source = source
        let inside = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            clearance.perform(.network, sourceID: source) {
                inside.signal()
                release.wait()
            }
        }
        inside.wait()
        let wrote = IntroDBTestFlag(false)
        DispatchQueue.global().async {
            clearance.writeSwitch { wrote.value = true }
        }
        pollWhile(50) { !wrote.value }
        #expect(!wrote.value, "das Schreiben wartet auf den laufenden Abschnitt")
        release.signal()
        pollWhile(2_000) { !wrote.value }
        #expect(wrote.value)
    }
}
