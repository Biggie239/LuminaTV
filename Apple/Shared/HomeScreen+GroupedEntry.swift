import Foundation
import SwiftData
import SwiftUI
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-908 P4e-1: die Hände und Rechnungen des gruppierten Einstiegs der Trend-Karten (Plan §28.2). Der Ablauf selbst
// liegt in `GroupedEntry.swift`; hier steht nur, was von der Startseite gelesen und geschrieben wird.
extension HomeContent {
    /// Die Welt von jetzt (Zähler und Tor), ein Wert für Ticket und Prüfung.
    func groupedEntryWorld(sourceID: UUID) -> GroupedEntryWorld {
        GroupedEntryWorld.current(
            sourceID: sourceID, parentalControl: parentalControl, coordinator: sourceSwitchCoordinator, router: router
        )
    }

    func trendingHands(ref: TrendingCardRef) -> GroupedEntryHands {
        let container = modelContext.container
        return GroupedEntryHands(
            world: { groupedEntryWorld(sourceID: ref.sourceID) },
            holder: { trendingReservation.holder },
            release: { trendingReservation.release($0) },
            isSubjectOpen: {
                movieTarget == nil && seriesTarget == nil && m3uSeriesTarget == nil && trendingChoice == nil
                    && currentSource(ref.sourceID) != nil
            },
            subject: { trendingSubject(ref) },
            read: { [parentalControl] candidates in
                await GroupedEntryReading.live(
                    container: container, locks: parentalControl.lockEpoch.snapshot, candidates: candidates
                )
            }
        )
    }

    static func trendingCardID(mediaType: TitleMediaType, entryID: Int) -> String {
        "trending|\(mediaType.rawValue)|\(entryID)"
    }

    /// **Der Auslöser von jetzt**: die Karte in der **tatsächlich angezeigten** Trend-Reihe (unter der
    /// Lese-Epoche von jetzt), die Generation des Trend-Speichers und der Ausblendungszustand. `nil`: Die Karte ist
    /// nicht mehr in der Reihe (Reihe aktualisiert, Sperre, Quelle).
    func trendingSubject(_ ref: TrendingCardRef) -> GroupedEntrySubject? {
        let id = Self.trendingCardID(mediaType: ref.mediaType, entryID: ref.entry.id)
        guard shownRailData.trendingRails.contains(where: { rail in rail.cards.contains { $0.id == id } }) else { return nil }
        return trendingRailStore.subject(
            cardID: id, hidden: GroupedEntryHidden.fingerprint(GroupedEntryHidden.rows(sourceID: ref.sourceID, in: modelContext))
        )
    }

    /// Die Quelle von jetzt (aus dem Speicher, nicht aus einem Stand vor dem Warten).
    func currentSource(_ id: UUID) -> Source? {
        try? modelContext.fetch(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id })).first
    }

    /// Der Basisweg **von jetzt**: Nachweis unter dem Sperrstand von jetzt, Quelle und Ausblendungen von jetzt (K4).
    func trendingBase(
        ref: TrendingCardRef, resolution: TrendingResolution
    ) -> GroupedEntryRouting.Base<TrendingSelectionOutcome> {
        let optionalSourceID: UUID? = ref.sourceID
        guard let source = currentSource(ref.sourceID),
              let proven = try? resolution.proven(in: modelContext, sourceID: ref.sourceID, locks: currentLockEpoch.snapshot),
              let hiddenRows = try? modelContext.fetch(FetchDescriptor<HiddenGroup>(
                  predicate: #Predicate { $0.sourceID == optionalSourceID }
              ))
        else { return GroupedEntryRouting.Base(outcome: nil, candidates: nil) }
        let groupKind: ChannelKind = ref.mediaType == .movie ? .vod : .series
        let hiddenKeys = Set(hiddenRows.filter { $0.kind == groupKind }.map {
            HiddenGroupKey(sourceID: ref.sourceID, kind: groupKind, groupTitle: foldedGroupTitle($0.groupTitle))
        })
        let isHidden: (String?) -> Bool = { groupTitle in
            hiddenKeys.contains(HiddenGroupKey(
                sourceID: ref.sourceID, kind: groupKind, groupTitle: foldedGroupTitle(groupTitle)
            ))
        }
        return GroupedEntryRouting.Base(
            outcome: TrendingSelectionRouting.decide(
                resolution: proven, source: SourceSnapshot(copying: source), isGroupHidden: isHidden
            ),
            candidates: GroupedEntryCandidates.make(resolution: proven, isGroupHidden: isHidden)
        )
    }

    /// Das Ziel der gewählten Fassung — dieselben Sprungziele wie ein direkter Treffer.
    func trendingOutcome(ref: TrendingCardRef, landing: GroupedEntryPick.Landing) -> TrendingSelectionOutcome? {
        guard let source = currentSource(ref.sourceID) else { return nil }
        // Die Gruppe des Ziels muss jetzt nachweislich sichtbar sein; sonst gilt der neu gerechnete Basisweg.
        guard !GroupedEntryHidden.isHidden(landing, rows: GroupedEntryHidden.rows(sourceID: ref.sourceID, in: modelContext))
        else { return nil }
        let snapshot = SourceSnapshot(copying: source)
        switch landing {
        case .channel(let channel):
            let target = ChannelDetailTarget(channel: channel, source: snapshot)
            return channel.kind == .vod ? .movie(target) : .xtreamSeries(target)
        case .directory(let series):
            return .m3uSeries(M3USeriesDetailTarget(series: series, source: snapshot))
        }
    }
}

/// Trägt die Antwort des ersten Wartepunkts (Abgleich) vom Warten in die Basisrechnung.
@MainActor final class TrendingResolutionBox {
    var value: TrendingResolution?
}

extension TrendingRailStore {
    /// Der Auslöser einer Trend-Karte: Kennung, Epoche (Reset, Quellenabgleich), Identität der veröffentlichten Liste und
    /// Ausblendungszustand. Ein Ort für Ansicht und Tests.
    func subject(cardID: String, hidden: [String]) -> GroupedEntrySubject {
        GroupedEntrySubject(id: cardID, generation: epoch, hidden: hidden, list: listGeneration)
    }
}
