import Foundation
import SwiftData
import IPTVModels

/// **Die eine Gruppenlesung der Favoriten-Titel** (B-908 G1b, Plan §30.r.2): Tab, Zähler, Startseite und Raster lesen über sie, nicht
/// über Teile in je eigener Klammer. Sie baut keine zweite Regel: Die zeigbaren Zeilen liefern dieselben Helfer wie die Basisleser, die
/// Identitäten `TitleListAnchors`, die entfernten Fassungen `TitleFavoriteGoneListing` (mit dem Existenzbeweis aus G1a), die Faltung
/// `TitleFavoriteListing.fold`.
///
/// - **Die Favoriten-Tabelle einmal** (Regel 2): `favoriteListingRows` erfasst die Zeilen als Werte; die Schlüssel beider Formen leitet
///   `favoriteKeys(of:kind:)` daraus ab, nichts liest die Tabelle ein zweites Mal.
/// - **Wächter vor der ersten Abfrage** (Regel 1): Live, ohne Betriebsart und „alles gesperrt“ heißen ungebündelt, mit **denselben
///   sperrbewussten Basislesern wie heute**; Zählnaht des Gone-Teils 0.
/// - **Eine Klammer je (Quelle, Art)** (Regel 3): Für `.series` liegen Stream-Form (Xtream) und Verzeichnisform (M3U) **darin**. Die Marke
///   steht zuerst, dann die Stempel **der fachlich beteiligten Favoritenformen**, die gezeigten Zeilen beider Formen, die Identitäten, der
///   Gone-Teil beider Formen, die Faltung, die Karten für die gewählten Plätze, die Kennungen der Rasterkarten und die Stempel noch
///   einmal. Ein Stempel einer Favoritenform, der nicht aktuell ist oder abweicht (bei entfernten Fassungen auch eine offene
///   Verzeichnis-Heilung), heißt `stand == nil` und `gone == .notRead`: ungebündelt, nie ein halber Stand. Eine bloß für Rasterkarten
///   angefragte Form mit ungültigem Stempel liefert nur für diese Karten keine Kennung; die Favoriten bleiben unberührt.
/// - **Der Rumpf ist wiederholbar und synchron** (Regeln 4 und 5): kein `async` darin, alle Zwischenwerte sind Konstanten des Rumpfs, je
///   Versuch neu. Wiederholungen der Klammer kosten im Budget.
/// - **Faltung über schlanke Werte, Karten zuletzt** (Regel 10): Gezeigte Zeilen und Vertreter sind Zeilenwerte; gefaltet wird mit
///   Kennungen und Ankern. Eine Karte entsteht erst danach und nur für die Plätze, die der Bedarf verlangt.
/// - **Gruppenfehler** (E46, Regel 7): Beide Gone-Formen werden lokal vollständig gebildet, **bevor** gefaltet wird. Scheitert ein
///   Schritt (Lesefehler, Budget), faltet dieselbe Funktion ohne entfernte Fassungen; `gone` nennt den Grund (`.failed(.read | .budget)`,
///   bei gebündeltem Stand). Ein Abbruch wird nie zu einem Fehler, er wird geworfen, **an der einen Rückgabestelle** aller Wege.
/// - **Hintergrund** (Regel 2.3): Schwere Aufrufer rufen die Lesung auf einem Hintergrund-Repository (`makeBackground`).
extension ChannelCacheRepository {
    public func titleFavoriteGroup(_ request: TitleFavoriteGroupRequest) async throws -> TitleFavoriteGroupReading {
        try await titleFavoriteGroup(request, seams: FavoriteListingSeams())
    }

