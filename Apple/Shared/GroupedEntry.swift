import Foundation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-908 P4e-1 (Plan §28.2, Korrekturen §28.17 A1, A8, A9): der gruppierte Einstieg. Eine Trend-Karte oder ein
// Bühnenplatz öffnet direkt die Detailseite der vorausgewählten Fassung — ohne das Blatt „Welche Fassung?“.
// Alles hier ist ohne Oberfläche prüfbar; die Aufrufer (Startseite, Bühne) stellen nur „Hände“.

/// **Der Zustand der Welt, unter dem ein Tipp entstand** (A1): lauter **nur steigende** Zähler plus der Zustand des
/// Lese-Tors. Die Lese-Epoche der Startseite allein reicht nicht — sie bleibt ohne greifende Sperre konstant, auch
/// wenn ein Import den Katalog ersetzt hat.
struct GroupedEntryWorld: Equatable, Sendable {
    /// Die Welt von jetzt, aus den Quellen der Zähler. Ein Ort für Startseite und Bühne.
    @MainActor
    static func current(
        sourceID: UUID, parentalControl: ParentalControlModel, coordinator: SourceSwitchCoordinator, router: AppRouter
    ) -> GroupedEntryWorld {
        GroupedEntryWorld(
            gate: TitleGroupingReadGate.snapshot, revision: parentalControl.revision,
            catalogEpoch: parentalControl.catalogEpoch,
            catalogGeneration: DetailCatalogGeneration.shared.current(for: sourceID),
            navigation: coordinator.homeRevealGeneration, tab: router.tabGeneration
        )
    }

    /// Lese-Tor: Zustand und Generation (nur steigend; im Release 0).
    let gate: TitleGroupingReadGate.Snapshot
    /// Sperrzähler (`ParentalControlModel.revision`).
    let revision: Int
    /// Katalogzähler (`ParentalControlModel.catalogEpoch`) — jeder Katalog-Commit, auch ohne Sperre.
    let catalogEpoch: Int
    /// Katalog-Generation der Quelle (`DetailCatalogGeneration`), die der Detailstand benutzt.
    let catalogGeneration: Int
    /// Generation des Stacks (`SourceSwitchCoordinator.homeRevealGeneration`): Quellenwechsel und Neubau.
    let navigation: Int
    /// Generation der Tab-Auswahl (`AppRouter.tabGeneration`): ein Tab, der weg- und zurückgewählt wurde, ist ein
    /// anderer Moment.
    let tab: Int
}

/// **Die Identität des Auslösers**: Karte bzw. Platz, die Generation der **tatsächlich angezeigten**
/// Reihe bzw. Bühneninstanz und der Ausblendungszustand. Dieselbe Kennung nach einem Neuaufbau ist ein anderer
/// Auslöser: Die Generation steigt nur. Der Aufrufer liefert sie beim Tipp und an der Schreibstelle (`nil`, wenn die
/// Karte bzw. der Platz nicht mehr angezeigt wird).
struct GroupedEntrySubject: Equatable, Sendable {
    let id: String
    /// Karte: Generation des Trend-Speichers (Reset, Quellenabgleich); Bühne: Zähler der Neuaufbauten der Auswahl.
    let generation: Int
    /// Der Ausblendungszustand (sortierte Gruppenschlüssel der Quelle) im Moment der Erfassung.
    let hidden: [String]
    /// Karte: Identität der **veröffentlichten Liste** (`TrendingRailStore.listGeneration`); eine neue Liste mit derselben
    /// Kennung entwertet den Auftrag, das Ende eines Abgleichs ohne neue Liste nicht. Bühne: 0.
    var list = 0
}

