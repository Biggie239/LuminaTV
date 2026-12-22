import Foundation
import Observation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Interner Schlüssel für den lokalen Staffel-Read. Er ist Teil von `Request`, das zwischen den
/// tvOS-Grid-Layouts und dem Store weitergereicht wird, daher darf der Typ nicht dateiprivat sein.
struct TVFocusPosterMetadataSeriesScope: Hashable {
    let sourceID: UUID
    let seriesKey: String
    let groupTitle: String?
}

/// Kennung der Lese-Aufgabe einer Fokuszeile: der Speicher und ob der Kartenwert der Karte schon
/// vorliegt. Wechselt Letzteres, liest die Zeile neu (B-902 PR 4a).
struct TVFocusMetadataTaskID: Hashable {
    let store: ObjectIdentifier?
    let hasCardValue: Bool
}

/// Liefert die Fokus-Meta der tvOS-Postergrids ausschließlich aus lokalen Caches. Jede sichtbare
/// Karte fragt genau einmal an; fehlende Werte bleiben memoisiert leer und starten nie einen
/// TMDB-Netzabruf oder eine Katalogsuche. Höchstens vier lokale Reads laufen gleichzeitig.
@MainActor
@Observable
final class TVFocusPosterMetadataStore {
    struct Request: Hashable {
        let title: String
        let mediaType: TitleMediaType
        /// TMDB-Kennung laut Anbieter (`CachedChannelSnapshot.providerTMDBID`) — mit ihr liest die
        /// Fokus-Zeile die Zeile IHRES Titels statt irgendeiner gleichnamigen. M3U-Serien und
        /// Episoden über den Serientitel haben keine; sie lesen die neueste Namenszeile.
        let providerTMDBID: Int?
        let seriesScope: TVFocusPosterMetadataSeriesScope?

        static func catalog(channel: CachedChannelSnapshot, kind: ChannelKind) -> Self? {
            let mediaType: TitleMediaType
            switch kind {
            case .vod:
                mediaType = .movie
            case .series:
                mediaType = .tv
            case .live:
                return nil
            }
            return Self(
                title: channel.name, mediaType: mediaType, providerTMDBID: channel.providerTMDBID,
                seriesScope: nil
            )
        }

        static func series(_ series: CachedSeriesSnapshot) -> Self {
            let scope = series.sourceID.map {
                TVFocusPosterMetadataSeriesScope(
                    sourceID: $0, seriesKey: series.seriesKey, groupTitle: series.groupTitle
                )
            }
            return Self(
                title: series.displayTitle, mediaType: .tv, providerTMDBID: nil,
                seriesScope: scope
            )
        }
    }

    struct Metadata: Equatable {
        let year: Int?
        let seasonCount: Int?

        /// B-972: Ein späterer Lesevorgang füllt leere Stellen; was unter dem Plakat steht, ändert sich nicht.
        func filling(from newer: Self) -> Self {
            Self(year: year ?? newer.year, seasonCount: seasonCount ?? newer.seasonCount)
        }

        var isEmpty: Bool {
            year == nil && seasonCount == nil
        }
    }

    private let loader: CardArtworkLoader
    private let channelCache: ChannelCacheRepository
    private var values: [Request: Metadata] = [:]
    private var completed = Set<Request>()
    private var inFlight = Set<Request>()
    /// Wer auf das Ende eines laufenden Lesens desselben Auftrags wartet.
    private var inFlightWaiters: [Request: [CheckedContinuation<Void, Never>]] = [:]
    private var activeLoads = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private static let maximumConcurrentLoads = 4

    /// Der Lader ist der app-weite (`ArtworkLoaderProvider.loader`): Er trägt die eine Leseregel und
    /// die in der Sitzung zurückgewiesenen Kennungen, die ein eigener Cache-Zugriff nicht kennte.
    init(container: ModelContainer, loader: CardArtworkLoader) {
        self.loader = loader
        channelCache = ChannelCacheRepository.make(modelContainer: container)
    }

