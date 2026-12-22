import Testing
import Foundation
@testable import IPTVPairing

@Test func neededSourceIDsFindsOnlyMissingSecrets() {
    let a = UUID(); let b = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: b, credentialRef: refB)
    ]
    let secrets: [UUID: Data] = [refA: Data("present".utf8)]
    let needed = PairingInventory.neededSourceIDs(descriptors: descriptors) { secrets[$0] }
    #expect(needed == [b])
}

/// F3-Fix (B-520): zwei gesyncte `Source`-Zeilen können laut
/// Architecture-Regel 5 (kein `@Attribute(.unique)`, additive CloudKit-Schemas) strukturell
/// dieselbe `sourceID` tragen. Ohne Deduplizierung würde `neededSourceIDs` dieselbe Quelle zweimal
/// melden und jede spätere Zählung (Report, `.need`-Nachricht) künstlich aufblähen. Erster-gewinnt,
/// KONSISTENT zu `storableEntries`s `uniquingKeysWith`.
@Test func neededSourceIDsDeduplicatesDuplicateSourceIDsFirstWins() {
    let a = UUID(); let refA = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: a, credentialRef: refA)
    ]
    let needed = PairingInventory.neededSourceIDs(descriptors: descriptors) { _ in nil }
    #expect(needed == [a])
}

@Test func availableSecretsOnlyIncludesReadableOnes() {
    let a = UUID(); let refA = UUID()
    let descriptors = [PairingSourceDescriptor(sourceID: a, credentialRef: refA)]
    let available = PairingInventory.availableSecrets(descriptors: descriptors) { $0 == refA ? Data("x".utf8) : nil }
    #expect(available == [a: Data("x".utf8)])
}

@Test func storableEntriesMapsPayloadBackToCredentialRefs() {
    let a = UUID(); let refA = UUID()
    let payload = PairingPayload(secretsBySourceID: [a: Data("secret".utf8)])
    let descriptors = [PairingSourceDescriptor(sourceID: a, credentialRef: refA)]
    let entries = PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: [a])
    #expect(entries.count == 1)
    #expect(entries[0].sourceID == a)
    #expect(entries[0].credentialRef == refA)
    #expect(entries[0].secret == Data("secret".utf8))
}

// MARK: - Edge Cases: nil-`credentialRef` und unbekannte `sourceID`

/// Quellen ohne `credentialRef` (z. B. reiner Xtream-Import ohne gespeichertes Secret) dürfen nie
/// als „benötigt" gemeldet werden — es gibt schlicht nichts zu koppeln.
@Test func neededSourceIDsIgnoresDescriptorsWithoutCredentialRef() {
    let a = UUID()
    let descriptors = [PairingSourceDescriptor(sourceID: a, credentialRef: nil)]
    let needed = PairingInventory.neededSourceIDs(descriptors: descriptors) { _ in nil }
    #expect(needed.isEmpty)
}

/// Symmetrisch zur TV-Seite: ohne `credentialRef` gibt es kein Secret, das das iPhone anbieten
/// könnte — `loadSecret` wird für solche Deskriptoren erst gar nicht sinnvoll aufrufbar.
@Test func availableSecretsIgnoresDescriptorsWithoutCredentialRef() {
    let a = UUID()
    let descriptors = [PairingSourceDescriptor(sourceID: a, credentialRef: nil)]
    let available = PairingInventory.availableSecrets(descriptors: descriptors) { _ in Data("x".utf8) }
    #expect(available.isEmpty)
}

/// Unbekannt-Fall: Die Payload enthält eine `sourceID`, die auf dieser Apple TV keiner lokalen
/// Quelle entspricht (z. B. Race zwischen Kopplung und CloudKit-Sync-Löschung). Sie darf nicht
/// gespeichert werden, da kein `credentialRef` zum Ablegen existiert.
@Test func storableEntriesSkipsPayloadEntriesForUnknownSourceIDs() {
    let known = UUID(); let unknown = UUID(); let refKnown = UUID()
    let payload = PairingPayload(secretsBySourceID: [
        known: Data("secret".utf8),
        unknown: Data("orphan".utf8)
    ])
    let descriptors = [PairingSourceDescriptor(sourceID: known, credentialRef: refKnown)]
    // `needed` enthält beide — der Ausschluss von `unknown` muss hier am fehlenden Deskriptor
    // liegen, nicht am neuen `needed`-Filter (der wird separat unten getestet).
    let entries = PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: [known, unknown])
    #expect(entries.count == 1)
    #expect(entries[0].sourceID == known)
    #expect(entries[0].credentialRef == refKnown)
}