/// **Das Ticket eines Tipps** (A1): Auftragsnummer (monoton je Reservierungsfach), Gegenstand (Karte oder Platz),
/// Welt der Entstehung und die beim Tipp eingefrorene Betriebsart. Wird synchron beim Auslöser gebaut.
struct GroupedEntryTicket: Equatable, Sendable {
    let order: Int
    let subject: GroupedEntrySubject
    let world: GroupedEntryWorld
    /// Betriebsart beim Tipp: Tor offen **und** Nutzerschalter an. Ein späterer Wechsel wirkt erst beim nächsten Tipp.
    let isGrouping: Bool
}

/// **Das Reservierungsfach eines Tipp-Weges** (Reservierung beim Auslöser, Lehre #845/#848): Genau ein Auftrag hält die
/// Reservierung; `release` wirkt **nur** für den Halter. Ein später eintreffender Abschluss eines ersetzten Auftrags
/// gibt die Reservierung eines neueren nie frei.
struct GroupedEntryReservation: Equatable {
    private(set) var issued = 0
    private(set) var holder: Int?

    /// Die Auftragsnummer, oder `nil`, wenn schon ein Auftrag hält (zweiter Tipp).
    mutating func reserve() -> Int? {
        guard holder == nil else { return nil }
        issued += 1
        holder = issued
        return issued
    }

    mutating func release(_ order: Int) {
        guard holder == order else { return }
        holder = nil
    }
}

/// Alles, was der Ablauf liest und schreibt, als Werte und Closures: Der Auftrag fängt weder die Ansicht noch einen
/// Modifier ein (Lehre #848). Alle Closures laufen auf dem Hauptakteur, bis auf `read`.
struct GroupedEntryHands {
    /// Die Welt von jetzt (frisch gelesen).
    var world: @MainActor () -> GroupedEntryWorld
    /// Der jetzige Halter der Reservierung.
    var holder: @MainActor () -> Int?
    /// Gibt die Reservierung des Auftrags frei (wirkt nur für den Halter).
    var release: @MainActor (Int) -> Void
    /// Ob das Ziel noch frei ist (kein anderes Ziel, kein Blatt gesetzt).
    var isSubjectOpen: @MainActor () -> Bool
    /// Der Auslöser von jetzt: Karte bzw. Platz in der tatsächlich angezeigten Reihe bzw. Bühne samt Generation und
    /// Ausblendungszustand; `nil`, wenn er nicht mehr angezeigt wird.
    var subject: @MainActor () -> GroupedEntrySubject?
    /// Der Leser (zweites Warten); `nil` bei Lesefehler. Nie eine Freigabe. Er liest seinen Sperrstand beim Aufruf, auf
    /// dem Hauptakteur; ob er noch gilt, entscheidet nach dem Warten die Prüfung des Tickets.
    var read: @MainActor (GroupedEntryCandidates) async -> GroupedEntryResult?
    /// Die Sprachen des Geräts.
    var preferredLanguages: @MainActor () -> [String] = { Locale.preferredLanguages }
}

/// Was die Prüfung von jetzt weiß (alles frisch gelesen).
struct GroupedEntryNow {
    let world: GroupedEntryWorld
    let holder: Int?
    let subject: GroupedEntrySubject?
    let isTargetFree: Bool
    let isCancelled: Bool
}

enum GroupedEntryRouting {
    /// **Darf dieser Auftrag jetzt das Ziel setzen?** (Muster `TopShelfLinkRouting.mayAct`.) Eine reine Prüfung an
    /// **jedem** Weg, der Zustand ändert — am Basisweg ebenso wie am Weg der gewählten Fassung. Alle Bedingungen:
    /// 1. nicht abgebrochen (zuerst);
    /// 2. der Auftrag hält die Reservierung — ein ersetzter Auftrag setzt nichts;
    /// 3. die Welt ist die der Entstehung (Katalog, Sperre, Tor, Stack, Tab);
    /// 4. der Auslöser ist derselbe: Karte bzw. Platz, Generation und Ausblendungszustand gleich (`subjectNow`);
    /// 5. das Ziel ist noch frei.
    static func mayApply(ticket: GroupedEntryTicket, now: GroupedEntryNow) -> Bool {
        guard !now.isCancelled else { return false }
        guard now.holder == ticket.order else { return false }
        guard now.world == ticket.world else { return false }
        guard now.subject == ticket.subject else { return false }
        return now.isTargetFree
    }