    /// Mit Prüfnähten (`FavoriteListingSeams`). **Die eine Rückgabestelle** aller Wege (gebündelt, ohne Gone, ungebündelt, Tor zu): Ein
    /// abgebrochener Aufruf endet als Abbruch, auch wenn der Weg ein Ergebnis gebaut hätte oder ein anderer Fehler konkurriert.
    func titleFavoriteGroup(
        _ request: TitleFavoriteGroupRequest, seams: FavoriteListingSeams
    ) async throws -> TitleFavoriteGroupReading {
        do {
            let reading = try await readGroup(request, seams: seams)
            try Task.checkCancellation()
            return reading
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func readGroup(
        _ request: TitleFavoriteGroupRequest, seams: FavoriteListingSeams
    ) async throws -> TitleFavoriteGroupReading {
        // Die Favoriten-Tabelle einmal, als Werte, vor der Klammer: Sie hängt an keiner Katalog-Generation (Regel 2).
        let rows = try favoriteListingRows(kind: request.kind, sourceID: request.sourceID)
        #if DEBUG
        seams.afterCapture?()
        #endif
        var bundlable = request.star.bundles && request.kind != .live
        if case .lockEverything = request.locks { bundlable = false }
        let keys = Self.favoriteKeys(of: rows, kind: request.kind)
        guard bundlable else { return try await unbundledGroup(request, rows: rows, keys: keys) }
        let input = GroupInput(request, rows: rows, streamKeys: keys.streams, seriesKeys: keys.series)
        guard input.usesStream || input.usesDirectory else { return try await unbundledGroup(request, rows: rows, keys: keys) }
        var budget = Self.goneBudget(seams)
        var attempts = 0
        let read = LockedRead(
            sourceID: request.sourceID, kind: request.kind, locks: request.locks, generationReader: Self.generationReader(seams)
        )
        let clamp = try read.run(in: modelContext) { generation, filter -> GroupClamp? in
            attempts += 1
            var retryExceeded = false
            if attempts > 1 {
                // Eine Wiederholung der Klammer ist ein Abruf mehr im Budget (Regel 5).
                TitleFavoriteGoneRead.note(.retry)
                if input.withGone {
                    do { try budget.charge(.retry) } catch { retryExceeded = true }
                }
            }
            return try groupClamp(
                input, generation: generation, filter: filter, budget: &budget, retryExceeded: retryExceeded, seams: seams
            )
        }
        guard let clamp else { return try await unbundledGroup(request, rows: rows, keys: keys) }
        return Self.assembleGroup(input, clamp: clamp)
    }

    // MARK: - Eingabe

    /// Was die Lesung über die Anfrage hinaus weiß: die Zeilen als Werte und die daraus abgeleiteten Schlüssel beider Formen.
    struct GroupInput {
        let request: TitleFavoriteGroupRequest
        let rows: [FavoriteListingRow]
        let streamKeys: [FavoriteLookupKey]
        let seriesKeys: [FavoriteSeriesKey]
        /// Die Karten des Rasters; nur bei `.titles` gelesen. Sie ändern **nie**, welche Favoriten zählen.
        let cards: TitleListAnchors.CardRequest?

        init(_ request: TitleFavoriteGroupRequest, rows: [FavoriteListingRow], streamKeys: [FavoriteLookupKey], seriesKeys: [FavoriteSeriesKey]) {
            self.request = request
            self.rows = rows
            self.streamKeys = streamKeys
            self.seriesKeys = seriesKeys
            cards = request.demand == .titles ? request.cards : nil
        }

        var sourceID: UUID { request.sourceID }
        var kind: ChannelKind { request.kind }
        var locks: ContentLockSnapshot { request.locks }

        /// Ob die Stream-Form **fachlich beteiligt** ist (es gibt Favoriten mit Stream-Anker): nur dann gilt ihr Kennungs-Stempel für den Stand.
        /// Eine Quelle nur mit M3U-Serien hat keine Stream-Form; eine bloß für Karten angefragte Form zählt nicht.
        var usesStream: Bool { rows.contains { if case .stream = $0.row.anchor { true } else { false } } }
        /// Ob die Verzeichnisform fachlich beteiligt ist (nur `.series`, Favoriten mit Verzeichnis-Anker).
        var usesDirectory: Bool { kind == .series && !seriesKeys.isEmpty }
        /// Entfernte Fassungen zählen nur mit offenem Schreib-Tor und nie unter greifender Sperre (L-28). Die einzige Ableitung.
        var withGone: Bool { request.star.titleWide && !request.locks.isEnforcing }
        /// Ob es Verzeichnis-Favoriten gibt, deren Anker entfernt sein könnten (dann zählt die Verzeichnis-Heilung).
        var goneDirectoryNeeded: Bool { withGone && kind == .series && rows.contains { $0.isDirectoryForm } }
    }

    /// Die Werte aus der Klammer, je Versuch neu gebildet (R31): fertig gefaltete Einträge und die Karten der gewählten Plätze.
    struct GroupClamp: Sendable {
        let generation: UUID?
        let hiddenMark: Set<HiddenGroupKey>
        let entries: [TitleFavoriteListing.Entry]
        let rowIdentities: [UUID: TitleListIdentity]
        let exposed: Exposed
        let cardIdentities: TitleListAnchors.CardIdentities?
        let failure: TitleFavoriteGroupReading.FailReason?
    }

    /// Was die Ausgabe nach Bedarf trägt: die Karten und die Vertreterzeilen.
    struct Exposed: Sendable {
        var channels: [CachedChannelSnapshot] = []
        var series: [CachedSeriesSnapshot] = []
        var representatives: [String: CatalogRowKey] = [:]
    }

    // MARK: - Die Klammer

    /// Der Rumpf der einen Klammer, **synchron** und mit lokalen Zwischenwerten. `nil` heißt: Stempel einer beteiligten Favoritenform nicht
    /// aktuell, abweichend oder (bei entfernten Fassungen) Verzeichnis-Heilung offen; dann gilt die ungebündelte Lesung.
    private func groupClamp( // swiftlint:disable:this function_parameter_count
        _ input: GroupInput, generation: UUID?, filter: GenerationLockFilter, budget: inout TitleGoneBudget,
        retryExceeded: Bool, seams: FavoriteListingSeams
    ) throws -> GroupClamp? {
        let sourceID = input.sourceID
        let kind = input.kind
        let hiddenMark = try TitleListHiddenMark.read(in: modelContext, sourceIDs: [sourceID])
        guard try groupStampsCurrent(input) else { return nil }
        let cardStamps = try cardStampsCurrent(input)
        let scope = ChannelFetch.Scope(sourceID: sourceID, kind: kind, activeGeneration: generation)
        // Die gezeigten Zeilen beider Formen: Zeilenwerte, keine Karten.
        var channelRows: [CachedChannel] = []
        if input.usesStream {
            channelRows = input.locks.isEnforcing
                ? try resolveLockedFavoriteRows(input.streamKeys, scope: scope, filter: filter)
                : try resolveUnlockedFavoriteRows(input.streamKeys, scope: scope, fetch: Self.channelFetch(seams))
        }
        let seriesRows = input.usesDirectory
            ? try favoriteSeriesRowsInClamp(keys: input.seriesKeys, generation: generation, filter: filter) : []
        let shown = Set(channelRows.map(\.streamID))
        let shownRefs = Set(seriesRows.map { SeriesDirectoryRef(sourceID: sourceID, groupTitle: $0.groupTitle, seriesKey: $0.seriesKey) })
        // Die Identitäten der **gezeigten Favoriten**; die Rasterkarten bekommen ihre eigenen, aus demselben Abruf, aber getrennt.
        let streamRows = input.rows.compactMap { entry -> TitleListAnchors.Row? in
            guard case .stream(let streamID) = entry.row.anchor, shown.contains(streamID) else { return nil }
            return TitleListAnchors.Row(streamID: streamID, storedTitleKey: entry.row.storedTitleKey)
        }
        let streamIdentities = try TitleListAnchors.identities(
            rows: streamRows, scope: scope, filter: filter, hiddenKeys: hiddenMark, in: modelContext
        ).compactMapValues { TitleListIdentity(sourceID: sourceID, kind: kind, titleKey: $0) }
        let cardRefs = cardStamps.directory ? Set(input.cards?.directories ?? []) : []
        let allDirectoryIdentities = shownRefs.isEmpty && cardRefs.isEmpty ? [:] : try TitleListAnchors.directoryIdentities(
            refs: shownRefs.union(cardRefs), sourceID: sourceID, generation: generation, filter: filter, hiddenKeys: hiddenMark,
            in: modelContext
        )
        // Nur gezeigte Favoriten-Refs zählen für Faltung und Beweis (Rasterkarten ändern nie, welche Favoriten zählen).
        let directoryIdentities = allDirectoryIdentities.filter { shownRefs.contains($0.key) }
        let shownDirectory = Self.shownDirectoryIdentities(rows: input.rows, sourceID: sourceID, identities: directoryIdentities)
        // Der Gone-Teil beider Formen, lokal vollständig (Regel 7).
        let gone = try input.withGone ? groupGone(
            input, scope: scope, filter: filter, shown: GoneShown(
                streams: shown, streamKeys: Set(streamIdentities.values.map(\.titleKey)), refs: shownRefs, directory: shownDirectory
            ), hiddenMark: hiddenMark, budget: &budget, retryExceeded: retryExceeded, generation: generation
        ) : GoneOutcome()
        // Die Faltung über schlanke Werte.
        let (entries, rowIdentities) = Self.foldEntries(
            input, shownStreams: shown, shownRefs: shownRefs, streamIdentities: streamIdentities, shownDirectory: shownDirectory, gone: gone
        )
        // Die Karten erst jetzt, für die Plätze, die der Bedarf verlangt.
        let exposed = Self.exposeCards(
            entries: entries, demand: input.request.demand,
            source: CardSource(sourceID: sourceID, channels: channelRows, series: seriesRows, gone: gone)
        )
        // Die Kennungen der geladenen Karten (Raster) aus derselben Klammer; nur für Formen mit gültigem Stempel.
        let cardIdentities = try cardIdentities(
            input, scope: scope, filter: filter, hiddenMark: hiddenMark, stamps: cardStamps, directories: allDirectoryIdentities
        )
        // Wich ein Stempel mitten in der Lesung ab, war die Kennung nicht stabil: Favoritenformen verwerfen den Stand.
        guard try groupStampsCurrent(input) else { return nil }
        return GroupClamp(
            generation: generation, hiddenMark: hiddenMark, entries: entries, rowIdentities: rowIdentities, exposed: exposed,
            cardIdentities: cardIdentities, failure: gone.failure
        )
    }

    /// Faltet beide Formen **gemeinsam** über schlanke Werte (gezeigte Anker, Identitäten, entfernte Zeilen); gibt die Einträge und die
    /// Identität je gezeigter Zeile zurück. Rein, ohne Abruf; bei einem Gruppenfehler sind die entfernten Zeilen leer.
    private static func foldEntries( // swiftlint:disable:this function_parameter_count
        _ input: GroupInput, shownStreams: Set<String>, shownRefs: Set<SeriesDirectoryRef>,
        streamIdentities: [String: TitleListIdentity], shownDirectory: [UUID: TitleListIdentity], gone: GoneOutcome
    ) -> ([TitleFavoriteListing.Entry], [UUID: TitleListIdentity]) {
        let listing = FavoriteListingInput(
            sourceID: input.sourceID, rows: input.rows, shownStreams: shownStreams, shownDirectories: shownRefs
        )
        let shownRows = listing.shownRows
        var rowIdentities: [UUID: TitleListIdentity] = [:]
        for row in shownRows {
            switch row.anchor {
            case .stream(let id): rowIdentities[row.id] = streamIdentities[id]
            case .series: rowIdentities[row.id] = shownDirectory[row.id]
            }
        }
        let entries = TitleFavoriteListing.fold(
            rows: shownRows, removed: gone.stream.removed + gone.directory.removed
        ) { rowIdentities[$0.id] }
        return (entries, rowIdentities)
    }

    /// Die Kennungen der Rasterkarten: je Form nur mit gültigem Stempel **vorher und nachher** (eine nur für Karten angefragte Form mit
    /// ungültigem Stempel lässt deren Kennungen weg, die Favoriten bleiben unberührt).
    private func cardIdentities( // swiftlint:disable:this function_parameter_count
        _ input: GroupInput, scope: ChannelFetch.Scope, filter: GenerationLockFilter, hiddenMark: Set<HiddenGroupKey>,
        stamps: (stream: Bool, directory: Bool), directories: [SeriesDirectoryRef: TitleListIdentity]
    ) throws -> TitleListAnchors.CardIdentities? {
        guard let cards = input.cards else { return nil }
        let sourceID = input.sourceID
        let kind = input.kind
        let byStream = stamps.stream ? try TitleListAnchors.identities(
            rows: cards.streams, scope: scope, filter: filter, hiddenKeys: hiddenMark, in: modelContext
        ).compactMapValues { TitleListIdentity(sourceID: sourceID, kind: kind, titleKey: $0) } : [:]
        let byDirectory = stamps.directory ? directories.filter { Set(cards.directories).contains($0.key) } : [:]
        let after = try cardStampsCurrent(input)
        return TitleListAnchors.CardIdentities(
            byStream: after.stream ? byStream : [:], byDirectory: after.directory ? byDirectory : [:]
        )
    }

    /// Was die Gone-Teile als „gezeigt“ kennen: die gezeigten Streams und ihre Kennungen, die gezeigten Verzeichnis-Refs und die Identitäten
    /// der gezeigten Verzeichniszeilen (je Zeile, mit K1).
    private struct GoneShown {
        let streams: Set<String>
        let streamKeys: Set<String>
        let refs: Set<SeriesDirectoryRef>
        let directory: [UUID: TitleListIdentity]
    }

    /// Das Ergebnis des Gone-Teils: beide Formen oder der Grund, warum es sie nicht gibt (dann beide leer).
    struct GoneOutcome {
        var stream = TitleFavoriteGoneListing.Part.empty
        var directory = TitleFavoriteGoneListing.Part.empty
        var failure: TitleFavoriteGroupReading.FailReason?
    }

    /// Beide Gone-Formen **lokal vollständig**, ohne etwas zu falten (Regel 7). Scheitert ein Schritt, sind **beide** Formen leer und `failure`
    /// nennt den Grund; ein Abbruch wird geworfen, nie zu einem Fehler.
    private func groupGone( // swiftlint:disable:this function_parameter_count
        _ input: GroupInput, scope: ChannelFetch.Scope, filter: GenerationLockFilter, shown: GoneShown,
        hiddenMark: Set<HiddenGroupKey>, budget: inout TitleGoneBudget, retryExceeded: Bool, generation: UUID?
    ) throws -> GoneOutcome {
        var outcome = GoneOutcome()
        if retryExceeded {
            outcome.failure = .budget
            return outcome
        }
        do {
            outcome.stream = try TitleFavoriteGoneListing.streamPart(
                rows: input.rows, shownStreams: shown.streams, shownKeys: shown.streamKeys,
                scope: scope, filter: filter, hiddenKeys: hiddenMark, budget: &budget, in: modelContext
            )
            if input.goneDirectoryNeeded {
                outcome.directory = try TitleFavoriteGoneListing.directoryPart(
                    rows: input.rows, shownRefs: shown.refs, shownKeys: Set(shown.directory.values.map(\.titleKey)),
                    sourceID: input.sourceID, generation: generation, filter: filter, hiddenKeys: hiddenMark,
                    budget: &budget, in: modelContext
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch is TitleGoneBudget.Exceeded {
            outcome = GoneOutcome(failure: .budget)
        } catch {
            // Ein Abbruch darf nie als Lesefehler durchgehen, auch wenn der Store ihn als anderen Fehler meldet.
            if Task.isCancelled { throw CancellationError() }
            outcome = GoneOutcome(failure: .read)
        }
        try Task.checkCancellation()
        return outcome
    }

    /// Die Stempel der **fachlich beteiligten Favoritenformen**: Kennungen der Art, bei der M3U-Serie das Verzeichnis und, wenn entfernte
    /// Fassungen gelesen werden, eine abgeschlossene Verzeichnis-Heilung (eine offene baut das Verzeichnis neu auf; ein Anker, den es heute
    /// nicht führt, wäre dann nicht „entfernt“, sondern noch nicht neu gebaut). Angefragte Rasterkarten zählen hier nie.
    private func groupStampsCurrent(_ input: GroupInput) throws -> Bool {
        if input.usesStream, try !ChannelFetch.hasCurrentTitleKeys(sourceID: input.sourceID, kind: input.kind, in: modelContext) {
            return false
        }
        if input.usesDirectory {
            guard try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: input.sourceID, in: modelContext) else { return false }
            if input.goneDirectoryNeeded, try TitleFavoriteGoneRead.directoryHealPending(sourceID: input.sourceID, in: modelContext) {
                return false
            }
        }
        return true
    }

    /// Die Stempel der **nur für Rasterkarten** angefragten Formen: Ein ungültiger Stempel nimmt diesen Karten die Kennung, sonst nichts.
    private func cardStampsCurrent(_ input: GroupInput) throws -> (stream: Bool, directory: Bool) {
        guard let cards = input.cards else { return (false, false) }
        var stream = false
        var directory = false
        if !cards.streams.isEmpty {
            stream = try ChannelFetch.hasCurrentTitleKeys(sourceID: input.sourceID, kind: input.kind, in: modelContext)
        }
        if input.kind == .series, !cards.directories.isEmpty {
            directory = try ChannelFetch.hasCurrentSeriesDirectoryTitleKeys(sourceID: input.sourceID, in: modelContext)
        }
        return (stream, directory)
    }

    private static func goneBudget(_ seams: FavoriteListingSeams) -> TitleGoneBudget {
        #if DEBUG
        if let capacity = seams.goneBudgetCapacity { return TitleGoneBudget(capacity: capacity) }
        #endif
        return TitleGoneBudget()
    }

    /// Die Prüfnähte erreichen die Lesung nur in Debug-Builds; im Release-Build sind sie nicht gebunden.
    private static func generationReader(_ seams: FavoriteListingSeams) -> ChannelFetch.GenerationReader? {
        #if DEBUG
        seams.generationReader
        #else
        nil
        #endif
    }

    private static func channelFetch(_ seams: FavoriteListingSeams) -> (@Sendable (FetchDescriptor<CachedChannel>) throws -> [CachedChannel])? {
        #if DEBUG
        seams.fetch
        #else
        nil
        #endif
    }

    /// Die Identitäten der gezeigten Verzeichnis-Zeilen, die die Faltung führt: Identität der Verzeichnis-Lesung und K1 (dieselbe Regel
    /// wie das Deck, an einer Stelle in `TitleFavoriteMembership`). Eine Quelle für die Faltung und für den Vertreterbedarf.
    private static func shownDirectoryIdentities(
        rows: [FavoriteListingRow], sourceID: UUID, identities: [SeriesDirectoryRef: TitleListIdentity]
    ) -> [UUID: TitleListIdentity] {
        var result: [UUID: TitleListIdentity] = [:]
        for entry in rows where entry.isDirectoryForm {
            guard case .series(let seriesKey, let group) = entry.row.anchor,
                  let identity = identities[SeriesDirectoryRef(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey)],
                  TitleFavoriteMembership.storedKeyAgrees(entry.row.storedTitleKey, titleKey: identity.titleKey)
            else { continue }
            result[entry.row.id] = identity
        }
        return result
    }

    // MARK: - Karten für die gewählten Plätze

    /// Die Zeilen, aus denen Karten entstehen können: die gezeigten Favoriten und die Vertreter der entfernten Fassungen.
    private struct CardSource {
        let sourceID: UUID
        let channels: [CachedChannel]
        let series: [CachedSeries]
        let gone: GoneOutcome
    }

    private static func card(_ row: CachedChannel) -> CachedChannelSnapshot {
        CardBuildProbe.noteBuilt()
        return CachedChannelSnapshot(copying: row)
    }

    private static func card(_ row: CachedSeries) -> CachedSeriesSnapshot { seriesCard(row) }

    /// **Bedarfsgerechte Ausgabe** (Regel 10), **nach** der endgültigen Faltung: `.count` und `.titles` bauen keine Karte; `.cards(nil)`
    /// baut alle (gezeigte Zeilen, dann Vertreter ohne eigene Zeile); `.cards(limit:)` nur die Karten der Vertreter auf den Plätzen unter
    /// `limit`. Die Reihenfolge der Listen ist in allen Fällen dieselbe.
    private static func exposeCards(entries: [TitleFavoriteListing.Entry], demand: TitleFavoriteGroupDemand, source: CardSource) -> Exposed {
        guard case .cards(let limit) = demand else { return Exposed() }
        var streamIDs: Set<String>?
        var refs: Set<SeriesDirectoryRef>?
        var keys: Set<String>?
        if let limit {
            var placedStreams = Set<String>()
            var placedRefs = Set<SeriesDirectoryRef>()
            let placed = entries.prefix(max(limit, 0))
            for entry in placed {
                switch entry.representative {
                case .stream(let id): placedStreams.insert(id)
                case .series(let key, let group):
                    placedRefs.insert(SeriesDirectoryRef(sourceID: source.sourceID, groupTitle: group, seriesKey: key))
                }
            }
            streamIDs = placedStreams
            refs = placedRefs
            keys = Set(placed.compactMap { $0.representativeIsMember ? nil : $0.identity?.titleKey })
        }
        func wanted(_ id: String) -> Bool { streamIDs?.contains(id) ?? true }
        func wanted(_ ref: SeriesDirectoryRef?) -> Bool { ref.map { refs?.contains($0) ?? true } ?? false }
        var exposed = Exposed()
        let shownStreams = Set(source.channels.map(\.streamID))
        exposed.channels = source.channels.filter { wanted($0.streamID) }.map(card)
        let goneChannels = (source.gone.stream.representativeChannels + source.gone.directory.representativeChannels)
            .filter { !shownStreams.contains($0.streamID) && wanted($0.streamID) }
        exposed.channels += goneChannels.map(card)
        let shownRefs = Set(source.series.map { SeriesDirectoryRef(sourceID: source.sourceID, groupTitle: $0.groupTitle, seriesKey: $0.seriesKey) })
        exposed.series = source.series.filter {
            wanted(SeriesDirectoryRef(sourceID: source.sourceID, groupTitle: $0.groupTitle, seriesKey: $0.seriesKey))
        }.map(card)
        let goneSeries = (source.gone.stream.representativeDirectories + source.gone.directory.representativeDirectories).filter {
            let ref = SeriesDirectoryRef(sourceID: source.sourceID, groupTitle: $0.groupTitle, seriesKey: $0.seriesKey)
            return !shownRefs.contains(ref) && wanted(ref)
        }
        // Vertreter einer entfernten Fassung mit der Abbildung der Fassungsliste: gespeicherter `sortTitle` als Sortierschlüssel.
        exposed.series += goneSeries.map(TitleFreeVersionScan.snapshot)
        let representatives = source.gone.stream.representatives
        exposed.representatives = keys.map { keys in representatives.filter { keys.contains($0.key) } } ?? representatives
        return exposed
    }

    // MARK: - Zusammenbau

    /// Baut aus dem Ergebnis der Klammer die Ausgabe. Rein, ohne Abruf.
    private static func assembleGroup(_ input: GroupInput, clamp: GroupClamp) -> TitleFavoriteGroupReading {
        var titles = Set<GridFormIdentity>()
        if input.request.demand == .titles {
            for entry in clamp.entries {
                guard let identity = entry.identity else { continue }
                for form in entry.origins.keys { titles.insert(GridFormIdentity(identity: identity, form: form)) }
            }
        }
        let gone: TitleFavoriteGroupReading.Gone = input.withGone ? (clamp.failure.map { .failed($0) } ?? .included) : .notRead
        return TitleFavoriteGroupReading(
            star: input.request.star,
            stand: TitleFavoriteStand(
                sourceID: input.sourceID, kind: input.kind, generation: clamp.generation, hiddenMark: clamp.hiddenMark
            ),
            listing: .bundled(
                entries: clamp.entries, channels: clamp.exposed.channels, series: clamp.exposed.series,
                generation: clamp.generation, hiddenMark: clamp.hiddenMark
            ),
            rowIdentities: clamp.rowIdentities, representatives: clamp.exposed.representatives, titles: titles,
            cardIdentities: clamp.cardIdentities, gone: gone
        )
    }

    // MARK: - Ungebündelt

    /// Ungebündelt (Wächter, Rückfall bei nicht aktuellem Stempel): **dieselben sperrbewussten Basisleser wie heute**, jede Zeile ein
    /// Eintrag, kein Ankerabruf, kein Gone-Teil, keine Identität. Die Basisleser bauen ihre Karten selbst (sie sind die Bestandsleser);
    /// der Bedarf schneidet nur die Ausgabe.
    private func unbundledGroup(
        _ request: TitleFavoriteGroupRequest, rows: [FavoriteListingRow],
        keys: (streams: [FavoriteLookupKey], series: [FavoriteSeriesKey])
    ) async throws -> TitleFavoriteGroupReading {
        // Die Schlüssel stammen aus der einen Erfassung; die Basisleser lesen die Favoriten-Tabelle nicht noch einmal.
        let channels = try favoriteChannelSnapshots(
            keys: keys.streams, kind: request.kind, sourceID: request.sourceID, locks: request.locks
        )
        let series = request.kind == .series
            ? try await favoriteSeriesSnapshots(keys: keys.series, sourceID: request.sourceID, locks: request.locks) : []
        let input = FavoriteListingInput(sourceID: request.sourceID, rows: rows, channels: channels, series: series)
        let shownRows = input.shownRows
        var exposedChannels: [CachedChannelSnapshot] = []
        var exposedSeries: [CachedSeriesSnapshot] = []
        if case .cards(let limit) = request.demand {
            let entries = TitleFavoriteListing.Reading.unbundled(rows: shownRows, channels: [], series: []).entries
            let placed = limit.map { Array(entries.prefix(max($0, 0))) } ?? entries
            var streamIDs = Set<String>()
            var refs = Set<SeriesDirectoryRef>()
            for entry in placed {
                switch entry.representative {
                case .stream(let id): streamIDs.insert(id)
                case .series(let key, let group):
                    refs.insert(SeriesDirectoryRef(sourceID: request.sourceID, groupTitle: group, seriesKey: key))
                }
            }
            exposedChannels = limit == nil ? channels : channels.filter { streamIDs.contains($0.streamID) }
            exposedSeries = limit == nil ? series : series.filter { SeriesDirectoryRef($0).map(refs.contains) ?? false }
        }
        return TitleFavoriteGroupReading(
            star: request.star, stand: nil,
            listing: .unbundled(rows: shownRows, channels: exposedChannels, series: exposedSeries),
            rowIdentities: [:], representatives: [:], titles: [], cardIdentities: nil, gone: .notRead
        )
    }
}

#if DEBUG
/// Zählt jede Karte (`CachedChannelSnapshot`, `CachedSeriesSnapshot`) an **der Stelle, an der sie entsteht** (nur Tests): der Nachweis, dass
/// `.count` und `.titles` keine bauen und `.cards(limit:)` höchstens `limit`, auch nicht im Beweis (Einzelweg) oder im Bestandsleser.
struct CardBuildProbe: Sendable {
    var built: (@Sendable () -> Void)?
    @TaskLocal static var current: CardBuildProbe?
    static func noteBuilt() { current?.built?() }
}
#else
enum CardBuildProbe {
    @inline(__always) static func noteBuilt() {}
}
#endif
