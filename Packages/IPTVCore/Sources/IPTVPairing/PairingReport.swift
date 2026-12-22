import Foundation

/// EIN Report pro Kopplungs-Empfang (B-520, strukturell). Ersetzt
/// `PairingStoreOutcome` + `PairingStoreClassifier` + `PairingTransferOutcome` +
/// `PairingTransferClassifier`: vorher wurde das Ergebnis über ZWEI gestapelte Klassifikatoren
/// plus freie UI-Arithmetik (`storedCount + failedCount + missingCount`) rekonstruiert — das hat in
/// Folge vier Fehler produziert, weil jede neue Fallunterscheidung an mehreren Stellen
/// gleichzeitig nachgezogen werden musste. `PairingReport` hält stattdessen für jeden
/// dedupliziertem `needed`-`sourceID` GENAU EINE `Disposition`; Kategorie, alle Zählwerte und die
/// Import-Liste sind rein ABGELEITETE Eigenschaften, nirgendwo mehr frei addiert.
///
/// Invariante: `storedCount + alreadyPresentCount + storeFailedCount + undeliverableCount +
/// notSentCount == Set(neededSourceIDs).count` — jede benötigte `sourceID` bekommt über
/// `PairingReportBuilder.build` exakt eine Disposition zugewiesen, keine wird ausgelassen oder
/// doppelt gezählt.
public struct PairingReport: Sendable, Equatable {
    /// Schicksal EINER benötigten `sourceID` dieser Sitzung.
    public enum Disposition: Sendable, Equatable {
        /// Erfolgreich in die Keychain geschrieben.
        case stored
        /// B-905 PR 8 (A30): Adresse lag zum Schreibzeitpunkt bereits lokal vor (z. B. während der
        /// offenen Sitzung von Hand eingetragen oder nachgezogen) — bewusst nicht überschrieben.
        case alreadyPresent
        /// Vom iPhone gesendet, ein schreibbarer Deskriptor lag zum Schreib-Zeitpunkt vor — der
        /// eigentliche Keychain-Write ist aber fehlgeschlagen.
        case storeFailed
        /// F7: vom iPhone gesendet, aber zum Schreib-Zeitpunkt kein schreibbarer Deskriptor
        /// (`credentialRef`) mehr vorhanden — z. B. weil die zugehörige `Source` zwischen
        /// Sitzungsbeginn und Empfang per CloudKit-Sync verschwunden ist. `PairingInventory.
        /// storableEntries` verwirft so einen Eintrag bereits VOR jedem Schreibversuch (kein
        /// `credentialRef`-Mapping gefunden). Anders als `.notSent`: das iPhone HAT geliefert, nur
        /// die Apple TV konnte es nicht mehr ablegen.
        case undeliverable
        /// Vom iPhone nie gesendet — `SenderCoordinator` sendet nur die Schnittmenge aus benötigten
        /// und lokal auf dem iPhone verfügbaren Secrets (`PairingSelection.secretsToSend`).
        case notSent
    }

    /// Aus den Dispositionen ABGELEITETE Gesamtkategorie — nie separat gepflegt.
    public enum Category: Sendable, Equatable {
        /// Diese Sitzung hat von vornherein nichts benötigt (`neededSourceIDs` war leer).
        case nothingNeeded
        /// Jede benötigte `sourceID` wurde gespeichert.
        case allStored
        /// Mindestens eine wurde gespeichert, mindestens eine nicht.
        case partial
        /// Keine einzige benötigte `sourceID` wurde gespeichert.
        case allFailed
    }

    /// Dedupliziertes `needed` in Erster-mit-`credentialRef`-gewinnt-Reihenfolge (F3) — KONSISTENT zu
    /// `storableEntries`s `uniquingKeysWith: { first, _ in first }` (siehe `PairingInventory.
    /// authoritativeRefs`). Zählungen und Anzeige-Reihenfolge hängen beide hieran, nie an der rohen
    /// (potenziell duplikatbehafteten) Eingabe.
    public let neededSourceIDs: [UUID]
    /// Genau ein Eintrag je `sourceID` aus `neededSourceIDs`.
    public let dispositions: [UUID: Disposition]

    public init(neededSourceIDs: [UUID], dispositions: [UUID: Disposition]) {
        self.neededSourceIDs = neededSourceIDs
        self.dispositions = dispositions
    }

