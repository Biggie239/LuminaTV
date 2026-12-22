import Testing
import Foundation
@testable import IPTVPairing

// `PairingReportBuilder.build` entscheidet rein aus drei Eingaben (`needed`, `sentSourceIDs`,
// `writeResults`), ohne jede Keychain-I/O — Kategorie, alle vier Zählwerte und die Import-Liste
// (`storedSourceIDs`) sind rein ABGELEITETE Eigenschaften des resultierenden `PairingReport`
// (B-520, strukturell; ersetzt `PairingStoreClassifier` +
// `PairingTransferClassifier`).

// MARK: - Tabellen-Test

/// Eine Fallkombination für den Tabellen-Test. `expectedStoredIndices` referenziert Positionen im
/// DEDUPLIZIERTEN `needed` (`report.neededSourceIDs`) — bei `needed`-Duplikaten bleibt das
/// eindeutig, weil Deduplizierung Erster-gewinnt/reihenfolge-erhaltend arbeitet.
private struct ReportCase: Sendable {
    let name: String
    let needed: [UUID]
    let sent: Set<UUID>
    let writeResults: [UUID: Bool]
    let expectedCategory: PairingReport.Category
    let expectedStoredCount: Int
    let expectedStoreFailedCount: Int
    let expectedUndeliverableCount: Int
    let expectedNotSentCount: Int
    let expectedStoredIndices: Set<Int>
}

/// Deckt die Kombinatorik ab: {needed: leer/1/N/Duplikat} ×
/// {gesendet: alles/Teilmenge/nichts/mit nicht-angefordertem Extra} × {Schreiben: alle ok/teils/
/// alle fehl} × {Deskriptor beim Store: vorhanden/fehlt}. Die Deskriptor-Dimension „ref nil" vs.
/// „Deskriptor fehlt komplett" ist auf Ebene von `PairingInventory.storableEntries` bereits separat
/// abgedeckt (`PairingInventoryTests.storableEntriesSkipsDescriptorsWithoutCredentialRef` /
/// `...SkipsPayloadEntriesForUnknownSourceIDs`) — für `PairingReportBuilder` kollabieren beide auf
/// dasselbe Symptom (die `sourceID` fehlt in `writeResults`), hier als `.undeliverable` (F7)
/// abgebildet, sofern sie gesendet wurde. Aufgeteilt in mehrere kleine Gruppen-Funktionen
/// (`function_body_length`-Konvention des Projekts), gemeinsam ist `reportCases()` die volle Liste.
private func reportCases() -> [ReportCase] {
    singleSourceCases() + duplicateAndExtraCases() + multiSourceCases() + mixedDispositionCases()
}

/// needed: leer, und needed: 1 — jede der vier Dispositionen einzeln.
private func singleSourceCases() -> [ReportCase] {
    let a = UUID()
    return [
        ReportCase(
            name: "needed leer → nothingNeeded",
            needed: [], sent: [], writeResults: [:],
            expectedCategory: .nothingNeeded,
            expectedStoredCount: 0, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: []
        ),
        ReportCase(
            name: "1 benötigt, gesendet + gespeichert → allStored",
            needed: [a], sent: [a], writeResults: [a: true],
            expectedCategory: .allStored,
            expectedStoredCount: 1, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "1 benötigt, nie gesendet → allFailed (notSent)",
            needed: [a], sent: [], writeResults: [:],
            expectedCategory: .allFailed,
            expectedStoredCount: 0, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 1, expectedStoredIndices: []
        ),
        ReportCase(
            name: "1 benötigt, gesendet, aber Deskriptor beim Schreiben weg → allFailed (F7 undeliverable)",
            needed: [a], sent: [a], writeResults: [:],
            expectedCategory: .allFailed,
            expectedStoredCount: 0, expectedStoreFailedCount: 0, expectedUndeliverableCount: 1,
            expectedNotSentCount: 0, expectedStoredIndices: []
        ),
        ReportCase(
            name: "1 benötigt, gesendet, Keychain-Schreibfehler → allFailed (storeFailed)",
            needed: [a], sent: [a], writeResults: [a: false],
            expectedCategory: .allFailed,
            expectedStoredCount: 0, expectedStoreFailedCount: 1, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: []
        )
    ]
}

