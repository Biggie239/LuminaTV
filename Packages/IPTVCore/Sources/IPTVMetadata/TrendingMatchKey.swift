import Foundation

/// **Der dauerhafte Schlüssel des gespeicherten Beliebt-Abgleichs einer Quelle** (B-826) — alles,
/// was das Ergebnis ändern kann, in einer Form, die einen Neustart überlebt. Die Datei
/// (`TrendingMatchFileStore`) gilt nur bei exakter Gleichheit.
///
/// **Warum nicht der Schlüssel des Arbeitsspeicher-Memos:** Dort steht der Sitzungszähler
/// `DetailCatalogGeneration`, der bei jedem Start bei 0 beginnt und nach einem Neustart nichts
/// mehr sagt. Hier stehen stattdessen die dauerhaften Katalog-Generationen (UUIDs aus
/// `CachedSourceMeta`) und der Ableitungsstempel der Serien.
///
/// **Bewusst nicht im Schlüssel:** Opt-in, Token und Sprache (die Liste ist sprachunabhängig) sowie
/// ausgeblendete Gruppen — Letztere wendet der Reihenbau wie bisher beim Anzeigen an, ein
/// Ausblenden braucht keinen neuen Abgleich.
public struct TrendingMatchKey: Codable, Equatable, Hashable, Sendable {
    public let sourceID: UUID
    /// Aktive Film-Generation (`.vod`). `nil` = noch nie umgeschaltet.
    public let vodGeneration: UUID?
    /// Aktive Serien-Generation (`.series`). `nil` = noch nie umgeschaltet.
    public let seriesGeneration: UUID?
    /// Gespeicherte Ableitungsversion der Serien (`CatalogDurableState.derivationVersion`): Die
    /// Nachpflege verändert Serien-Schlüssel unter derselben Generation.
    public let seriesDerivationVersion: Int
    /// `fetchedAt` der Wochenliste, gegen die abgeglichen wurde. Der Lader rundet auf ganze
    /// Sekunden; wer ihn oder die Tests ändert, darf keine Bruchteile einführen.
    public let listFetchedAt: Date

    public init(
        sourceID: UUID, vodGeneration: UUID?, seriesGeneration: UUID?,
        seriesDerivationVersion: Int, listFetchedAt: Date
    ) {
        self.sourceID = sourceID
        self.vodGeneration = vodGeneration
        self.seriesGeneration = seriesGeneration
        self.seriesDerivationVersion = seriesDerivationVersion
        self.listFetchedAt = listFetchedAt
    }
}