    /// **Wann der Leser läuft** (E6): bei jeder Karte und jedem Platz mit mindestens einem Kandidaten, wenn
    /// die Betriebsart an ist. Ein Platz aus dem Neuzugangs-Scan trägt nur **eine** Fassung, der Titel hat im Deck aber
    /// mehrere; die Vorauswahl (gemerkt, Sprache, Qualität) gilt für alle freien Fassungen des Titels, nicht nur für
    /// die, die der Auslöser kennt. Ohne Kandidaten oder mit ausgeschalteter Betriebsart: der heutige Weg ohne Leser.
    static func needsReader(isGrouping: Bool, candidates: GroupedEntryCandidates?) -> Bool {
        isGrouping && (candidates?.count ?? 0) >= 1
    }

    /// **Der Auslöser**: das Entscheidungsmuster beider Wege (Bühne und Trend-Karte) an einer Stelle.
    /// - Betriebsart aus (oder bei bekannten Kandidaten keine): `immediate`, der heutige synchrone Weg, ohne
    ///   Reservierung und ohne Leser. Die Betriebsart wird **getrennt** entschieden.
    /// - Ist die Reservierung belegt (Doppeltipp) oder der Auslöser nicht mehr angezeigt: **zurück, nichts tun** — nie
    ///   der Basisweg, der dem ersten Auftrag zuvorkäme.
    /// - Sonst Ticket beim Auslöser und ein Auftrag aus Werten und Händen.
    /// - Parameter `candidates`: `nil` heißt „erst nach dem ersten Warten bekannt“ (Trend); dann wird immer reserviert.
    @MainActor @discardableResult
    static func tap<Outcome>(
        entry: Entry, isGrouping: Bool, reserve: () -> Int?, hands: GroupedEntryHands, flow: Flow<Outcome>
    ) -> Task<Void, Never>? {
        if case .known(let candidates) = entry, !needsReader(isGrouping: isGrouping, candidates: candidates) {
            flow.immediate()
            return nil
        }
        guard let subject = hands.subject(), let order = reserve() else { return nil }
        let ticket = GroupedEntryTicket(order: order, subject: subject, world: hands.world(), isGrouping: isGrouping)
        return Task { await finish(ticket: ticket, hands: hands, first: flow.first, base: flow.base, landing: flow.landing, apply: flow.apply) }
    }

    /// Die Kandidaten sind beim Tipp bekannt (Bühne) oder erst nach dem ersten Warten (Trend: dann wird immer reserviert).
    enum Entry {
        case known(GroupedEntryCandidates?)
        case afterFirstWait
    }

    /// Die Schritte des Ablaufs: der synchrone Basisweg bei ausgeschalteter Betriebsart, der erste Wartepunkt, die
    /// Rechnung des Basisweges von jetzt, das Ziel der gewählten Fassung und die Zuweisung.
    struct Flow<Outcome> {
        var immediate: () -> Void
        var first: () async -> Void = {}
        var base: () -> Base<Outcome>
        var landing: (GroupedEntryPick.Landing) -> Outcome?
        var apply: (Outcome) -> Void
    }

    @MainActor
    private static func mayApply(_ ticket: GroupedEntryTicket, _ hands: GroupedEntryHands) -> Bool {
        mayApply(ticket: ticket, now: GroupedEntryNow(
            world: hands.world(), holder: hands.holder(), subject: hands.subject(), isTargetFree: hands.isSubjectOpen(),
            isCancelled: Task.isCancelled
        ))
    }