/// F3-Duplikat in `needed` sowie ein nicht angefordertes Extra — sowohl in `sent` als auch in
/// `writeResults` — muss überall ignoriert werden.
private func duplicateAndExtraCases() -> [ReportCase] {
    let a = UUID(); let extra = UUID()
    return [
        ReportCase(
            name: "F3: Duplikat in needed dedupliziert zu 1, keine Aufblähung",
            needed: [a, a], sent: [a], writeResults: [a: true],
            expectedCategory: .allStored,
            expectedStoredCount: 1, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "gesendet, aber nicht benötigtes Extra wird ignoriert",
            needed: [a], sent: [a, extra], writeResults: [a: true],
            expectedCategory: .allStored,
            expectedStoredCount: 1, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "Schreibergebnis für nicht benötigte ID wird ignoriert (defensiv)",
            needed: [a], sent: [a], writeResults: [a: true, extra: true],
            expectedCategory: .allStored,
            expectedStoredCount: 1, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: [0]
        )
    ]
}

/// needed: 2 — alle Kombinationen aus alles/Teilmenge/nichts gesendet und alle ok/teils/alle fehl.
private func multiSourceCases() -> [ReportCase] {
    let a = UUID(); let b = UUID()
    return [
        ReportCase(
            name: "N benötigt, alles gesendet + gespeichert → allStored",
            needed: [a, b], sent: [a, b], writeResults: [a: true, b: true],
            expectedCategory: .allStored,
            expectedStoredCount: 2, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: [0, 1]
        ),
        ReportCase(
            name: "N benötigt, nur Teilmenge gesendet → partial (notSent)",
            needed: [a, b], sent: [a], writeResults: [a: true],
            expectedCategory: .partial,
            expectedStoredCount: 1, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 1, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "N benötigt, alles gesendet, einer schreibfehlgeschlagen → partial (storeFailed)",
            needed: [a, b], sent: [a, b], writeResults: [a: true, b: false],
            expectedCategory: .partial,
            expectedStoredCount: 1, expectedStoreFailedCount: 1, expectedUndeliverableCount: 0,
            expectedNotSentCount: 0, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "N benötigt, einer undeliverable (F7), einer gespeichert → partial",
            needed: [a, b], sent: [a, b], writeResults: [a: true],
            expectedCategory: .partial,
            expectedStoredCount: 1, expectedStoreFailedCount: 0, expectedUndeliverableCount: 1,
            expectedNotSentCount: 0, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "N benötigt, nichts gesendet → allFailed (alle notSent)",
            needed: [a, b], sent: [], writeResults: [:],
            expectedCategory: .allFailed,
            expectedStoredCount: 0, expectedStoreFailedCount: 0, expectedUndeliverableCount: 0,
            expectedNotSentCount: 2, expectedStoredIndices: []
        )
    ]
}

/// Gemischte Fälle mit 3–4 benötigten Quellen, die mehrere Dispositionen gleichzeitig kombinieren.
private func mixedDispositionCases() -> [ReportCase] {
    let a = UUID(); let b = UUID(); let c = UUID(); let d = UUID()
    return [
        ReportCase(
            name: "gemischter Fall: gespeichert + schreibfehlgeschlagen + nie gesendet",
            needed: [a, b, c], sent: [a, b], writeResults: [a: true, b: false],
            expectedCategory: .partial,
            expectedStoredCount: 1, expectedStoreFailedCount: 1, expectedUndeliverableCount: 0,
            expectedNotSentCount: 1, expectedStoredIndices: [0]
        ),
        ReportCase(
            name: "gemischter Fall: je eine ID pro Disposition (alle vier gleichzeitig)",
            needed: [a, b, c, d], sent: [a, b, c], writeResults: [a: true, b: false],
            expectedCategory: .partial,
            expectedStoredCount: 1, expectedStoreFailedCount: 1, expectedUndeliverableCount: 1,
            expectedNotSentCount: 1, expectedStoredIndices: [0]
        )
    ]
}

