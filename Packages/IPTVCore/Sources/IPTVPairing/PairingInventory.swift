import Foundation

/// Art des Ziels einer Kopplung (B-905 PR 8, Plan §7.5): Die Empfangsseite bestimmt die
/// erwartete Form des empfangenen Geheimnisses immer aus dem Ziel, nie aus den empfangenen Bytes.
public enum PairingTargetKind: Sendable, Equatable {
    case m3uPlaylist
    case xtreamPlaylist
    case epgSource
}

/// Schlanker, IPTVSync-freier Blick auf eine `Source` für die Pairing-Zuordnung (W4): der
/// eigentliche `SourceRepository` bietet keine „alle Quellen"-Abfrage, und `IPTVPairing` darf
/// `IPTVSync` ohnehin nicht importieren (Modul-Grenze, Task 1). Views bauen diesen Descriptor aus
/// ihrem eigenen `@Query`-Treffer (`Source` → `SourceSnapshot` → `PairingSourceDescriptor`).
public struct PairingSourceDescriptor: Sendable, Equatable {
    public let sourceID: UUID
    public let credentialRef: UUID?
    public let kind: PairingTargetKind?
    public init(sourceID: UUID, credentialRef: UUID?, kind: PairingTargetKind? = nil) {
        self.sourceID = sourceID
        self.credentialRef = credentialRef
        self.kind = kind
    }
}

/// Ergebnis-Eintrag von `PairingInventory.storableEntries` (strukturell): eigener Typ
/// statt anonymes Tupel, damit die `sourceID` NEBEN `credentialRef`/`secret` durchgereicht werden
/// kann, ohne SwiftLints `large_tuple`-Grenze (max. 2 Members) zu reißen. Siehe Doku bei
/// `storableEntries`, warum die `sourceID` hier mitreisen muss statt später aus der `credentialRef`
/// zurückrekonstruiert zu werden.
public struct PairingStorableEntry: Sendable, Equatable {
    public let sourceID: UUID
    public let credentialRef: UUID
    public let secret: Data
    public let kind: PairingTargetKind?
    public init(sourceID: UUID, credentialRef: UUID, secret: Data, kind: PairingTargetKind? = nil) {
        self.sourceID = sourceID
        self.credentialRef = credentialRef
        self.secret = secret
        self.kind = kind
    }
}

/// Reine Zuordnungslogik zwischen `Source`-Bestand und vorhandenen/benötigten Secrets — komplett
/// unit-testbar ohne Keychain: der Aufrufer reicht `loadSecret` als Closure rein (auf dem Gerät
/// `KeychainCredentialStore().load`, im Test ein Dictionary-Lookup).
public enum PairingInventory {
    /// Zentraler Helper (B-520, STRUKTURELL): bestimmt für
    /// jede `sourceID` den EINEN autoritativen `credentialRef`, den alle drei Funktionen dieses Typs
    /// (`neededSourceIDs`, `availableSecrets`, `storableEntries`) gleichermaßen zugrunde legen müssen.
    ///
    /// Invariante (wörtlich): Für eine gegebene `sourceID` ist der ERSTE Deskriptor mit nicht-nilem
    /// `credentialRef` autoritativ. Sein `credentialRef` bestimmt allein: (a) ob die Quelle als
    /// benötigt gilt (Keychain-Check NUR gegen diesen einen Ref), (b) welches Secret das iPhone
    /// lädt/anbietet, (c) unter welchem Ref die Apple TV ein empfangenes Secret speichert. Der
    /// Keychain-Zustand beeinflusst NIE, welcher Ref autoritativ ist — nur, was mit ihm geschieht.
    /// Deskriptoren ohne `credentialRef` sind für die Kopplung unsichtbar und blockieren keinen
    /// späteren Duplikat mit Ref.
    ///
    /// Reihenfolge ist bewusst „nil-Ref überspringen → deduplizieren → (später, beim Aufrufer)
    /// Keychain prüfen": `storableEntries` filtert nil-Refs per `compactMap` VOR dem Dedupe — bei
    /// `[(A, nil), (A, refB)]` ist dort bereits `refB` autoritativ. Würde man („seen vor dem
    /// Keychain-/Ref-Guard setzen") vor dem Ref-Guard deduplizieren,
    /// blockierte der nil-Ref-Deskriptor die `sourceID`, und die Quelle würde nie gemeldet, obwohl
    /// `storableEntries` einen speicherbaren Ref kennt — eine NEUE Inkonsistenz zwischen den
    /// Funktionen. Das `guard credentialRef` VOR dem `seen.insert` hier stellt sicher, dass nur
    /// Deskriptoren MIT Ref über den Dedupe entscheiden.
    ///
    /// Akzeptiertes TOCTOU-Restrisiko: zwei Deskriptoren derselben `sourceID` mit identischem
    /// `createdAt` (der Sortierschlüssel der aufrufenden `@Query`) UND einer erneuten Evaluation der
    /// Deskriptor-Liste zwischen Sitzungsstart und Empfang könnten im schlimmsten Fall dazu führen,
    /// dass ein frisch empfangenes Secret unter dem ANDEREN Ref DERSELBEN Quelle abgelegt wird als
    /// zunächst als „benötigt" gemeldet — kein Sicherheitsproblem (beide Refs gehören derselben
    /// Quelle), nur eine denkbare, extrem seltene Inkonsistenz. Wird hier bewusst nicht behoben.
    struct AuthoritativeEntry: Sendable, Equatable {
        let sourceID: UUID
        let credentialRef: UUID
        let kind: PairingTargetKind?
    }

