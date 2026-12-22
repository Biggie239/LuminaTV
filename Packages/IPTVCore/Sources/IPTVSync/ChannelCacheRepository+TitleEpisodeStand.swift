import Foundation
import SwiftData
import IPTVModels

/// **Der Folgenstand-Leser** (B-908 P5d-2, Plan §29.29.2 B): je Folge einer Serie der jüngste Stand, den **andere freie
/// Fassungen** desselben Titels tragen — als gelesener **Wert**, nie als Ziel. Er schreibt nie. Die Seite legt den Wert
/// über ihren eigenen Stand (`TitleEpisodeMapping`); der Leser kennt nur das Katalog- und Fortschrittsbild.
///
/// Reihenfolge, alles in **einer** `LockedRead`-Klammer (Art `.series`):
/// 1. **Tor, Schalter, Film-Einstieg, „alles gesperrt“, Verzeichnis-Einstieg ohne Kennung:** `.own`, ohne jede Abfrage.
/// 2. Je Versuch: Ausblendungen neu lesen, dann der unveränderte Deck-Rumpf (`readDeck`, `readDirectoryDeck`). Kein
///    Deck oder höchstens eine Fassung: `.own`, ohne Fortschrittsabruf.
/// 3. **Ein** Fortschrittsabruf der Quelle und Art (über Wiederholungen der Klammer gehalten), gefaltet mit
///    `TitleLedger.streams`.
/// 4. **Kandidaten:** Streams mit eindeutigem, gültigem Paar; Kennung und Elternserie nicht offen; **der Gewinner**
///    (die ausgegebene jüngste Zeile) trägt Kennung, Paar und Elternserie selbst und gleich den gefalteten Werten;
///    Xtream: **gesetzte** Titelkennung, Elternserie eindeutig, eine Fassung des Decks und nicht der Einstieg; M3U: keine
///    Elternserie, Kennung gleich der des Decks oder leer.
/// 5. **Zurechnung** (`TitleMembership`, `TitleLedger.evaluateEpisodes`, `EpisodeListEvidence`) — **Einzelsperre zuerst**:
///    Greift eine Sperrliste, scheidet jeder Kandidat aus, dessen exakter Schlüssel (Quelle, Art `.series`,
///    Folgen-Kennung) gesperrt ist. Das ist eine Mengenprüfung auf dem Sperrstand, **keine** Katalogabfrage unter der
///    Folgen-Kennung (eine Xtream-Folge steht nie unter ihrer Kennung im Katalog; dort stünde eine fremde Serie).
/// 6. Der Stempel der Kennung wird zuletzt erneut gelesen; weicht er ab, ist das Ergebnis `.own`.
///
/// **Fehler:** Nur Abfragen werfen; ein unsteter Marker wirft wie beim Deck-Leser. Die Seite macht daraus „erledigt ohne
/// Wert“. **Schutzbedingung:** Ein Stand erscheint nur, wenn seine Serie (Xtream) bzw. Verzeichnisidentität (M3U) im
/// Deck steht — also dasselbe strenge Urteil wie das Tor fällt — und seine Folge nicht einzeln gesperrt ist.
extension ChannelCacheRepository {
    public func titleEpisodeStands(
        entry: TitleEntryRef, directoryTitleKey: String? = nil, ownEpisodeStreamIDs: [String],
        locks: ContentLockSnapshot, userEnabled: Bool
    ) throws -> TitleEpisodeStandReading {
        try titleEpisodeStands(
            EpisodeStandRequest(
                entry: entry, directoryTitleKey: directoryTitleKey, ownEpisodeStreamIDs: ownEpisodeStreamIDs,
                locks: locks, userEnabled: userEnabled
            ),
            probe: EpisodeStandProbe()
        )
    }

    /// Die Eingaben eines Aufrufs als ein Wert (statt sechs benachbarter Parameter).
    struct EpisodeStandRequest {
        let entry: TitleEntryRef
        let directoryTitleKey: String?
        let ownEpisodeStreamIDs: [String]
        let locks: ContentLockSnapshot
        let userEnabled: Bool
    }

    /// Der Deckel der Kandidaten (F10): Mehr als so viele Streams erfüllen die Definition aus Schritt 4 — dann gilt `.own`,
    /// **bevor** eine Liste oder Katalogzeile gelesen wird. Er begrenzt die Rechenarbeit auf eine bekannte Größe.
    static let episodeCandidateCap = 1_000

    /// Prüfnähte (nur Tests): die des Deck-Lesers plus Zähler für Fortschrittsabruf, Listen, Katalogbündel,
    /// Verzeichnisidentitäten und Zurechnungen, und ein Haken zwischen Belegen und letzter Stempel-Lesung.
    struct EpisodeStandProbe {
        var deck = DeckReadProbe()
        var progressFetched: (@Sendable () -> Void)?
        /// Die Serien-Kennung jeder gelesenen Folgenliste.
        var listRead: (@Sendable (String) -> Void)?
        /// Die Größe jedes gelesenen Katalogbündels (M3U).
        var catalogChunkRead: (@Sendable (Int) -> Void)?
        /// Jeder Abruf aller Verzeichniszeilen einer Identität (M3U).
        var directoryIdentityRead: (@Sendable () -> Void)?
        /// Jede Zurechnungsfrage der Rechnung (höchstens eine je Stream).
        var memberAsked: (@Sendable () -> Void)?
        var afterEvidence: (@Sendable () -> Void)?
    }

