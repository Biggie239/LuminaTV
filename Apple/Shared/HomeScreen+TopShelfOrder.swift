import SwiftUI
import OSLog
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf

// B-908 P6-5-2a (Plan §30.b F): Der Auftrag der Top-Shelf-Bühne. Nicht tvOS-gebunden und synchron (kein `await` zwischen
// Karten, Identitäten, Erfassung und Marke), damit ein gehosteter Test ihn prüft; nur das Schreiben bleibt im tvOS-Publisher.

extension HomeContent {
    /// **Der Auftrag der Bühne.** Ohne Betriebsart (Tor zu oder Schalter aus): die gezeigten Karten wie heute, ohne Erfassung,
    /// ohne eine Abfrage mehr. In Betriebsart:
    /// - **Weiterschauen:** Sind der Sperrstand der gezeigten Reihen und der Sperrstand der Bühne (`topShelfLocks`, kennt keinen
    ///   offenen Zustand) gleich, gelten die gezeigten Karten. Sonst läuft der Blocklauf aus P6-4 **noch einmal unter dem
    ///   Sperrstand der Bühne**, nur über Filme, bis 10 bühnentaugliche Karten stehen (derselbe Code, kein zweiter).
    /// - **Entdecken:** `selectDiscover` löst die gezeigten Kandidaten in Blöcken zu 50 unter dem Sperrstand der Bühne auf, bis
    ///   8 neue Titel stehen; Weiterschauen hat Vorrang (E25).
    /// - Der Auftrag trägt die Erfassung von jetzt und die Ausblendungsmarke, gebildet aus demselben Stand wie die Karten (der
    ///   `@Query` der ausgeblendeten Gruppen), und die Basis (die gezeigten Karten) als Rückfall ohne Bündelung.
    func topShelfOrder() -> TopShelfStageMapping.Order {
        let shown = shownRailData
        let shownContinue = shown.homeRails.first { $0.id == HomeRail.continueRailID }?.cards ?? []
        let shownDiscover = shown.discoverRails.flatMap(\.cards)
        let mode = TitleListMode.current
        guard mode.isGrouping, let sourceID = activeSourceID else {
            return .plain(continueCards: shownContinue, discoverCards: shownDiscover)
        }
        let signpost = TopShelfOrderSignpost.begin()
        defer { TopShelfOrderSignpost.end(signpost) }
        let stage = parentalControl.topShelfLocks
        // Erfassung und Marke im selben synchronen Zug wie die Karten (kein `await` bis zum Ende).
        let capture = TitleListCapture.fresh(sourceID: sourceID, parentalControl: parentalControl, mode: mode)
        let mark = TitleListHiddenMark.mark(rows: hiddenGroups, sourceIDs: [sourceID])
        let policy = EnrichmentPolicy.standard
        let continueCards = TopShelfStageMapping.needsOwnPass(mode: mode, shown: shown.epoch?.snapshot, stage: stage)
            ? stageContinueCards(mode: mode, locks: stage, policy: policy) : shownContinue
        let identify: ([HomeCard]) -> [TopShelfDeepLink: TitleListIdentity] = { cards in
            stageIdentities(of: cards, locks: stage, mode: mode)
        }
        let continueIdentities = identify(continueCards)
        let continueLinks = TopShelfStageMapping.imageRequests(
            continueCards: continueCards, discoverCards: [], policy: policy, titleIdentity: continueIdentities
        ).map(\.link)
        let taken = Set(continueLinks.compactMap { continueIdentities[$0] })
        let discover = TopShelfStageMapping.selectDiscover(
            shownDiscover, taken: taken, limit: TopShelfStageFile.maxDiscoverEntries, policy: policy, identities: identify
        )
        var identities = continueIdentities
        identities.merge(discover.identities) { first, _ in first }
        return TopShelfStageMapping.Order(
            continueCards: continueCards, discoverCards: discover.cards, identities: identities, capture: capture, hiddenMark: mark,
            basis: TopShelfStageBasis(continueCards: shownContinue, discoverCards: shownDiscover)
        )
    }

    /// Der eigene Durchlauf der Weiterschauen-Regel unter dem Sperrstand der Bühne (nur Filme, bis das Kontingent
    /// bühnentauglicher Karten voll ist).
    private func stageContinueCards(mode: TitleListMode, locks: ContentLockSnapshot, policy: EnrichmentPolicy) -> [HomeCard] {
        let store = artworkStore
        let bound = ContinueStageBound(limit: TopShelfStageFile.maxContinueEntries) { entry in
            continueCards(from: [entry], store: store).first.map { TopShelfStageMapping.imageSource(for: $0, policy: policy) != nil } ?? false
        }
        let entries = foldedContinueEntries(
            from: continueCandidates(locks: locks), unresolvedEpisodeAllowed: { _ in false },
            titles: ContinueTitleMode(mode: mode, locks: locks, stage: bound)
        )
        return continueCards(from: entries, store: store)
    }

    /// Die Titel-Identität je Sprungziel für die Karten (Filme und Xtream-Serien; nie Live), je (Quelle, Art) ein Abruf in
    /// Blöcken zu 50 unter dem Sperrstand der Bühne. Ein Lesefehler oder ein nicht aktueller Stempel heißt: keine Identität,
    /// die Karte ist ihr eigener Titel.
    private func stageIdentities(
        of cards: [HomeCard], locks: ContentLockSnapshot, mode: TitleListMode
    ) -> [TopShelfDeepLink: TitleListIdentity] {
        struct Group: Hashable {
            let sourceID: UUID
            let kind: ChannelKind
        }
        var rows: [Group: [TitleListAnchors.Row]] = [:]
        for card in cards {
            guard let link = TopShelfStageMapping.deepLink(for: card.target),
                  let channel = TopShelfStageMapping.channel(for: card), channel.kind != .live
            else { continue }
            rows[Group(sourceID: link.sourceID, kind: link.kind), default: []]
                .append(TitleListAnchors.Row(streamID: channel.streamID, storedTitleKey: channel.titleKey))
        }
        var result: [TopShelfDeepLink: TitleListIdentity] = [:]
        for (group, groupRows) in rows {
            notifyProbeAnchorCall(isChannels: true)
            guard let reading = try? TitleListAnchors.channels(
                in: modelContext, rows: groupRows, sourceID: group.sourceID, kind: group.kind, locks: locks, mode: mode,
                listing: .rowsAreListed
            ) else { continue }
            for (streamID, identity) in reading.identities {
                if let link = TopShelfDeepLink(kind: group.kind, sourceID: group.sourceID, streamID: streamID) {
                    result[link] = identity
                }
            }
        }
        return result
    }
}

/// Messpunkt „Auftrag der Top-Shelf-Bühne“ (`TopShelfOrder`): ein fester Name, keine Inhalte (Plan §30.o).
enum TopShelfOrderSignpost {
    private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "TopShelfTitles")

    static func begin() -> OSSignpostIntervalState {
        signposter.beginInterval("TopShelfOrder", id: signposter.makeSignpostID())
    }

    static func end(_ state: OSSignpostIntervalState) { signposter.endInterval("TopShelfOrder", state) }
}