    static func authoritativeRefs(
        _ descriptors: [PairingSourceDescriptor]
    ) -> [AuthoritativeEntry] {
        var seen = Set<UUID>()
        var result: [AuthoritativeEntry] = []
        for descriptor in descriptors {
            guard let ref = descriptor.credentialRef else { continue }
            guard seen.insert(descriptor.sourceID).inserted else { continue }
            result.append(AuthoritativeEntry(sourceID: descriptor.sourceID, credentialRef: ref, kind: descriptor.kind))
        }
        return result
    }

    /// TV-Seite: Quellen mit `credentialRef`, für die aber lokal (noch) kein Secret in der Keychain
    /// liegt (B-517: tvOS synct App-Keychain-Items nie über iCloud).
    ///
    /// F3-Fix (B-520): dedupliziert nach `sourceID` über
    /// `authoritativeRefs` — Erster-mit-`credentialRef`-gewinnt, KONSISTENT zu `storableEntries`s
    /// `uniquingKeysWith: { first, _ in first }`. Zwei gesyncte `Source`-Zeilen können laut
    /// Architecture-Regel 5 (kein `@Attribute(.unique)`, additive CloudKit-Schemas) strukturell
    /// dieselbe `sourceID` tragen (z. B. transient während eines laufenden Merges zweier Geräte) —
    /// ohne diese Deduplizierung würde so ein Duplikat-Deskriptor dieselbe „benötigte" Quelle
    /// zweimal in `needed` melden und jede spätere Zählung (Report, `.need`-Nachricht an das iPhone)
    /// künstlich aufblähen. Der Keychain-Check läuft NUR gegen den EINEN autoritativen Ref pro
    /// `sourceID` (strukturell): vorher wurde `seen` erst NACH dem Keychain-Guard
    /// gesetzt, wodurch ein Duplikat-Deskriptor mit bereits vorhandenem Secret die `sourceID` nie in
    /// `seen` vermerkte — ein späterer Duplikat OHNE Secret wurde dadurch fälschlich als „benötigt"
    /// gezählt, obwohl der autoritative Ref längst versorgt war.
    public static func neededSourceIDs(
        descriptors: [PairingSourceDescriptor], loadSecret: (UUID) -> Data?
    ) -> [UUID] {
        authoritativeRefs(descriptors)
            .filter { loadSecret($0.credentialRef) == nil }
            .map(\.sourceID)
    }

    /// iPhone-Seite: alle Quellen, für die lokal tatsächlich ein Secret lesbar ist.
    ///
    /// B-520, strukturell: iteriert über `authoritativeRefs` statt über die rohen
    /// Deskriptoren — vorher gewann bei Duplikat-`sourceID`s der LETZTE Deskriptor
    /// (`result[sourceID] = secret` überschreibt), entgegengesetzt zu `storableEntries`s
    /// Erster-mit-`credentialRef`-gewinnt. Ein iPhone hätte so das Secret der einen Zeile angeboten,
    /// während die Apple TV ein empfangenes Secret unter der `credentialRef` der ANDEREN Zeile
    /// abgelegt hätte. Ist der autoritative Ref nicht lesbar, wird die Quelle bewusst NICHT über
    /// einen anderen (nicht autoritativen) Duplikat-Ref angeboten — konservativ, siehe
    /// `authoritativeRefs`-Doku.
    public static func availableSecrets(
        descriptors: [PairingSourceDescriptor], loadSecret: (UUID) -> Data?
    ) -> [UUID: Data] {
        var result: [UUID: Data] = [:]
        for entry in authoritativeRefs(descriptors) {
            guard let secret = loadSecret(entry.credentialRef) else { continue }
            result[entry.sourceID] = secret
        }
        return result
    }

