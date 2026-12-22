import Foundation
import SwiftData
import IPTVModels

/// **Der Verzeichnis-Deck-Leser** (B-908 P4c-2, Plan §26.3 mit Korrekturen A5 und A9): die frei wählbaren Fassungen
/// einer M3U-Serie in **einer** `LockedRead`-Klammer. Geschwister von `titleVersionDeck`; dessen Typen bleiben
/// unberührt.
///
/// Reihenfolge, jeder Schritt in derselben Klammer (gleiche Generation, gleicher Filter):
/// 1. Gate, Schalter und „alles gesperrt" zuerst; ohne Suchkennung gibt es nichts zu lesen.
/// 2. Je Versuch die Ausblendungen der Quelle neu lesen.
/// 3. **Gruppenurteil des Einstiegs** vor jeder Mitgliedschaft (A5): gesperrt heißt `.entryExcluded`, auch bei
///    veraltetem Stempel — „gesperrt" und „fehlt" bleiben so unterscheidbar. Das Urteil ist dasselbe wie das des
///    Tors (`ContentLockTarget.group`, gleicher Filter).
/// 4. Stempel **vor** den Zeilen.
/// 5. Die Zeilen über den Rumpf von `TitleVersionLookup.seriesDirectoryVersions` (`directoryRows`).
/// 6. Der Einstieg muss mit gleicher Gruppe, gleichem `seriesKey` und **dieser** Kennung in der Liste stehen; die
///    Liste wird über die Kennung des Snapshots gelesen, die Mitgliedschaft bestätigt sie damit gegen die aktuelle
///    Verzeichniszeile (Kennung geändert, Zeile fort, Einstieg jenseits des Deckels: `.ungrouped`).
/// 7. Stempel **nach** den Zeilen.
///
/// **Schutzbedingung:** Eine Fassung steht nur im Deck, wenn das Gruppen-Urteil des Tors sie ebenfalls freigäbe; der
/// Vertragstest hält beide gegeneinander. Ein Wurf, ein fehlender Stempel oder eine fehlende Zeile geben nie eine
/// Freigabe: Der Aufrufer verhält sich wie ohne Funktion, das Tor entscheidet allein.
extension ChannelCacheRepository {
    public func seriesDirectoryDeck(
        entry: SeriesDirectoryRef, titleKey: String, locks: ContentLockSnapshot, userEnabled: Bool
    ) throws -> SeriesDirectoryDeckResult {
        try seriesDirectoryDeck(
            entry: entry, titleKey: titleKey, locks: locks, userEnabled: userEnabled, probe: DeckReadProbe()
        )
    }

    func seriesDirectoryDeck(
        entry: SeriesDirectoryRef, titleKey: String, locks: ContentLockSnapshot, userEnabled: Bool,
        probe: DeckReadProbe
    ) throws -> SeriesDirectoryDeckResult {
        guard TitleGroupingReadGate.isOpen, userEnabled else { return .ungrouped }
        if case .lockEverything = locks { return .entryExcluded }
        guard !titleKey.isEmpty else { return .ungrouped }
        let sourceID = entry.sourceID
        let read = LockedRead(sourceID: sourceID, kind: .series, locks: locks, generationReader: probe.generationReader)
        return try read.run(in: modelContext) { generation, filter in
            probe.attemptStarted?()
            let hiddenKeys = try Self.hiddenSeriesKeys(sourceID: sourceID, context: modelContext)
            return try Self.readDirectoryDeck(
                entry: entry, titleKey: titleKey, in: Bracket(generation: generation, filter: filter, hiddenKeys: hiddenKeys),
                probe: probe, context: modelContext
            )
        }
    }

    /// Der Rumpf der Klammer, ohne Gate, Schalter und Sperrstand: Ein Aufrufer, der selbst in einer `LockedRead`-Klammer
    /// steht (der Titel-Favorit, B-908 P5b-3a), ruft ihn mit dem Bracket seines Versuchs. Er liest nichts am Lese-Tor.
    static func readDirectoryDeck(
        entry: SeriesDirectoryRef, titleKey: String, in bracket: Bracket, probe: DeckReadProbe, context: ModelContext
    ) throws -> SeriesDirectoryDeckResult {
        let (generation, filter, hiddenKeys) = (bracket.generation, bracket.filter, bracket.hiddenKeys)
        let sourceID = entry.sourceID
        // Das Gruppenurteil des Einstiegs vor der Mitgliedschaft; unabhängig vom Stempel.
        guard filter.allows(groupTitle: entry.groupTitle) else { return .entryExcluded }
        let stampBefore = try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context)
        probe.beforeEntryRows?()
        guard stampBefore else { return .ungrouped }
        let title = TitleVersionLookup.Scope(sourceID: sourceID, kind: .series, titleKey: titleKey)
        let versions = try TitleVersionLookup.directoryRows(
            in: context, scope: title, generation: generation, filter: filter, hiddenKeys: hiddenKeys
        )
        probe.afterRows?()
        let stampAfter = try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context)
        guard stampAfter == stampBefore else { return .ungrouped }
        guard versions.contains(where: entry.matches) else { return .ungrouped }
        return .deck(SeriesDirectoryDeck(entry: entry, titleKey: titleKey, generation: generation, versions: versions))
    }

    static func hiddenSeriesKeys(sourceID: UUID, context: ModelContext) throws -> Set<HiddenGroupKey> {
        let kindRaw = ChannelKind.series.rawValue
        var descriptor = FetchDescriptor<HiddenGroup>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        return Set(try context.fetch(descriptor).map {
            HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: $0.groupTitle)
        })
    }
}