/// Die `sourceID` ist bekannt, aber ihr Deskriptor hat keinen `credentialRef` — laut
/// `neededSourceIDs` kann diese Quelle nie als „benötigt" gemeldet worden sein, ein empfangener
/// Payload-Eintrag dafür ist also unerwartet und wird sicherheitshalber verworfen statt zu crashen.
@Test func storableEntriesSkipsDescriptorsWithoutCredentialRef() {
    let a = UUID()
    let payload = PairingPayload(secretsBySourceID: [a: Data("secret".utf8)])
    let descriptors = [PairingSourceDescriptor(sourceID: a, credentialRef: nil)]
    let entries = PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: [a])
    #expect(entries.isEmpty)
}

/// M1: `Source.id` ist ohne `@Attribute(.unique)` (Architecture-Regel 5, additive CloudKit-Sync-
/// Schemas) strukturell NICHT garantiert eindeutig — z. B. kurzzeitig während eines laufenden
/// Merges zweier Geräte. Vorher trapte `Dictionary(uniqueKeysWithValues:)` bei so einem Duplikat;
/// `storableEntries` muss stattdessen deterministisch den ERSTEN Treffer wählen statt zu crashen.
@Test func storableEntriesHandlesDuplicateSourceIDsWithoutTrapping() {
    let shared = UUID(); let refA = UUID(); let refB = UUID()
    let payload = PairingPayload(secretsBySourceID: [shared: Data("secret".utf8)])
    let descriptors = [
        PairingSourceDescriptor(sourceID: shared, credentialRef: refA),
        PairingSourceDescriptor(sourceID: shared, credentialRef: refB)
    ]
    let entries = PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: [shared])
    #expect(entries.count == 1)
    #expect(entries[0].sourceID == shared)
    #expect(entries[0].credentialRef == refA)
}

/// B-520, Defense-in-Depth: „Reject secrets that were not requested". Ein
/// fehlerhaftes/manipuliertes iPhone könnte der Payload eine `sourceID` beilegen, die diese TV-
/// Sitzung NIE als `needed` angefordert hat (z. B. für eine Quelle, die lokal bereits ein Secret
/// hat). Ohne diesen Filter hätte `CredentialPairingStore.store` sie trotzdem geschrieben — die
/// `needed`-Klassifikation in `PairingTransferClassifier` hätte das erst NACH dem Keychain-Write in
/// der UI sichtbar gemacht. `storableEntries` muss so einen Eintrag komplett verwerfen, BEVOR er den
/// Aufrufer überhaupt erreicht, während angeforderte Einträge normal durchgereicht werden.
@Test func storableEntriesRejectsSourceIDsOutsideNeeded() {
    let requested = UUID(); let unrequested = UUID()
    let refRequested = UUID(); let refUnrequested = UUID()
    let payload = PairingPayload(secretsBySourceID: [
        requested: Data("secret".utf8),
        unrequested: Data("not-requested".utf8)
    ])
    let descriptors = [
        PairingSourceDescriptor(sourceID: requested, credentialRef: refRequested),
        PairingSourceDescriptor(sourceID: unrequested, credentialRef: refUnrequested)
    ]
    let entries = PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: [requested])
    #expect(entries.count == 1)
    #expect(entries[0].sourceID == requested)
    #expect(entries[0].credentialRef == refRequested)
    #expect(entries[0].secret == Data("secret".utf8))
}