    /// TV-Seite nach Empfang: übersetzt die per `sourceID` verschlüsselt angekommene `PairingPayload`
    /// zurück in `credentialRef`s, unter denen `AddSourceService.updateSecret` schreiben muss.
    /// Quellen ohne bekannten `credentialRef` werden übersprungen — sie können auf dieser TV gar
    /// nicht als „benötigt" gemeldet worden sein (siehe `neededSourceIDs`).
    ///
    /// B-520, Defense-in-Depth: `needed` sind die `sourceID`s, die DIESE Sitzung
    /// tatsächlich angefordert hat (`neededSourceIDs(descriptors:loadSecret:)` zu Sitzungsbeginn).
    /// Ein Payload-Eintrag, dessen `sourceID` NICHT in `needed` liegt, wird hier verworfen und taucht
    /// nie in der Rückgabe auf — der Aufrufer (`CredentialPairingStore.store`) ruft `updateSecret`
    /// ausschließlich für die zurückgegebenen Einträge auf, ein nicht angefordertes Secret wird also
    /// gar nicht erst in die Keychain geschrieben. Vorher baute diese Funktion Einträge aus ALLEN
    /// aktuellen Deskriptoren, unabhängig von `needed` — ein fehlerhaftes/manipuliertes iPhone hätte
    /// so Zugangsdaten für nie angeforderte Quellen (die lokal schon ein Secret hatten) überschreiben
    /// können; die spätere `needed`-Klassifikation in `PairingTransferClassifier` ändert nur die
    /// UI-Anzeige NACH dem Schreiben, zu spät für diesen Fall.
    ///
    /// B-520, strukturell: der Eintrag trägt die `sourceID` jetzt SELBST mit, statt
    /// dass der Aufrufer sie später aus der `credentialRef` zurückrekonstruiert. Grund: zwei gesyncte
    /// `Source`-Zeilen können laut Architecture-Regel 5 (kein `@Attribute(.unique)`, additive
    /// CloudKit-Schemas) transient dieselbe `credentialRef` teilen. Eine Rückwärts-Suche
    /// `credentialRef → sourceID` (z. B. ein `[credentialRef: sourceID]`-Dictionary beim Aufrufer)
    /// kollabiert in diesem Fall zwangsläufig auf EINEN Treffer — beide erfolgreichen Schreibvorgänge
    /// würden dann derselben (ersten) `sourceID` zugeschrieben, die zweite Quelle erschiene trotz
    /// erfolgreich geschriebenem Secret als „fehlend". Da die `sourceID` hier (aus `payload.
    /// secretsBySourceID`) ohnehin bekannt ist, reichen wir sie einfach durch — kein Rückwärts-Lookup
    /// nötig, keine Kollisionsmöglichkeit mehr.
    public static func storableEntries(
        payload: PairingPayload, descriptors: [PairingSourceDescriptor], needed: [UUID]
    ) -> [PairingStorableEntry] {
        // B-520, strukturell: baut auf `authoritativeRefs` statt einer eigenen
        // compactMap+Dedupe-Kombination — derselbe autoritative Ref wie in `neededSourceIDs`/
        // `availableSecrets`. Das äußere `uniquingKeysWith` bleibt als Belt-and-Braces-Trap-Schutz
        // stehen (strukturell unerreichbar, da `authoritativeRefs` bereits selbst je `sourceID`
        // höchstens einen Eintrag liefert) — M1: `Dictionary(uniqueKeysWithValues:)` TRAPT bei
        // doppelten Schlüsseln, und Synced Types haben laut Architecture-Regel 5 bewusst KEIN
        // `@Attribute(.unique)` (additive CloudKit-Schemas), ein doppelter `sourceID` ist also
        // strukturell denkbar. Verhalten bitidentisch zum Vorzustand: Der Schlüssel ist die
        // `sourceID`, mehrere `sourceID`s dürfen denselben `credentialRef`-WERT teilen — das ist hier
        // explizit erlaubt (s. Doku oben).
        let entriesBySourceID = Dictionary(
            authoritativeRefs(descriptors).map { ($0.sourceID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let neededSet = Set(needed)
        return payload.secretsBySourceID.compactMap { sourceID, secret in
            guard neededSet.contains(sourceID) else { return nil }
            return entriesBySourceID[sourceID].map {
                PairingStorableEntry(sourceID: sourceID, credentialRef: $0.credentialRef, secret: secret, kind: $0.kind)
            }
        }
    }

    /// F7-Baustein (B-520): welche `needed`-`sourceID`s tatsächlich in
    /// der Payload ankamen — UNABHÄNGIG davon, ob zum Schreib-Zeitpunkt noch ein passender
    /// Deskriptor (`credentialRef`) existiert. `storableEntries` (oben) filtert zusätzlich auf einen
    /// vorhandenen Deskriptor und verwirft einen Eintrag ohne ihn still (dokumentiert dort) — diese
    /// Funktion hält die Information „wurde vom iPhone gesendet" getrennt davon fest, damit
    /// `PairingReportBuilder` zwischen `.undeliverable` (gesendet, aber Deskriptor beim Schreiben
    /// weg — z. B. weil die `Source` zwischen Sitzungsbeginn und Empfang per CloudKit-Sync
    /// verschwunden ist) und `.notSent` (vom iPhone nie gesendet) unterscheiden kann. Ohne diese
    /// Trennung wären beide Fälle für den Report ununterscheidbar, weil `storableEntries` allein
    /// keine Spur mehr davon hinterlässt, DASS ein verworfener Eintrag ursprünglich in der Payload
    /// war.
    public static func sentSourceIDs(payload: PairingPayload, needed: [UUID]) -> Set<UUID> {
        Set(needed).intersection(payload.secretsBySourceID.keys)
    }
}