    /// Was der Basisweg jetzt sagt: das Ergebnis des heutigen Weges und die Kandidaten des Einstiegs. Beides wird
    /// **synchron** aus dem Stand von jetzt gerechnet (Nachweis, Quelle, Ausblendungen — nie aus einem Stand vor dem
    /// Warten).
    struct Base<Outcome> {
        var outcome: Outcome?
        var candidates: GroupedEntryCandidates?
    }

    /// **Der gemeinsame Ablauf nach dem ersten Warten** (Plan §28.2, S-G1/S-G2).
    ///
    /// 1. Ticket prüfen (ersetzt `Task.isCancelled` allein).
    /// 2. Basisweg **neu** rechnen. Betriebsart aus oder kein Kandidat: wörtlich der heutige Zug,
    ///    ohne Leser.
    /// 3. Sonst der Leser (zweites Warten).
    /// 4. Ticket prüfen; dann in **einem synchronen Zug** entweder die gewählte Fassung als Ziel setzen oder (bei
    ///    `.ungrouped`, `.entryExcluded` und Lesefehler) den Basisweg erneut rechnen und dessen Ziel setzen. Kein
    ///    `await` zwischen der letzten Prüfung und der Zuweisung.
    ///
    /// Die Reservierung gibt am Ende immer der Auftrag selbst frei, und nur sie.
    @MainActor
    static func finish<Outcome>(
        ticket: GroupedEntryTicket, hands: GroupedEntryHands,
        first firstWait: () async -> Void = {},
        base: () -> Base<Outcome>,
        landing: (GroupedEntryPick.Landing) -> Outcome?,
        apply: (Outcome) -> Void
    ) async {
        defer { hands.release(ticket.order) }
        await firstWait() // erster Wartepunkt (Trend: der Abgleich); danach gilt das Ticket
        guard mayApply(ticket, hands) else { return }
        let first = base()
        guard needsReader(isGrouping: ticket.isGrouping, candidates: first.candidates), let candidates = first.candidates else {
            if let outcome = first.outcome { apply(outcome) }
            return
        }
        let result = await hands.read(candidates)
        guard mayApply(ticket, hands) else { return }
        if let result, let picked = GroupedEntryPick.resolve(result, preferredLanguages: hands.preferredLanguages()),
           let outcome = landing(picked) {
            apply(outcome)
        } else if let outcome = base().outcome {
            apply(outcome)
        }
    }
}

extension GroupedEntryCandidates {
    /// Wie viele Kandidaten.
    var count: Int {
        switch self {
        case .film(let rows), .xtreamSeries(let rows): rows.count
        case .directory(let rows): rows.count
        }
    }

    /// Die Kandidaten einer Trend-Auflösung (nur die sichtbaren, ausgeblendete Gruppen zählen nicht); `nil` ohne
    /// Treffer. Die Art entscheidet den Fall (A8).
    static func make(resolution: TrendingResolution, isGroupHidden: (String?) -> Bool) -> GroupedEntryCandidates? {
        switch resolution {
        case .miss: nil
        case .movie(let rows): .film(rows.filter { !isGroupHidden($0.groupTitle) })
        case .xtreamSeries(let rows): .xtreamSeries(rows.filter { !isGroupHidden($0.groupTitle) })
        case .m3uSeries(let rows): .directory(rows.filter { !isGroupHidden($0.groupTitle) })
        }
    }
}

/// **Die Vorauswahl aus dem Ergebnis des Lesers** (A9): reine Rechnung. Die Regel selbst (`TitleVersionPreference`)
/// bleibt unverändert und gilt **ohne Einstiegsfassung** (E2: Der Einstieg ist hier der Titel, nicht eine Fassung).
/// Reihenfolge der Stufen: **offline zuerst die geladenen Fassungen** (der Pool), darin die gemerkte, dann Sprache,
/// Qualität, Position. Eine gemerkte Fassung außerhalb des Decks gibt es im Ergebnis nicht (der Leser gibt sie nie her).
enum GroupedEntryPick {
    enum Landing: Equatable {
        case channel(CachedChannelSnapshot)
        case directory(CachedSeriesSnapshot)
    }