    /// Import-Liste (F8-Kontext): exakt die erfolgreich gespeicherten `sourceID`s, in
    /// `neededSourceIDs`-Reihenfolge — nie separat mitgeführt, damit sie nie von den Zählwerten
    /// abweichen kann.
    public var storedSourceIDs: [UUID] {
        neededSourceIDs.filter { dispositions[$0] == .stored }
    }

    public var storedCount: Int { count(matching: .stored) }
    public var alreadyPresentCount: Int { count(matching: .alreadyPresent) }
    public var storeFailedCount: Int { count(matching: .storeFailed) }
    public var undeliverableCount: Int { count(matching: .undeliverable) }
    public var notSentCount: Int { count(matching: .notSent) }

    private func count(matching disposition: Disposition) -> Int {
        neededSourceIDs.reduce(0) { $0 + (dispositions[$1] == disposition ? 1 : 0) }
    }

    /// F1: ersetzt den bisherigen `.allFailed`-Zweig, der die Aufschlüsselung verschluckte — die
    /// Kategorie ist rein aus den Zählwerten abgeleitet, die Aufschlüsselung (`storeFailedCount`/
    /// `undeliverableCount`/`notSentCount`) bleibt in JEDER Kategorie über den Report zugänglich,
    /// auch wenn `storedCount == 0` ist. `.alreadyPresent` (A30) zählt als ohne Fehler erledigt.
    public var category: Category {
        guard !neededSourceIDs.isEmpty else { return .nothingNeeded }
        let resolvedCount = storedCount + alreadyPresentCount
        if resolvedCount == neededSourceIDs.count { return .allStored }
        if resolvedCount == 0 { return .allFailed }
        return .partial
    }
}

/// Reine Report-Konstruktion ohne I/O — komplett ohne Keychain/SwiftData unit-testbar (wie die
/// ersetzten `PairingStoreClassifier`/`PairingTransferClassifier`).
public enum PairingReportBuilder {
    /// Baut den `PairingReport` aus drei reinen Eingaben:
    /// - `needed`: die von dieser Sitzung angeforderten `sourceID`s (roh, wird HIER dedupliziert —
    ///   F3: Duplikat-Deskriptoren dürfen die Zählung nie aufblähen, egal ob der Aufrufer bereits
    ///   selbst dedupliziert hat).
    /// - `sentSourceIDs`: welche `needed`-`sourceID`s tatsächlich in der Payload ankamen (siehe
    ///   `PairingInventory.sentSourceIDs`) — UNABHÄNGIG davon, ob dafür noch ein schreibbarer
    ///   Deskriptor existierte.
    /// - `writeResults`: per-`sourceID`-Ergebnis jedes TATSÄCHLICHEN Keychain-Schreibversuchs
    ///   (`true` = gespeichert, `false` = fehlgeschlagen). Dessen Schlüsselmenge ist strukturell eine
    ///   Teilmenge von `sentSourceIDs` — nur Einträge, für die `PairingInventory.storableEntries`
    ///   noch einen `credentialRef` fand, erreichen überhaupt einen Schreibversuch.
    ///
    /// Für jede dedupliziertem `needed`-`sourceID` gilt genau einer der drei Fälle:
    /// 1. in `writeResults` → `.stored`/`.storeFailed`.
    /// 2. sonst, aber in `sentSourceIDs` → `.undeliverable` (F7: gesendet, aber beim Schreiben kein
    ///    Deskriptor mehr vorhanden — von `storableEntries` schon vorher verworfen).
    /// 3. sonst → `.notSent`.
    public static func build(
        needed: [UUID],
        sentSourceIDs: Set<UUID>,
        writeResults: [UUID: Bool],
        alreadyPresentIDs: Set<UUID> = []
    ) -> PairingReport {
        var seen = Set<UUID>()
        let dedupedNeeded = needed.filter { seen.insert($0).inserted }

        var dispositions: [UUID: PairingReport.Disposition] = [:]
        dispositions.reserveCapacity(dedupedNeeded.count)
        for sourceID in dedupedNeeded {
            if let stored = writeResults[sourceID] {
                dispositions[sourceID] = stored ? .stored : .storeFailed
            } else if alreadyPresentIDs.contains(sourceID) {
                dispositions[sourceID] = .alreadyPresent
            } else if sentSourceIDs.contains(sourceID) {
                dispositions[sourceID] = .undeliverable
            } else {
                dispositions[sourceID] = .notSent
            }
        }
        return PairingReport(neededSourceIDs: dedupedNeeded, dispositions: dispositions)
    }
}