    func metadata(for request: Request) -> Metadata? {
        // B-902 PR 4a: TMDB ist ab Werk an, ohne Schalter — kein Opt-out, das geladene Werte verbergen
        // müsste.
        values[request]
    }

    func loadIfNeeded(_ request: Request) async {
        // Ein neuer Auftrag prallt nicht an einem laufenden ab, sondern wartet ihn
        // ab und prüft danach selbst. Sonst verbrauchte ein später storniertes Lesen den einzigen
        // Anstoß, den die Karte beim Eintreffen ihres Kartenwerts gibt.
        while inFlight.contains(request) {
            await withCheckedContinuation { continuation in
                inFlightWaiters[request, default: []].append(continuation)
            }
            guard !Task.isCancelled else { return }
        }
        guard !completed.contains(request) else { return }
        inFlight.insert(request)
        var didFinishLoad = false
        defer {
            inFlight.remove(request)
            // Eine beim Warten auf einen Slot oder während eines Cache-Reads abgebrochene
            // SwiftUI-Task darf den Schlüssel nicht dauerhaft sperren. Erscheint die Karte
            // wieder, darf ihre Fokus-Meta erneut aus dem lokalen Cache geladen werden.
            if didFinishLoad {
                completed.insert(request)
            }
            // Erst nach dem Vermerk wecken: Die Wartenden sehen „fertig" oder lesen selbst.
            inFlightWaiters.removeValue(forKey: request)?.forEach { $0.resume() }
        }
        await acquireLoadSlot()
        defer { releaseLoadSlot() }
        guard !Task.isCancelled else { return }

        // B-902 PR 4a: die Zeile samt Güte der Zuordnung — Jahr und Wertung folgen `TMDBCardRules`.
        let match: TMDBMatch?
        if let identity = EnrichmentIdentity(
            title: request.title, mediaType: request.mediaType, providerTMDBID: request.providerTMDBID
        ) {
            match = await loader.cachedMatch(identity)
        } else {
            match = nil
        }
        guard !Task.isCancelled else { return }

        let seasonCount: Int?
        if let scope = request.seriesScope,
           let seasons = try? await channelCache.seriesSeasonNumbers(
               sourceID: scope.sourceID, seriesKey: scope.seriesKey, groupTitle: scope.groupTitle
           ),
           !seasons.isEmpty {
            seasonCount = seasons.count
        } else {
            seasonCount = nil
        }
        guard !Task.isCancelled else { return }

        // Die Wertung kommt nicht von hier, sondern aus `CardFaceHolds` (B-972): Abzeichen und Fokuszeile
        // lasen sonst zwei Stände und konnten verschiedene Zahlen zeigen.
        let metadata = Metadata(
            year: TMDBCardRules.year(match: match, providerYear: nil),
            seasonCount: seasonCount
        )
        if !metadata.isEmpty {
            values[request] = values[request]?.filling(from: metadata) ?? metadata
        }
        // Artwork- und Fokus-Meta-Lookups starten parallel. Ist der lokale Detail-Cache beim
        // ersten Fokus noch leer, kann der Artwork-Loader ihn unmittelbar danach füllen; ein
        // leerer Treffer bleibt deshalb bewusst erneut ladbar statt ihn dauerhaft zu memoieren.
        // „Fertig" heißt seit B-902 PR 4a: **die TMDB-Zeile wurde gelesen.** Eine
        // lokale Staffelzahl sagt nichts darüber, ob der TMDB-Cache
        // inzwischen gefüllt ist — mit ihr als Kriterium blieb die Zeile nach einem kalten Treffer
        // auf dem alten Stand. Den erneuten Lesevorgang stößt die Karte an, sobald ihr Kartenwert
        // eintrifft (`RailArtworkStore.hasCardValue`).
        didFinishLoad = match != nil
    }

    private func acquireLoadSlot() async {
        guard activeLoads >= Self.maximumConcurrentLoads else {
            activeLoads += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseLoadSlot() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            activeLoads -= 1
        }
    }
}
