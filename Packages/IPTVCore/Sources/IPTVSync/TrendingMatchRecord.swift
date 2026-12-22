import Foundation

/// **Der gespeicherte Abgleich einer Quelle — nur Kennungen, nie Katalogzeilen** (B-826).
///
/// Zu jedem Titel der Beliebtheitsliste (`tmdbID`) steht hier, WELCHE Katalogzeilen ihn getroffen
/// haben: bei Filmen und Xtream-Serien die `streamID`s, bei M3U-Serien die Verzeichnis-Identität
/// (`groupTitle` + `seriesKey`). Namen, Beschreibungen, Poster- und Stream-Adressen stehen bewusst
/// NICHT darin; nach einem Neustart baut `TrendingMatchRehydrator` die Zeilen aus dem Katalog neu auf.
/// Eine Adresse, die nie in die Datei gelangt, kann dort auch nicht mit Zugangsdaten stehen — das
/// ist die Antwort auf den Sicherheitsbefund zu PR #581, ohne eine Prüfheuristik.
///
/// **Die Felder sind eine Positivliste** (`TrendingMatchRecordTests` hält sie per `Mirror` fest):
/// Wer ein Feld ergänzt, muss diese Entscheidung bewusst neu treffen.
///
/// **Ohne Treffer fehlt der Eintrag.** Ein vollständig berechnetes Ergebnis ganz ohne Treffer ist
/// ein gültiger, leerer Datensatz — er wird gespeichert, damit der Kaltstart nicht erneut scannt.
public struct TrendingMatchRecord: Sendable, Equatable, Codable {
    /// Film oder Xtream-Serie: die `streamID`s der Fassungen, in der Reihenfolge des Abgleichs,
    /// ohne Dubletten.
    public struct StreamMatch: Sendable, Equatable, Codable {
        public let tmdbID: Int
        public let streamIDs: [String]

        public init(tmdbID: Int, streamIDs: [String]) {
            self.tmdbID = tmdbID
            self.streamIDs = streamIDs
        }
    }

    /// Identität einer M3U-Serie im Verzeichnis. Der Gruppentitel gehört dazu: Er trägt den Index
    /// der Wiederherstellung (`SeriesFetch.byIdentity`).
    public struct DirectoryIdentity: Sendable, Equatable, Codable {
        public let groupTitle: String?
        public let seriesKey: String

        public init(groupTitle: String?, seriesKey: String) {
            self.groupTitle = groupTitle
            self.seriesKey = seriesKey
        }
    }

    /// Eine Serie der Liste: je nach Quelle über `streamIDs` (Xtream) ODER `directory` (M3U) —
    /// die jeweils andere Liste ist leer.
    public struct SeriesMatch: Sendable, Equatable, Codable {
        public let tmdbID: Int
        public let streamIDs: [String]
        public let directory: [DirectoryIdentity]

        public init(tmdbID: Int, streamIDs: [String], directory: [DirectoryIdentity]) {
            self.tmdbID = tmdbID
            self.streamIDs = streamIDs
            self.directory = directory
        }
    }

    public let movies: [StreamMatch]
    public let series: [SeriesMatch]

    public init(movies: [StreamMatch], series: [SeriesMatch]) {
        self.movies = movies
        self.series = series
    }

    /// Baut den Datensatz aus den Ergebnissen des Abgleichs, in Rangfolge der Liste. `.miss` und
    /// ein Ergebnis der falschen Art (ein Film in der Serienliste) lassen den Eintrag weg.
    public init(
        resolvedMovies: [(tmdbID: Int, resolution: TrendingResolution)],
        resolvedSeries: [(tmdbID: Int, resolution: TrendingResolution)]
    ) {
        self.movies = resolvedMovies.compactMap { tmdbID, resolution in
            guard case .movie(let snapshots) = resolution else { return nil }
            return StreamMatch(tmdbID: tmdbID, streamIDs: Self.uniqueStreamIDs(snapshots.map(\.streamID)))
        }
        self.series = resolvedSeries.compactMap { tmdbID, resolution in
            switch resolution {
            case .xtreamSeries(let snapshots):
                return SeriesMatch(
                    tmdbID: tmdbID, streamIDs: Self.uniqueStreamIDs(snapshots.map(\.streamID)),
                    directory: []
                )
            case .m3uSeries(let snapshots):
                return SeriesMatch(tmdbID: tmdbID, streamIDs: [], directory: snapshots.map {
                    DirectoryIdentity(groupTitle: $0.groupTitle, seriesKey: $0.seriesKey)
                })
            case .movie, .miss:
                return nil
            }
        }
    }

    private static func uniqueStreamIDs(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
