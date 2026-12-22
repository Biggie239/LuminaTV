import Foundation
import SwiftData
import IPTVModels

/// **Der Deck-Leser** (B-908 P4a, Plan §22.4, Korrekturen K3, K5, K6): die frei wählbaren Fassungen des
/// Titels, den ein Aufrufer geöffnet hat — in **einer** `LockedRead`-Klammer. Der Aufrufer folgt mit dem neu
/// geplanten Detailpaket (Plan §24); bis dahin ist der Leser nur durch Tests belegt.
///
/// Reihenfolge, jeder Schritt in derselben Klammer (gleiche Generation, gleicher Filter):
/// 1. **Gate und Schalter zuerst** (`TitleGroupingReadGate`, Nutzerschalter): zu heißt kein Zugriff.
///    „Alles gesperrt" antwortet ohne Abfrage.
/// 2. Je Versuch der Klammer: Ausblendungen der Quelle neu lesen, dann den Stempel der Titel-Kennung —
///    **vor** der ersten Zeilenlesung des Einstiegs.
/// 3. Die Zeilen des Einstiegs: Kennung eindeutig und nicht leer; sein **strenges** Urteil. Ein
///    veralteter Stempel ändert dieses Urteil nicht: gesperrt bleibt `.entryExcluded`, sonst `.ungrouped`.
/// 4. Die Zeilenliste über den Rumpf von `TitleVersionLookup.versions` (Verhalten unverändert).
/// 5. Die Fassungen gegen den Katalog auflösen (gebündelt) — es bleiben nur **streng freie** mit
///    derselben Kennung (N3: eine Fassung mit Eintrag in gesperrter Kategorie erscheint gar nicht).
/// 6. Stempel erneut lesen; weicht er ab, ist das Deck leer.
///
/// **Ausgänge:** `.ungrouped` heißt „fehlendes Deck ohne positive Freigabe". Ein Generationswechsel ist
/// kein Rückgabegrund: Er verwirft den Versuch; ein stabiler Folgeversuch (höchstens drei Versuche, je
/// mit frisch gelesenen Ausblendungen) liefert dann sein eigenes Ergebnis. Bleibt der Marker über alle
/// Versuche unstet, wirft der Leser `ChannelCacheError.inconsistentRead`. Ein Abfragefehler wird
/// unmittelbar weitergereicht, ohne Wiederholung. Ein Wurf oder ein fehlender Katalogzeilen-Anker gibt nie
/// eine Freigabe: Der Aufrufer verhält sich dann wie ohne Funktion und das Tor entscheidet allein.
///
/// **Schutzbedingung:** Eine Fassung steht nur im Deck, wenn das Eintrags-Urteil des Tors
/// (`ContentLockResolver`) sie ebenfalls freigäbe; der Vertragstest hält beide gegeneinander — für
/// gespeicherte Katalogzeilen und denselben Sperrstand (Art und Stream-Kennung bilden den Schlüssel:
/// dieselbe Kennung als Film und als Serie sind zwei verschiedene Ziele).
extension ChannelCacheRepository {
    public func titleVersionDeck(
        entry: TitleEntryRef, locks: ContentLockSnapshot, userEnabled: Bool
    ) throws -> TitleVersionDeckResult {
        try titleVersionDeck(entry: entry, locks: locks, userEnabled: userEnabled, probe: DeckReadProbe())
    }

    /// Prüfnähte der Leseklammer (nur Tests): die Marker-Lesung und ein Haken zwischen Zeilen und
    /// zweiter Stempel-Lesung.
    struct DeckReadProbe {
        var generationReader: ChannelFetch.GenerationReader?
        var afterRows: (@Sendable () -> Void)?
        /// Haken unmittelbar vor der Zeilenabfrage des Einstiegs (der Stempel ist dann schon gelesen).
        var beforeEntryRows: (@Sendable () -> Void)?
        /// Haken am Anfang jedes Versuchs der Klammer, nach der Marker-Lesung.
        var attemptStarted: (@Sendable () -> Void)?
    }

