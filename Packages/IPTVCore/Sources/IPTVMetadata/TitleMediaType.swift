import Foundation

/// Medienart eines Katalogtitels — steuert, welche Suche (`movie` vs. `series`) und welcher
/// Cache-Bereich gilt. Auch der Cache-Schlüssel in `CachedTitleEnrichment` nutzt den `rawValue`
/// als Diskriminator (Film 42 ≠ Serie 42 — die Nummernräume beider Arten sind unabhängig).
///
/// Früher `TMDBMediaType`; seit B-822 (PR 6) quellenneutral benannt. Die `rawValue`s (`movie`,
/// `tv`) bleiben **unverändert**: Sie stehen in gespeicherten Suchschlüsseln und Cache-Zeilen.
public enum TitleMediaType: String, Sendable, Equatable, CaseIterable {
    case movie
    case tv
}
