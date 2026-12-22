import Foundation
import SwiftData
import IPTVModels

/// Schreibwege der Übersicht „Inhalt" (B-906, Plan 4.3).
///
/// **Ein Vertrag für alle Schreibwege** (Einzelauge beide Richtungen, Sammelknöpfe beide Richtungen):
///
/// 1. *Bestand bereit:* Fehlen die Gruppenaggregate (Altbestand vor B-415), heilt der Weg sie wie
///    `ChannelCacheRepository.contentOverview` — **vor** dem Nutzerdaten-Tor, weil die Heilung am
///    langen Katalog-Tor hängt und die Sekundenarbeit hier nicht dahinter warten soll.
/// 2. *Verbindlicher Schreibbeginn:* Erst nach dem Warten auf `SourceWriteGate.syncedUserData` und
///    der Quellenprüfung wird der Sperrstand (`locks`) frisch ausgewertet. Danach folgt ohne
///    Unterbrechung Lesen der Gruppenzeilen (also auch die aktuelle Erwachsenen-Erkennung), die
///    Zielermittlung mit `ContentOverviewComposer` und das Schreiben.
/// 3. *Ohne gespeicherte Gruppenzeilen*: bei flüchtiger Zählung schreibt kein Weg etwas; bei bestätigt leerem
///    Katalog räumt nur das Einblenden ohne greifende Sperre veraltete Ausblendungen.
/// 4. *Unter greifender Sperre* ändert kein Weg eine Kategorie, die die Liste nicht zeigt (gesperrt
///    oder erkannt), in keiner Richtung. „Alles gesperrt" schreibt nichts.
extension HiddenGroupRepository {
    /// Blendet eine Kategorie aus oder ein. Anders als `hide`/`unhide` fasst die Übersicht einen
    /// leeren Titel und `nil` als denselben Eimer. Liefert, ob etwas geschrieben wurde.
    ///
    /// Die Freigabe (`locks`) gilt am verbindlichen Schreibbeginn, nicht beim Antippen: Wurde
    /// inzwischen wieder gesperrt oder die Kategorie als erwachsen erkannt, bleibt der Zustand
    /// unverändert — in beiden Richtungen.
    @discardableResult
    public func setHidden(
        _ hidden: Bool, key: HiddenGroupKey, locks: @Sendable () async -> ContentLockScope
    ) async throws -> Bool {
        let folded = ContentLockRules.folded(key)
        let readiness = try await prepareAggregates(sourceID: key.sourceID, kind: key.kind)
        return try await SourceWriteGate.withExclusiveAccess(sourceID: key.sourceID, on: .syncedUserData) {
            try requireSourceExists(key.sourceID, in: modelContext)
            let scope = await locks()
            guard let targets = try resolveTargets(sourceID: key.sourceID, kind: key.kind, scope: scope, readiness: readiness) else {
                return false
            }
            // Ab hier kein Suspendierungspunkt mehr bis zum Speichern.
            // Ausblenden nur für Zeilen, die die gespeicherten Gruppenzeilen kennen (nie aus flüchtigen
            // Zahlen); Einblenden räumt auch veraltete Ausblendungen — außer unter greifender Sperre.
            if scope.snapshot.isEnforcing || hidden, !targets.visibleKeys.contains(folded) { return false }
            let matches = targets.existing.filter { foldedKey($0) == folded }
            if hidden {
                guard matches.isEmpty else { return false }
                modelContext.insert(HiddenGroup(sourceID: key.sourceID, kind: key.kind, groupTitle: folded.groupTitle))
            } else {
                guard !matches.isEmpty else { return false }
                for match in matches { modelContext.delete(match) }
            }
            try modelContext.saveUnlessResetting()
            return true
        }
    }