/// B-520, STRUKTURELL: Regressionstest für den eigentlichen Kernfall. Zwei
/// `sourceID`s teilen sich dieselbe `credentialRef` (laut Architecture-Regel 5 ohne
/// `@Attribute(.unique)` strukturell möglich, z. B. transient während eines laufenden Merges
/// zweier Geräte), beide sind `needed` und beide liegen in der Payload. Vor dem Fix rekonstruierte
/// `CredentialPairingStore.store` die gespeicherte `sourceID` über ein `[credentialRef: sourceID]`-
/// Rückwärts-Dictionary — bei geteilter `credentialRef` kollabierte das auf die ERSTE `sourceID`:
/// beide erfolgreichen Keychain-Schreibvorgänge wurden derselben `sourceID` zugeschrieben, die
/// zweite Quelle erschien trotz erfolgreich geschriebenem Secret als „fehlend".
///
/// Dieser Test belegt die STRUKTURELLE Behebung rein in `PairingInventory`/`PairingReportBuilder`
/// (ohne Keychain/SwiftData): `storableEntries` liefert die `sourceID` jetzt direkt in jedem
/// Eintrag mit — ein Rückwärts-Lookup ist gar nicht mehr nötig. Die Schreibschleife aus
/// `CredentialPairingStore.store` wird hier nachgebildet, indem `entry.sourceID` (statt einer
/// credentialRef→sourceID-Map) direkt in die per-`sourceID`-Schreibergebnisse übernommen wird.
@Test func storableEntriesPreservesBothSourceIDsSharingCredentialRef() {
    let sourceA = UUID(); let sourceB = UUID(); let sharedRef = UUID()
    let payload = PairingPayload(secretsBySourceID: [
        sourceA: Data("secretA".utf8),
        sourceB: Data("secretB".utf8)
    ])
    let descriptors = [
        PairingSourceDescriptor(sourceID: sourceA, credentialRef: sharedRef),
        PairingSourceDescriptor(sourceID: sourceB, credentialRef: sharedRef)
    ]
    let entries = PairingInventory.storableEntries(
        payload: payload, descriptors: descriptors, needed: [sourceA, sourceB]
    )
    #expect(entries.count == 2)
    #expect(Set(entries.map(\.sourceID)) == Set([sourceA, sourceB]))
    #expect(entries.allSatisfy { $0.credentialRef == sharedRef })

    // Bildet `CredentialPairingStore.store` nach: jeder Eintrag wird (erfolgreich) geschrieben, die
    // `sourceID` kommt jetzt direkt aus dem Eintrag — kein Rückwärts-Lookup, der beide auf denselben
    // Treffer kollabieren könnte.
    let writeResults = Dictionary(uniqueKeysWithValues: entries.map { ($0.sourceID, true) })
    let sentSourceIDs = PairingInventory.sentSourceIDs(payload: payload, needed: [sourceA, sourceB])
    let report = PairingReportBuilder.build(
        needed: [sourceA, sourceB], sentSourceIDs: sentSourceIDs, writeResults: writeResults
    )
    #expect(report.category == .allStored)
    // BEIDE sourceIDs müssen als gespeichert gemeldet werden — nicht die zweite fälschlich als
    // fehlend, weil sie auf die erste kollabiert wurde.
    #expect(Set(report.storedSourceIDs) == Set([sourceA, sourceB]))
}

/// F7-Baustein: `sentSourceIDs` ist die Schnittmenge aus `needed` und den tatsächlich in der
/// Payload angekommenen `sourceID`s — unabhängig davon, ob dafür (noch) ein `credentialRef`
/// existiert. Eine `sourceID`, die zwar in der Payload liegt, aber nicht `needed` war, zählt nicht
/// als „gesendet" für DIESE Sitzung; eine benötigte, aber nicht gesendete `sourceID` fehlt.
@Test func sentSourceIDsIsIntersectionOfPayloadAndNeeded() {
    let a = UUID(); let b = UUID(); let c = UUID()
    let payload = PairingPayload(secretsBySourceID: [a: Data("x".utf8), c: Data("y".utf8)])
    let sent = PairingInventory.sentSourceIDs(payload: payload, needed: [a, b])
    #expect(sent == Set([a]))
}

// MARK: - Autoritativer Ref bei Duplikat-`sourceID`s (B-520, strukturell)
//
// Bei Duplikat-`sourceID`s muss der ERSTE Deskriptor mit nicht-nilem
// `credentialRef` in JEDER Funktion (`neededSourceIDs`, `availableSecrets`, `storableEntries`)
// gleichermaßen als autoritativ gelten — sonst befragt z. B. `neededSourceIDs` einen anderen Ref
// als `availableSecrets` anbietet, und iPhone/TV landen bei unterschiedlichen `credentialRef`s
// derselben Quelle.

/// Kernfall 1 (`neededSourceIDs`, vor dem Fix Zeile 52): `seen` wurde erst NACH dem
/// Keychain-Guard gesetzt. Hat der ERSTE Duplikat-Deskriptor (`refA`) bereits ein lesbares Secret,
/// wurde `a` vorher NIE in `seen` vermerkt — der zweite Duplikat-Deskriptor (`refB`, ohne Secret)
/// wurde dadurch fälschlich als „benötigt" gemeldet, obwohl der autoritative Ref (`refA`) längst
/// versorgt ist. MUSS auf dem IST-Stand (vor dem Fix) ROT sein.
@Test func neededSourceIDsIgnoresLaterDuplicateWhenFirstAuthoritativeRefHasSecret() {
    let a = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let secrets: [UUID: Data] = [refA: Data("present".utf8)]
    let needed = PairingInventory.neededSourceIDs(descriptors: descriptors) { secrets[$0] }
    #expect(needed.isEmpty)
}