@Test("PairingReportBuilder liefert Kategorie und Zählwerte je Fallkombination", arguments: reportCases())
private func reportBuilderProducesExpectedCategoryAndCounts(_ testCase: ReportCase) {
    let report = PairingReportBuilder.build(
        needed: testCase.needed, sentSourceIDs: testCase.sent, writeResults: testCase.writeResults
    )
    #expect(report.category == testCase.expectedCategory)
    #expect(report.storedCount == testCase.expectedStoredCount)
    #expect(report.storeFailedCount == testCase.expectedStoreFailedCount)
    #expect(report.undeliverableCount == testCase.expectedUndeliverableCount)
    #expect(report.notSentCount == testCase.expectedNotSentCount)

    let dedupedNeeded = report.neededSourceIDs
    let expectedStoredIDs = Set(testCase.expectedStoredIndices.map { dedupedNeeded[$0] })
    #expect(Set(report.storedSourceIDs) == expectedStoredIDs)
}

// MARK: - Invarianten-Test

/// Muss über JEDE Fallkombination gelten, unabhängig von der konkreten Kategorie:
/// - Partitionssumme (`stored + storeFailed + undeliverable + notSent`) == Anzahl der
///   DEDUPLIZIERTEN `needed`-`sourceID`s.
/// - Die Import-Liste (`storedSourceIDs`) ist exakt die Teilmenge von `neededSourceIDs` mit
///   Disposition `.stored` — nie mehr, nie weniger.
/// - Niemals `stored` für eine `sourceID` außerhalb von `needed`, selbst wenn `writeResults`
///   (defensiv) einen Eintrag für eine nicht benötigte ID enthält.
@Test("PairingReport-Invarianten gelten für jede Fallkombination", arguments: reportCases())
private func reportInvariantsHoldForEveryCase(_ testCase: ReportCase) {
    let report = PairingReportBuilder.build(
        needed: testCase.needed, sentSourceIDs: testCase.sent, writeResults: testCase.writeResults
    )

    let dedupedNeededCount = Set(testCase.needed).count
    #expect(
        report.storedCount + report.storeFailedCount + report.undeliverableCount + report.notSentCount
            == dedupedNeededCount
    )
    #expect(report.neededSourceIDs.count == dedupedNeededCount)

    let neededSet = Set(report.neededSourceIDs)
    #expect(Set(report.storedSourceIDs).isSubset(of: neededSet))
    #expect(report.storedSourceIDs.allSatisfy { report.dispositions[$0] == .stored })

    // Nie `stored` für eine ID außerhalb `needed` — auch wenn `writeResults` defensiv einen
    // Eintrag für eine nicht benötigte ID trägt (s. Testfall „Schreibergebnis für nicht benötigte
    // ID wird ignoriert").
    for (sourceID, wasStored) in testCase.writeResults where wasStored && !neededSet.contains(sourceID) {
        #expect(!report.storedSourceIDs.contains(sourceID))
    }
}

// MARK: - Benannte Einzelfälle (Dokumentationswert, bereits durch die Tabelle abgedeckt)

/// F1-Fix: ERSETZT den früheren `transferStaysAllFailedRegardlessOfNeeded`, der nur die pauschale
/// `.allFailed`-Kategorie prüfte und damit exakt das alte Fehlverhalten zementierte (die
/// Aufschlüsselung nach Ursache ging beim Übersetzen in die UI verloren). Derselbe Alles-
/// fehlgeschlagen-Fall muss jetzt die korrekte Aufschlüsselung nach Ursache liefern: hier scheitert
/// eine Quelle beim Schreiben, eine ist F7-„undeliverable" (gesendet, Deskriptor beim Schreiben
/// weg) und eine wurde nie gesendet — `storedCount == 0`, aber alle drei Ursachen bleiben getrennt
/// sichtbar statt hinter einer einzigen pauschalen Meldung zu verschwinden.
@Test func reportBreaksDownAllFailedByReasonInsteadOfHidingIt() {
    let a = UUID(); let b = UUID(); let c = UUID()
    let report = PairingReportBuilder.build(
        needed: [a, b, c], sentSourceIDs: [a, b], writeResults: [a: false]
    )
    #expect(report.category == .allFailed)
    #expect(report.storedCount == 0)
    #expect(report.storeFailedCount == 1) // a: gesendet, Keychain-Write fehlgeschlagen
    #expect(report.undeliverableCount == 1) // b: gesendet, aber nicht in writeResults (F7)
    #expect(report.notSentCount == 1) // c: nie gesendet
    #expect(report.storedSourceIDs.isEmpty)
}