    /// **Sammel-Schreiben** („Alle anzeigen" / „Alle ausblenden"). Liefert die Zahl geänderter Zeilen
    /// (`0` heißt: nichts zu tun, auch beim zweiten Aufruf).
    ///
    /// Die Knöpfe fassen genau die Zeilen an, die die Liste im Sperrstand zeigt
    /// (`ContentOverviewComposer`). Unter greifender Sperre bleiben gesperrte und erkannte
    /// Kategorien in beide Richtungen unberührt, und „Alle anzeigen" lässt auch veraltete
    /// Ausblendungen stehen. Ohne greifende Sperre räumt „Alle anzeigen" **alle** Ausblendungen der
    /// Quelle und Art, auch veraltete.
    ///
    /// **Restfenster, benannt:** Der Sperrstand lebt auf dem Hauptakteur. Zwischen seiner Auswertung
    /// und dem Fortsetzen dieses Aktors kann die Sitzung wieder sperren; dort lässt sich nichts
    /// schließen. Die Oberfläche verwirft deshalb jede Anzeige per Lese-Epoche und lädt neu.
    ///
    /// **Bestätigte Zielmenge (Nutzerentscheid 2026-11-28):** Mit `confirmedKeys` (die Kategorien, die die Rückfrage
    /// genannt hat) schreibt der Lauf höchstens `confirmedKeys ∩ jetzt erlaubte Ziele` — die Schnittmenge bildet er
    /// im Schreibabschnitt, nach dem Tor und mit dem Sperrstand von dann. Was danach hinzukam, bleibt unberührt,
    /// und Gesperrtes oder Erkanntes vor der PIN wird auch dann nicht angefasst, wenn die Bestätigung es nannte.
    /// Das Aufräumen veralteter Ausblendungen eines bestätigt leeren Katalogs bleibt für Aufrufe **ohne**
    /// Schlüssel unverändert; mit Schlüsseln räumt es nur, was die Bestätigung nannte. Mit `nil` gilt das
    /// bisherige Verhalten (alle erlaubten Ziele).
    public func setAllHidden(
        _ hidden: Bool, sourceID: UUID, kind: ChannelKind, confirmedKeys: Set<HiddenGroupKey>? = nil,
        locks: @Sendable () async -> ContentLockScope
    ) async throws -> Int {
        let readiness = try await prepareAggregates(sourceID: sourceID, kind: kind)
        return try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            try requireSourceExists(sourceID, in: modelContext)
            let scope = await locks()
            guard let targets = try resolveTargets(
                sourceID: sourceID, kind: kind, scope: scope, readiness: readiness
            ) else { return 0 }

            // Ab hier kein Suspendierungspunkt mehr bis zum Speichern.
            var changed = 0
            if hidden {
                for row in targets.rows where !row.isHidden && (confirmedKeys?.contains(row.key) ?? true) {
                    modelContext.insert(HiddenGroup(sourceID: sourceID, kind: kind, groupTitle: row.key.groupTitle))
                    changed += 1
                }
            } else {
                let enforcing = scope.snapshot.isEnforcing
                let visible = targets.visibleKeys
                for row in targets.existing where (!enforcing || visible.contains(foldedKey(row)))
                    && (confirmedKeys?.contains(foldedKey(row)) ?? true) {
                    modelContext.delete(row)
                    changed += 1
                }
            }
            guard changed > 0 else { return 0 }
            try modelContext.saveUnlessResetting()
            return changed
        }
    }

    // MARK: - Gemeinsame Zielermittlung

    private struct Targets {
        let existing: [HiddenGroup]
        let rows: [ContentOverviewRow]
        /// Einmal gebildet: Die Löschschleife fragt sie je gespeicherter Ausblendung ab.
        let visibleKeys: Set<HiddenGroupKey>
    }

    /// Die drei Zustände des Katalogs (intern; die öffentliche Bereitschaft der Übersicht leitet sich
    /// weiterhin aus den sichtbaren gefilterten Zeilen ab).
    private enum Readiness {
        /// Gespeicherte Gruppenzeilen liegen vor (oder die Heilung hat sie gerade angelegt).
        case stored
        /// Bestätigt leer: keine Kanäle dieser Art und kein laufender Import. Veraltete Ausblendungen
        /// dürfen ohne greifende Sperre geräumt werden. Die Bestätigung trägt den Import-Scan-Token von
        /// **vor** der Prüfung und gilt nur, solange er an der Löschfreigabe noch gültig ist.
        case confirmedEmpty(ImportActivityScanToken)
        /// Flüchtige Zählung (überlappender Import): keine Schreibfreigabe.
        case provisional
    }

    /// Bestand bereit (Vertrag Punkt 1): Ohne Gruppenzeilen heilt der Weg einmalig wie der Lesepfad.
    private func prepareAggregates(sourceID: UUID, kind: ChannelKind) async throws -> Readiness {
        try requireSourceExists(sourceID, in: modelContext)
        // Token vor der Prüfung: Er hält fest, wie der Import-Zustand der Quelle zu Beginn aussah.
        let token = ImportActivityRegistry.shared.beginScan(sourceID: sourceID)
        let rows = try ChannelCacheRepository.readGroupRows(
            in: modelContext, sourceIDs: [sourceID], kind: kind, detectsAdult: false
        ).0
        guard rows.isEmpty else { return .stored }
        let healed = try await ChannelCacheRepository.make(modelContainer: modelContainer)
            .heal(sourceID: sourceID, kind: kind)
        if !healed.isEmpty { return .provisional }
        // Eine leere Zählung während eines Imports ist nicht bestätigt: Der Import kann sie füllen.
        guard ImportActivityRegistry.shared.mayCommit(token) else { return .provisional }
        return .confirmedEmpty(token)
    }

    /// Zielmenge im Sperrstand `scope`; `nil` bei „alles gesperrt" oder ohne gespeicherte Gruppenzeilen.
    private func resolveTargets(
        sourceID: UUID, kind: ChannelKind, scope: ContentLockScope, readiness: Readiness
    ) throws -> Targets? {
        if case .lockEverything = scope.snapshot { return nil }
        let (rawGroups, adultKeys) = try ChannelCacheRepository.readGroupRows(
            in: modelContext, sourceIDs: [sourceID], kind: kind, detectsAdult: scope.needsAdultDetection
        )
        // Ohne gespeicherte Gruppenzeilen (Altbestand während eines überlappenden Imports) gibt es keine
        // Schreibfreigabe — in keiner Richtung und unter keinem Sperrstand.
        if rawGroups.isEmpty {
            // Nur ein bestätigt leerer Katalog ohne greifende Sperre erlaubt das Aufräumen veralteter
            // Ausblendungen (Plan 4.2, 9a Punkt 8); es gibt dann keine Zeile, die sich ausblenden ließe.
            // **Die gemeinsame Löschfreigabe** (Bulk-Einblenden und Einzel-Einblenden laufen beide hier
            // durch): Die Bestätigung wird jetzt, nach dem Tor und nach dem Sperrstand, ohne Suspendierung
            // bis zum Löschen erneut gegen die Import-Epoche geprüft. Ein Import, der inzwischen begann
            // oder lief, kann die Kategorien noch liefern — dann bleiben die Ausblendungen stehen.
            guard case .confirmedEmpty(let token) = readiness, !scope.snapshot.isEnforcing,
                  ImportActivityRegistry.shared.mayCommit(token)
            else { return nil }
            return Targets(existing: try hiddenRows(sourceID: sourceID, kind: kind), rows: [], visibleKeys: [])
        }
        let existing = try hiddenRows(sourceID: sourceID, kind: kind)
        let composition = ContentOverviewComposer.compose(
            .init(
                sourceID: sourceID, kind: kind, groups: ChannelCacheRepository.deduplicated(rawGroups),
                hiddenKeys: Set(existing.map(foldedKey)), adultKeys: adultKeys
            ),
            scope: scope
        )
        return Targets(existing: existing, rows: composition.rows, visibleKeys: Set(composition.rows.map(\.key)))
    }

    private func hiddenRows(sourceID: UUID, kind: ChannelKind) throws -> [HiddenGroup] {
        let kindRaw = kind.rawValue
        return try modelContext.fetch(FetchDescriptor<HiddenGroup>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        ))
    }

    private func foldedKey(_ row: HiddenGroup) -> HiddenGroupKey {
        ContentLockRules.folded(HiddenGroupKey(sourceID: row.sourceID ?? UUID(), kind: row.kind, groupTitle: row.groupTitle))
    }
}