/// Gegenrichtung zum vorigen Test: der autoritative Ref (`refA`, erster Duplikat-Deskriptor) hat
/// KEIN Secret — `a` muss als „benötigt" gemeldet werden, unabhängig davon, dass der (nicht
/// autoritative) zweite Duplikat-Deskriptor (`refB`) ein lesbares Secret hätte.
@Test func neededSourceIDsReportsNeededWhenFirstAuthoritativeRefHasNoSecret() {
    let a = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let secrets: [UUID: Data] = [refB: Data("present".utf8)]
    let needed = PairingInventory.neededSourceIDs(descriptors: descriptors) { secrets[$0] }
    #expect(needed == [a])
}

/// Unterscheidet die naive Lösung („seen VOR dem Keychain-/Ref-Guard setzen") von der
/// korrekten Lösung: ein nil-Ref-Deskriptor darf einen SPÄTEREN Duplikat-Deskriptor mit Ref nie
/// blockieren. `storableEntries` filtert nil-Refs bereits VOR dem Dedupe (`compactMap`) — bei
/// `[(a, nil), (a, refB)]` ist dort schon `refB` autoritativ. Würde man den
/// nil-Ref-Deskriptor bereits in die Dedupe-Menge aufnehmen, würde `a` hier nie als „benötigt"
/// gemeldet, obwohl `storableEntries` einen speicherbaren Ref kennt.
@Test func neededSourceIDsNilRefDoesNotBlockLaterDuplicateWithRef() {
    let a = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: nil),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let needed = PairingInventory.neededSourceIDs(descriptors: descriptors) { _ in nil }
    #expect(needed == [a])
}

/// Kernfall 2 (`availableSecrets`, vor dem Fix Zeile 66): `result[sourceID] = secret` ließ
/// bei Duplikat-Deskriptoren den LETZTEN Treffer gewinnen — entgegengesetzt zu `storableEntries`s
/// Erster-gewinnt. Hier haben `refA` und `refB` UNTERSCHIEDLICHE Daten; nur `refA`s Daten (erster
/// Deskriptor mit Ref) dürfen ins Ergebnis, sonst würde das iPhone dem TV das falsche Secret
/// anbieten. MUSS auf dem IST-Stand (vor dem Fix) ROT sein.
@Test func availableSecretsUsesFirstAuthoritativeRefOnDivergentDuplicates() {
    let a = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let secrets: [UUID: Data] = [refA: Data("fromRefA".utf8), refB: Data("fromRefB".utf8)]
    let available = PairingInventory.availableSecrets(descriptors: descriptors) { secrets[$0] }
    #expect(available == [a: Data("fromRefA".utf8)])
}

/// Bewusst konservativ: ist der autoritative Ref (`refA`) nicht lesbar, zählt NICHT der (nicht
/// autoritative) zweite Duplikat-Deskriptor (`refB`), selbst wenn dessen Secret lesbar wäre —
/// `availableSecrets` bietet für `a` dann gar nichts an, statt versehentlich das falsche Secret zu
/// senden.
@Test func availableSecretsOmitsSourceWhenAuthoritativeRefUnreadableEvenIfDuplicateReadable() {
    let a = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let secrets: [UUID: Data] = [refB: Data("fromRefB".utf8)]
    let available = PairingInventory.availableSecrets(descriptors: descriptors) { secrets[$0] }
    #expect(available.isEmpty)
}