    func titleEpisodeStands(_ request: EpisodeStandRequest, probe: EpisodeStandProbe) throws -> TitleEpisodeStandReading {
        guard TitleGroupingReadGate.isOpen, request.userEnabled else { return .own }
        if case .lockEverything = request.locks { return .own }
        guard let form = EpisodeStandForm(entry: request.entry, directoryTitleKey: request.directoryTitleKey) else {
            return .own
        }
        let interval = TitleStandSignpost.begin("EpisodeStandRead")
        defer { TitleStandSignpost.end(interval) }
        let sourceID = request.entry.sourceID
        var held: [TitleLedgerStream]?
        let read = LockedRead(
            sourceID: sourceID, kind: .series, locks: request.locks, generationReader: probe.deck.generationReader
        )
        return try read.run(in: modelContext) { generation, filter in
            probe.deck.attemptStarted?()
            // Die Ausblendungen gehören zum Versuch: Ein Wiederholungsversuch liest sie neu.
            let hiddenKeys = try Self.hiddenKeys(sourceID: sourceID, kind: .series, context: modelContext)
            let bracket = Bracket(generation: generation, filter: filter, hiddenKeys: hiddenKeys)
            return try episodeStandAttempt(request, form: form, bracket: bracket, held: &held, probe: probe)
        }
    }

    /// Ein Versuch der Klammer: Deck, Fortschritt (gehalten über Wiederholungen), Zurechnung, letzte Stempel-Lesung.
    private func episodeStandAttempt(
        _ request: EpisodeStandRequest, form: EpisodeStandForm, bracket: Bracket, held: inout [TitleLedgerStream]?,
        probe: EpisodeStandProbe
    ) throws -> TitleEpisodeStandReading {
        let sourceID = request.entry.sourceID
        guard let deck = try Self.episodeStandDeck(form, bracket: bracket, probe: probe.deck, context: modelContext)
        else { return .own }
        let streams: [TitleLedgerStream]
        if let held {
            streams = held
        } else {
            streams = try Self.episodeStreams(sourceID: sourceID, context: modelContext)
            probe.progressFetched?()
            held = streams
        }
        var enforcing = false
        if case .enforced = request.locks { enforcing = true }
        let lockedIDs = Self.lockedEpisodeIDs(request.locks, sourceID: sourceID)
        let plan = EpisodeStandPlan(
            sourceID: sourceID, form: form, deck: deck, bracket: bracket, enforcing: enforcing, lockedIDs: lockedIDs
        )
        guard let foreign = try Self.episodeForeignStands(streams, plan: plan, probe: probe, context: modelContext)
        else { return .own }
        probe.afterEvidence?()
        // Stempel zuletzt: Wich er ab, war die Kennung mitten in der Lesung nicht stabil.
        guard try Self.episodeStampHolds(form, sourceID: sourceID, context: modelContext) else { return .own }
        // F9: Eigene Folgen mit Einzelsperre bekommen keine Anreicherung. Nur übergebene Kennungen — nie eine fremde.
        let withheld = Set(request.ownEpisodeStreamIDs.filter { lockedIDs.contains($0) })
        return TitleEpisodeStandReading(foreign: foreign, withheld: withheld, hiddenGroups: bracket.hiddenKeys)
    }

    /// Die Einzelsperren der Folgen dieser Quelle (Art `.series`): nur unter greifender Sperrliste, sonst leer. Eine reine
    /// Mengenprüfung auf dem Sperrstand — der Schlüssel ist der des Tors (`ContentLockResolver.decideEntry`).
    static func lockedEpisodeIDs(_ locks: ContentLockSnapshot, sourceID: UUID) -> Set<String> {
        guard case .enforced(let list) = locks else { return [] }
        return Set(list.lockedChannels.compactMap { $0.sourceID == sourceID && $0.kind == .series ? $0.streamID : nil })
    }

    /// Alle Fortschrittszeilen der Quelle und Art `.series` in **einem** Abruf, gefaltet über die Duplikate.
    private static func episodeStreams(sourceID: UUID, context: ModelContext) throws -> [TitleLedgerStream] {
        try Task.checkCancellation()
        let kindRaw = ChannelKind.series.rawValue
        var descriptor = FetchDescriptor<WatchProgress>(
            predicate: #Predicate<WatchProgress> { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
        descriptor.includePendingChanges = false
        return TitleLedger.streams(from: try context.fetch(descriptor).map(ledgerRow))
    }

    private static func episodeStampHolds(_ form: EpisodeStandForm, sourceID: UUID, context: ModelContext) throws -> Bool {
        switch form {
        case .xtream: try ChannelFetch.hasCurrentTitleKeys(sourceID: sourceID, kind: .series, in: context)
        case .m3u: try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: sourceID, in: context)
        }
    }
}