/// Angepasst an den neuen Report/F2-Guard (statt totzulassen, siehe Auftrag): `needed: []` liefert
/// jetzt `.nothingNeeded` statt (wie früher) `.succeeded(sourceIDs: [])` — im View-Layer wird dieser
/// Fall bereits VOR Sitzungsstart über den F2-Guard in `CredentialPairingReceiveView.runSession`
/// abgefangen (kein QR wird je angezeigt); dieser Test belegt die zugehörige reine Semantik im
/// Report selbst, falls er diesen Fall dennoch je erreichen sollte.
@Test func reportCategoryIsNothingNeededWhenNothingWasNeeded() {
    let report = PairingReportBuilder.build(needed: [], sentSourceIDs: [], writeResults: [:])
    #expect(report.category == .nothingNeeded)
    #expect(report.storedSourceIDs.isEmpty)
}

/// DER ursprüngliche Kernfall: der TV braucht [a, b], das iPhone
/// hatte nur `a` — `SenderCoordinator` sendet nur die Schnittmenge, `a` wird erfolgreich
/// gespeichert. Ohne den Abgleich gegen `needed` würde das fälschlich als voller Erfolg gelten;
/// hier MUSS `.partial` mit `notSentCount == 1` (für `b`) herauskommen.
@Test func reportIsPartialWhenOnlyASubsetOfNeededWasSentAndStored() {
    let a = UUID(); let b = UUID()
    let report = PairingReportBuilder.build(needed: [a, b], sentSourceIDs: [a], writeResults: [a: true])
    #expect(report.category == .partial)
    #expect(report.storedCount == 1)
    #expect(report.notSentCount == 1)
    #expect(report.storedSourceIDs == [a])
}

// MARK: - B-905 PR 8 (A30): Bereits lokal vorhandene EPG-Adressen

@Test func reportMarksAlreadyPresentWithoutCountingAsFailureOrImport() {
    let a = UUID(); let b = UUID(); let extra = UUID()
    let onlyAlready = PairingReportBuilder.build(
        needed: [a], sentSourceIDs: [a], writeResults: [:], alreadyPresentIDs: [a, extra]
    )
    #expect(onlyAlready.category == .allStored)
    #expect(onlyAlready.storedCount == 0)
    #expect(onlyAlready.alreadyPresentCount == 1)
    #expect(onlyAlready.storeFailedCount == 0)
    #expect(onlyAlready.undeliverableCount == 0)
    #expect(onlyAlready.notSentCount == 0)
    #expect(onlyAlready.dispositions[a] == .alreadyPresent)
    #expect(onlyAlready.storedSourceIDs.isEmpty)

    let mixedSuccess = PairingReportBuilder.build(
        needed: [a, b], sentSourceIDs: [a, b], writeResults: [a: true], alreadyPresentIDs: [b]
    )
    #expect(mixedSuccess.category == .allStored)
    #expect(mixedSuccess.storedCount == 1)
    #expect(mixedSuccess.alreadyPresentCount == 1)
    #expect(mixedSuccess.storedSourceIDs == [a])

    let partialWithMissing = PairingReportBuilder.build(
        needed: [a, b], sentSourceIDs: [a], writeResults: [:], alreadyPresentIDs: [a]
    )
    #expect(partialWithMissing.category == .partial)
    #expect(partialWithMissing.alreadyPresentCount == 1)
    #expect(partialWithMissing.notSentCount == 1)

    // Ein fehlgeschlagener Schreib-/Prüfversuch (`writeResults[a] == false`) darf nie als `.alreadyPresent` erscheinen.
    let failedWins = PairingReportBuilder.build(
        needed: [a], sentSourceIDs: [a], writeResults: [a: false], alreadyPresentIDs: [a]
    )
    #expect(failedWins.category == .allFailed)
    #expect(failedWins.dispositions[a] == .storeFailed)
    #expect(failedWins.alreadyPresentCount == 0)
    #expect(
        failedWins.storedCount + failedWins.alreadyPresentCount + failedWins.storeFailedCount
            + failedWins.undeliverableCount + failedWins.notSentCount == 1
    )
}