    static func resolve(_ result: GroupedEntryResult, preferredLanguages: [String] = Locale.preferredLanguages) -> Landing? {
        let languages = TitleVersionPreference.deviceLanguageCodes(from: preferredLanguages)
        switch result {
        case .ungrouped, .entryExcluded:
            return nil
        case .channels(let deck, let remembered, let downloaded):
            let candidates = deck.versions.enumerated().map { index, row in
                TitleVersionCandidate(
                    id: row.streamID, name: row.name, categoryName: row.groupTitle,
                    languageCode: DetailVersionPresentation.languageCode(of: row), playlistPosition: index
                )
            }
            let id = TitleVersionPreference.preselected(
                from: candidates, entryID: nil, rememberedID: remembered, downloadedIDs: downloaded,
                isOffline: !downloaded.isEmpty, preferredLanguages: languages
            )
            return deck.versions.first { $0.streamID == id }.map(Landing.channel)
        case .directory(let deck, let remembered):
            let candidates = deck.versions.enumerated().compactMap { index, row -> TitleVersionCandidate? in
                guard let ref = SeriesDirectoryRef(row) else { return nil }
                return TitleVersionCandidate(
                    id: DetailDirectoryVisit.menuID(ref), name: row.displayTitle, categoryName: row.groupTitle,
                    languageCode: DetailVersionPresentation.languageCode(ofDirectory: row), playlistPosition: index
                )
            }
            let id = TitleVersionPreference.preselected(
                from: candidates, entryID: nil, rememberedID: remembered.map(DetailDirectoryVisit.menuID),
                preferredLanguages: languages
            )
            return deck.versions.first { SeriesDirectoryRef($0).map(DetailDirectoryVisit.menuID) == id }.map(Landing.directory)
        }
    }
}

/// Der echte Leser: ein Hintergrund-Kontext, nie der Hauptakteur. Offline fragt er (nur Filme) die fertigen Downloads
/// mit; ein Lesefehler ergibt `nil` und damit den Basisweg — nie ein Ziel und nie eine Freigabe.
enum GroupedEntryReading {
    static func live(
        container: ModelContainer, locks: ContentLockSnapshot, candidates: GroupedEntryCandidates
    ) async -> GroupedEntryResult? {
        #if os(iOS)
        let offline = await DownloadService.shared.currentNetworkClass() == .offline
        #else
        let offline = false // Apple TV kennt keine Downloads
        #endif
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try? await repository.groupedEntry(
            candidates: candidates, locks: locks, userEnabled: true, // die Betriebsart hat das Ticket beim Tipp erfasst
            wantsDownloads: offline
        )
    }
}

extension GroupedEntryCandidates {
    /// Die Kandidaten eines Bühnenplatzes, nach Art getrennt (A8).
    init(slide: CatalogHeroSlideModel) {
        switch slide.target {
        case let .movie(versions): self = .film(versions.all)
        case let .xtreamSeries(versions): self = .xtreamSeries(versions.all)
        case let .m3uSeries(versions): self = .directory(versions.all)
        }
    }
}

extension CatalogHeroPickedTarget {
    /// Das Ziel der gewählten Fassung — dieselben Sprungziele wie ein direkter Treffer.
    init(landing: GroupedEntryPick.Landing, source: SourceSnapshot?) {
        switch landing {
        case .channel(let channel):
            let target = ChannelDetailTarget(channel: channel, source: source)
            self = channel.kind == .vod ? .movie(target) : .xtreamSeries(target)
        case .directory(let series):
            self = .m3uSeries(M3USeriesDetailTarget(series: series, source: source))
        }
    }
}

