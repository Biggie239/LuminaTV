import Foundation
import SwiftData
import IPTVModels

/// Folgen im TMDB-Cache für 2.0, **eine Zeile je Staffel** (B-902) — Muster
/// `TitleEnrichmentStore+Episodes`, **nicht verdrahtet** bis PR 5. Nie CloudKit, 30 Tage, je
/// Inhaltssprache getrennt, nur erfolgreiche Abrufe. Zusätzlich das Standbild je Folge (F14).
extension TMDBTitleStore {
    /// Eigenes Tor je Speicherart: Ein gemeinsames mit einem anderen Speicher ließe unabhängige Serien
    /// aufeinander warten, deren Nummern zufällig gleich sind. Nicht `private`: Tests halten das Tor
    /// an, um die Schreibphase gezielt zu stoppen.
    static let episodeWriteGate = EpisodePlotWriteGate()

    /// Die zwischengespeicherten Titel und Beschreibungen **einer Staffel**.
    ///
    /// **`nil` heißt „nicht (mehr) gültig abgerufen", eine LEERE Liste heißt „abgerufen, aber ohne
    /// Texte"** — der Unterschied entscheidet, ob beim nächsten Öffnen erneut abgerufen wird.
    public func cachedEpisodePlots(
        tmdbID: Int,
        season: Int,
        contentLanguage: MetadataContentLanguage = .current,
        maxAge: TimeInterval = TMDBTitleStore.defaultMaxAge,
        now: Date = Date()
    ) throws -> [SeasonEpisodePlot]? {
        guard let row = try seasonRow(tmdbID: tmdbID, season: season, contentLanguage: contentLanguage) else {
            return nil
        }
        // Eine Zeile mit anderem Nutzlast-Aufbau gilt als abgelaufen (einmaliger Neuabruf).
        guard row.payloadVersion == CachedTMDBSeason.currentPayloadVersion else { return nil }
        guard now.timeIntervalSince(row.fetchedAt) <= maxAge else { return nil }
        // Eine unlesbare Nutzlast gilt wie eine fremde Version als abgelaufen — nicht
        // als leere Staffel, die den Neuabruf bis zum Ablauf verhindert.
        guard let entries = try? JSONDecoder().decode([TMDBSeasonEpisodePayload].self, from: row.payload) else {
            return nil
        }
        return entries.map {
            SeasonEpisodePlot(
                seasonNumber: season, episodeNumber: $0.episodeNumber, title: $0.title, plot: $0.plot,
                fallbackTitle: $0.fallbackTitle, fallbackPlot: $0.fallbackPlot, stillURL: $0.stillURL
            )
        }
    }

    /// Schreibt das Ergebnis eines Abrufs für eine Staffel und **ersetzt vollständig**, was für
    /// diese Serie, Staffel und Sprache gespeichert war (eine zurückgezogene Folge soll
    /// verschwinden). Eine Staffel ohne verwertbare Folgen legt trotzdem eine Zeile an: Der Abruf
    /// hat stattgefunden, und das muss der nächste Besuch sehen können.
    public func storeEpisodePlots(
        _ plots: [SeasonEpisodePlot],
        tmdbID: Int,
        season: Int,
        contentLanguage: MetadataContentLanguage = .current,
        now: Date = Date()
    ) async throws {
        // Eine Folge kommt mit, sobald sie einen Titel, eine Beschreibung oder ein Standbild hat.
        let entries = plots
            .filter { $0.seasonNumber == season }
            .compactMap { episode -> TMDBSeasonEpisodePayload? in
                let title = episode.title.flatMap { $0.isEmpty ? nil : $0 }
                let plot = episode.plot.flatMap { $0.isEmpty ? nil : $0 }
                let fallbackTitle = episode.fallbackTitle.flatMap { $0.isEmpty ? nil : $0 }
                let fallbackPlot = episode.fallbackPlot.flatMap { $0.isEmpty ? nil : $0 }
                let still = episode.stillURL.flatMap { $0.isEmpty ? nil : $0 }
                guard title != nil || plot != nil || fallbackTitle != nil || fallbackPlot != nil || still != nil else {
                    return nil
                }
                return TMDBSeasonEpisodePayload(
                    episodeNumber: episode.episodeNumber, title: title, plot: plot,
                    fallbackTitle: fallbackTitle, fallbackPlot: fallbackPlot, stillURL: still
                )
            }
        let payload = (try? JSONEncoder().encode(entries)) ?? Data()

        let key = EpisodePlotWriteGate.Key(
            tmdbID: tmdbID, season: season, contentLanguageRawValue: contentLanguage.rawValue
        )
        try Task.checkCancellation()
        try await Self.episodeWriteGate.withExclusiveAccess(for: key) { [self] in
            try Task.checkCancellation()
            try await storeEpisodePlotsLocked(
                payload, tmdbID: tmdbID, season: season, contentLanguage: contentLanguage, now: now
            )
        }
        TMDBStoreEpoch.bump()
    }

    private func storeEpisodePlotsLocked(
        _ payload: Data, tmdbID: Int, season: Int, contentLanguage: MetadataContentLanguage, now: Date
    ) throws {
        if let row = try seasonRow(tmdbID: tmdbID, season: season, contentLanguage: contentLanguage) {
            row.payload = payload
            row.payloadVersion = CachedTMDBSeason.currentPayloadVersion
            row.fetchedAt = now
        } else {
            modelContext.insert(CachedTMDBSeason(
                tmdbID: tmdbID, seasonNumber: season, payload: payload,
                contentLanguageRawValue: contentLanguage.rawValue, fetchedAt: now
            ))
        }
        try modelContext.saveUnlessResetting()
    }

    private func seasonRow(
        tmdbID: Int, season: Int, contentLanguage: MetadataContentLanguage
    ) throws -> CachedTMDBSeason? {
        let language = contentLanguage.rawValue
        var descriptor = FetchDescriptor<CachedTMDBSeason>(
            predicate: #Predicate {
                $0.tmdbID == tmdbID && $0.seasonNumber == season && $0.contentLanguageRawValue == language
            }
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }
}