/// Cross-Funktions-Konsistenz-Invariante (B-520): eine gemischte
/// Deskriptor-Tabelle mit (a) einem nil-Ref-ERSTEN Deskriptor, (b) divergenten Duplikaten, (c) einer
/// über zwei `sourceID`s GETEILTEN `credentialRef` und (d) einer gewöhnlichen Einzelquelle. Secrets
/// werden als `Data(ref.uuidString.utf8)` kodiert, damit der Test unmittelbar sieht, WELCHER Ref pro
/// `sourceID` benutzt wurde. Behauptet: `neededSourceIDs` (leere Keychain) und `availableSecrets`
/// (volle Keychain) landen für jede `sourceID` konsistent beim selben autoritativen Ref wie
/// `storableEntries`.
@Test func crossFunctionConsistencyUsesSameAuthoritativeRefEverywhere() {
    let nilFirst = UUID(); let nilFirstRef = UUID()
    let divergent = UUID(); let divergentRefA = UUID(); let divergentRefB = UUID()
    let sharedRefID = UUID(); let sourceX = UUID(); let sourceY = UUID()
    let single = UUID(); let singleRef = UUID()

    let descriptors = [
        PairingSourceDescriptor(sourceID: nilFirst, credentialRef: nil),
        PairingSourceDescriptor(sourceID: nilFirst, credentialRef: nilFirstRef),
        PairingSourceDescriptor(sourceID: divergent, credentialRef: divergentRefA),
        PairingSourceDescriptor(sourceID: divergent, credentialRef: divergentRefB),
        PairingSourceDescriptor(sourceID: sourceX, credentialRef: sharedRefID),
        PairingSourceDescriptor(sourceID: sourceY, credentialRef: sharedRefID),
        PairingSourceDescriptor(sourceID: single, credentialRef: singleRef)
    ]
    let allSourceIDs = [nilFirst, divergent, sourceX, sourceY, single]

    // (a) leere Keychain: `neededSourceIDs` und die Quellmenge von `storableEntries` (Voll-Payload,
    // alle `needed`) müssen dieselben `sourceID`s treffen.
    let neededEmpty = PairingInventory.neededSourceIDs(descriptors: descriptors) { _ in nil }
    let fullPayload = PairingPayload(
        secretsBySourceID: Dictionary(uniqueKeysWithValues: allSourceIDs.map { ($0, Data("x".utf8)) })
    )
    let storable = PairingInventory.storableEntries(
        payload: fullPayload, descriptors: descriptors, needed: allSourceIDs
    )
    #expect(Set(neededEmpty) == Set(storable.map(\.sourceID)))

    // (b) volle Keychain (jeder Ref liefert `Data(ref.uuidString.utf8)`): `availableSecrets[id]` muss
    // für jede `sourceID` mit dem Secret DES `credentialRef` übereinstimmen, den `storableEntries`
    // für dieselbe `sourceID` verwendet.
    func loadSecret(_ ref: UUID) -> Data? { Data(ref.uuidString.utf8) }
    let available = PairingInventory.availableSecrets(descriptors: descriptors, loadSecret: loadSecret)
    let refBySourceID = Dictionary(uniqueKeysWithValues: storable.map { ($0.sourceID, $0.credentialRef) })
    for sourceID in allSourceIDs {
        let entryRef = refBySourceID[sourceID]
        #expect(entryRef != nil)
        if let entryRef {
            #expect(available[sourceID] == Data(entryRef.uuidString.utf8))
        }
    }
}

// MARK: - Direkte Helper-Tests (optional, Nr. 7): `authoritativeRefs` isoliert

/// Reihenfolge: `authoritativeRefs` erhält die Eingabe-Reihenfolge der `sourceID`s (nicht sortiert),
/// je EIN Eintrag pro `sourceID` mit ihrem ersten nicht-nilen `credentialRef`.
@Test func authoritativeRefsPreservesFirstOccurrenceOrder() {
    let a = UUID(); let b = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: b, credentialRef: refB),
        PairingSourceDescriptor(sourceID: a, credentialRef: refA)
    ]
    let refs = PairingInventory.authoritativeRefs(descriptors)
    #expect(refs.map(\.sourceID) == [b, a])
    #expect(refs.map(\.credentialRef) == [refB, refA])
}

/// nil-Refs werden übersprungen, OHNE dass sie den Dedupe für eine spätere `sourceID`-Duplikat-
/// Zeile mit Ref blockieren (siehe ausführliche Doku am Helper).
@Test func authoritativeRefsSkipsNilRefsWithoutBlockingDedupe() {
    let a = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: nil),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let refs = PairingInventory.authoritativeRefs(descriptors)
    #expect(refs.count == 1)
    #expect(refs[0].sourceID == a)
    #expect(refs[0].credentialRef == refB)
}

/// Dedupe: bei mehreren Deskriptoren MIT Ref für dieselbe `sourceID` gewinnt der ERSTE.
@Test func authoritativeRefsDeduplicatesFirstRefWins() {
    let a = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: refA),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB)
    ]
    let refs = PairingInventory.authoritativeRefs(descriptors)
    #expect(refs.count == 1)
    #expect(refs[0].credentialRef == refA)
}

@Test func storableEntriesPreservesTargetKindFromAuthoritativeDescriptor() {
    let a = UUID(); let refA = UUID(); let refB = UUID()
    let descriptors = [
        PairingSourceDescriptor(sourceID: a, credentialRef: nil, kind: .xtreamPlaylist),
        PairingSourceDescriptor(sourceID: a, credentialRef: refA, kind: .m3uPlaylist),
        PairingSourceDescriptor(sourceID: a, credentialRef: refB, kind: .xtreamPlaylist)
    ]
    let payload = PairingPayload(secretsBySourceID: [a: Data("https://example.test/p.m3u".utf8)])
    let entries = PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: [a])
    #expect(entries.count == 1)
    #expect(entries[0].credentialRef == refA)
    #expect(entries[0].kind == .m3uPlaylist)
}
