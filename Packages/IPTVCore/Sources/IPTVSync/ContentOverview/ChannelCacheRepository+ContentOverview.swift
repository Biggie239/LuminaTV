import Foundation
import SwiftData
import IPTVModels

/// Lesen der Übersicht „Inhalt" (B-906, Plan 4.2).
extension ChannelCacheRepository {
    /// Ein Fenster der Kategorien EINER Quelle und Art, mit Ausblende- und Sperrzustand je Zeile.
    ///
    /// Dieselben Bausteine wie `groupListing` (Gruppenzeilen in der Konsistenz-Klammer, Heilung,
    /// Duplikat-Faltung, `###`-Filter, Erwachsenen-Schlüssel aus denselben Zeilen). Anders als die
    /// Tabs **behält** die Übersicht Ausgeblendetes und setzt nur das Kennzeichen.
    ///
    /// **Deckelung, offen benannt:** Die Abfrage ist durch Quelle, Art und Generation begrenzt, nicht
    /// durch `fetchLimit`; Sortierung, Faltung und Sperrfilter laufen danach, ein Versatz in der
    /// Abfrage wäre falsch. Gedeckelt ist, was den Aktor verlässt (`ContentOverviewListing.maxWindow`).
    ///
    /// `locks` hat bewusst keinen Vorgabewert. „Alles gesperrt" liest nichts. Die Gesamtzahl **vor**
    /// dem Sperrfilter verlässt den Aktor nie.
    public func contentOverview(
        sourceID: UUID, kind: ChannelKind, locks: ContentLockScope, offset: Int, limit: Int
    ) async throws -> ContentOverviewListing {
        if case .lockEverything = locks.snapshot { return .empty }

        let detectsAdult = locks.needsAdultDetection
        let (raw, readAdultKeys) = try Self.readGroupRows(
            in: modelContext, sourceIDs: [sourceID], kind: kind, detectsAdult: detectsAdult
        )
        var adultKeys = readAdultKeys
        var groups = Self.deduplicated(raw)
        var fromTransientCount = false
        // Altbestand ohne Gruppenzeilen: einmalig heilen wie `groupListing`. **Bereitschaftsregel**
        // (gemeinsam mit den Schreibwegen in `HiddenGroupRepository`): Maßgeblich sind allein die
        // gespeicherten Gruppenzeilen. Liefert die Heilung wegen eines überlappenden Imports nur eine
        // flüchtige Zählung, wird sie angezeigt, aber als vorläufig gekennzeichnet — sie gibt nie eine
        // Schreibfreigabe.
        if groups.isEmpty {
            let healed = try await heal(sourceID: sourceID, kind: kind)
            let (persistedRaw, persistedAdult) = try Self.readGroupRows(
                in: modelContext, sourceIDs: [sourceID], kind: kind, detectsAdult: detectsAdult
            )
            let persisted = Self.deduplicated(persistedRaw)
            if persisted.isEmpty {
                fromTransientCount = !healed.isEmpty
                if detectsAdult { adultKeys.formUnion(AdultGroupKeys.adultKeys(from: healed, kind: kind)) }
                groups = healed
            } else {
                groups = persisted
                adultKeys = persistedAdult
            }
        }
        let hidden = try hiddenGroupKeys(kind: kind, visibleSourceIDs: [sourceID])
        let composition = ContentOverviewComposer.compose(
            .init(sourceID: sourceID, kind: kind, groups: groups, hiddenKeys: hidden, adultKeys: adultKeys),
            scope: locks
        )

        // Die öffentliche Bereitschaft folgt dem **gefilterten** Ergebnis, nie den ungefilterten Heilungs-
        // zeilen: Vor der PIN sehen eine leere Quelle und eine Quelle mit nur gesperrten Kategorien
        // identisch aus (Zeilen, Zahlen, Hinweise, Schreibangebot).
        let isProvisional = fromTransientCount && !composition.rows.isEmpty

        let start = min(max(offset, 0), composition.rows.count)
        let size = min(max(limit, 0), ContentOverviewListing.maxWindow)
        let end = min(start + size, composition.rows.count)
        return ContentOverviewListing(
            rows: Array(composition.rows[start..<end]), offset: start, totalCount: composition.rows.count,
            hiddenCount: composition.hiddenCount, staleLockedGroups: composition.staleLockedGroups,
            isProvisional: isProvisional
        )
    }
}