    func titleVersionDeck(
        entry: TitleEntryRef, locks: ContentLockSnapshot, userEnabled: Bool, probe: DeckReadProbe
    ) throws -> TitleVersionDeckResult {
        // Ein Verzeichniseinstieg (M3U-Serie) hat keine Stream-Kennung: Er liest über `seriesDirectoryDeck`.
        guard entry.channelStreamID != nil else { return .ungrouped }
        // L1 und L2: Gate und Schalter vor jedem Zugriff.
        guard TitleGroupingReadGate.isOpen, userEnabled else { return .ungrouped }
        // „Alles gesperrt": ohne Abfrage; nichts ist frei.
        if case .lockEverything = locks { return .entryExcluded }
        let sourceID = entry.sourceID
        let kind = entry.kind
        let read = LockedRead(sourceID: sourceID, kind: kind, locks: locks, generationReader: probe.generationReader)
        return try read.run(in: modelContext) { generation, filter in
            probe.attemptStarted?()
            // Die Ausblendungen gehören zum Versuch: Ein Wiederholungsversuch liest sie neu.
            let hiddenKeys = try Self.hiddenKeys(sourceID: sourceID, kind: kind, context: modelContext)
            return try Self.readDeck(
                entry: entry, in: Bracket(generation: generation, filter: filter, hiddenKeys: hiddenKeys),
                probe: probe, context: modelContext
            )
        }
    }

    /// Die Ausblendungen der Quelle und Art — vom Leser selbst gelesen, nicht vom Aufrufer.
    static func hiddenKeys(
        sourceID: UUID, kind: ChannelKind, context: ModelContext
    ) throws -> Set<HiddenGroupKey> {
        let kindRaw = kind.rawValue
        var descriptor = FetchDescriptor<HiddenGroup>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        return Set(try context.fetch(descriptor).map {
            HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: $0.groupTitle)
        })
    }

    /// Die Werte der offenen Klammer: Generation und Filter stammen aus ihr, die Ausblendungen sind
    /// im selben Versuch vom Leser gelesen.
    struct Bracket {
        let generation: UUID?
        let filter: GenerationLockFilter
        let hiddenKeys: Set<HiddenGroupKey>
    }

    static func readDeck(
        entry: TitleEntryRef, in bracket: Bracket, probe: DeckReadProbe, context: ModelContext
    ) throws -> TitleVersionDeckResult {
        let (generation, filter, hiddenKeys) = (bracket.generation, bracket.filter, bracket.hiddenKeys)
        let (sourceID, kind) = (entry.sourceID, entry.kind)
        // Der Eintritt hat `channelStreamID` schon geprüft; ohne sie gäbe es nichts zu lesen.
        guard let entryStreamID = entry.channelStreamID else { return .ungrouped }
        let scope = ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
        // Stempel vor der ersten Auflösung des Einstiegs: Nur ein Stempel, der vor jeder Zeilenlesung
        // gelesen wurde, kann die Kennung des Einstiegs tragen.
        let stampBefore = try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context)
        // Das strenge Urteil über den Einstieg gilt unabhängig vom Stempel: gesperrt bleibt
        // ausgeschlossen, auch wenn die Kennung nicht aktuell ist.
        probe.beforeEntryRows?()
        let entryAnchors = try TitleAnchorCatalog.resolve(
            streamIDs: [entryStreamID], scope: scope, filter: filter, in: context
        )
        // Keine Katalogzeile (etwa ein Download): keine Aussage, der Einstieg bleibt das Ziel (K5).
        guard let entryAnchor = entryAnchors[entryStreamID] else { return .ungrouped }
        guard entryAnchor.isFree else { return .entryExcluded }
        guard stampBefore, let titleKey = entryAnchor.titleKey else { return .ungrouped }

        let title = TitleVersionLookup.Scope(sourceID: sourceID, kind: kind, titleKey: titleKey)
        let listed = try TitleVersionLookup.versionRows(
            in: context, scope: title, generation: generation, filter: filter, hiddenKeys: hiddenKeys
        )
        // Streng frei und eindeutig dieselbe Kennung: das Eintrags-Urteil über alle Zeilen des Streams.
        let anchors = try TitleAnchorCatalog.resolve(
            streamIDs: listed.map(\.streamID), scope: scope, filter: filter, in: context
        )
        let versions = listed.filter { anchors[$0.streamID].map { $0.isFree && $0.titleKey == titleKey } ?? false }
        probe.afterRows?()
        // Stempel nach den Zeilen: Wich er ab, war die Kennung mitten in der Lesung nicht stabil.
        let stampAfter = try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: kind, in: context)
        guard stampAfter == stampBefore else { return .ungrouped }
        // Der Einstieg steht in der Liste, sonst gäbe das Deck eine andere Fassung als die geöffnete vor.
        guard versions.contains(where: { $0.streamID == entryStreamID }) else { return .ungrouped }
        return .deck(TitleVersionDeck(entry: entry, scope: title, generation: generation, versions: versions))
    }
}