/// **Die Naht „Fassung merken“** (B-908 P4e-1, S-M1): Container, Scope des geprüften Decks, Anker der gewählten
/// Zeile, Zeitpunkt des Tipps und die Tor-Generation der Entstehung (A4).
typealias VersionRemember = @MainActor (
    ModelContainer, TitleVersionLookup.Scope, FavoriteAnchor, Date, TitleGroupingReadGate.Snapshot
) -> Void

enum VersionRemembering {
    /// Der echte Schreiber in einem eigenen Task. Ein Fehler (gelöschte Quelle, Reset, Tor zu) heißt nur „nichts
    /// gemerkt“ und setzt keinen Zustand der Oberfläche; protokolliert wird nichts (keine Titel, Kennungen, Anker).
    static let live: VersionRemember = { container, scope, anchor, chosenAt, origin in
        Task {
            try? await TitleVersionChoiceStore.make(modelContainer: container)
                .remember(scope: scope, anchor: anchor, chosenAt: chosenAt, origin: origin)
        }
    }

    /// **S-M1, Film und Xtream-Serie:** Merken nur bei mehr als einer freien Fassung (M4) und bei offenem Tor.
    @MainActor
    static func afterChoice(
        _ remember: VersionRemember, container: ModelContainer, deck: TitleVersionDeck, chosen: CachedChannelSnapshot,
        at chosenAt: Date = Date()
    ) {
        let gate = TitleGroupingReadGate.snapshot
        guard gate.isOpen, deck.versions.count > 1 else { return }
        remember(container, deck.scope, .stream(chosen.streamID), chosenAt, gate)
    }

    /// **S-M1, M3U-Serie:** der Anker ist die Verzeichnisidentität (Gruppe und Serienschlüssel).
    @MainActor
    static func afterChoice(
        _ remember: VersionRemember, container: ModelContainer, directoryDeck deck: SeriesDirectoryDeck,
        chosen: CachedSeriesSnapshot, at chosenAt: Date = Date()
    ) {
        let gate = TitleGroupingReadGate.snapshot
        guard gate.isOpen, deck.versions.count > 1 else { return }
        let scope = TitleVersionLookup.Scope(sourceID: deck.entry.sourceID, kind: .series, titleKey: deck.titleKey)
        remember(container, scope, .series(seriesKey: chosen.seriesKey, groupTitle: chosen.groupTitle), chosenAt, gate)
    }
}

/// **Der Ausblendungszustand von jetzt**, aus dem Speicher gelesen — nie aus einem Stand vor dem
/// Warten. Ticket und Schreibstelle vergleichen den Fingerabdruck; vor dem Übernehmen eines gruppierten Ziels muss
/// dessen Gruppe nachweislich sichtbar sein.
enum GroupedEntryHidden {
    @MainActor
    static func rows(sourceID: UUID, in context: ModelContext) -> [HiddenGroup]? {
        let optionalSourceID: UUID? = sourceID
        return try? context.fetch(FetchDescriptor<HiddenGroup>(predicate: #Predicate { $0.sourceID == optionalSourceID }))
    }

    /// Sortierte Schlüssel („Art|Gruppe“); gleicher Zustand ergibt gleichen Fingerabdruck.
    static func fingerprint(_ rows: [HiddenGroup]?) -> [String] {
        (rows ?? []).map { "\($0.kindRawValue)|\($0.groupTitle ?? "")" }.sorted()
    }

    /// Ob die Gruppe des Ziels ausgeblendet ist; ein Lesefehler (`nil`) gilt als ausgeblendet (fail-closed).
    static func isHidden(_ landing: GroupedEntryPick.Landing, rows: [HiddenGroup]?) -> Bool {
        guard let rows else { return true }
        let (kind, group): (ChannelKind, String?) = switch landing {
        case .channel(let channel): (channel.kind, channel.groupTitle)
        case .directory(let series): (.series, series.groupTitle)
        }
        return rows.contains { $0.kind == kind && ($0.groupTitle ?? "") == (group ?? "") }
    }
}
