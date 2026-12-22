import Foundation
import SwiftData

/// **Alter TMDB-Folgen-Cache von Version 1.1 (B-628) — seit B-822 (PR 6) ohne Leser und ohne
/// Schreiber.** Bleibt im Schema registriert (additiv), der Inhalt wird von `LegacyEnrichmentPurge`
/// einmalig weggeräumt; Nachfolger ist `CachedSeasonTitleEnrichment`.
///
/// Lokaler Cache für TMDB-**Folgen**-Beschreibungen, eine Zeile je abgerufener Staffel (B-628).
/// Dieselben Regeln wie `CachedEnrichment`: nie über CloudKit synchronisiert (Regel 3), reiner
/// Lesecache, jederzeit neu befüllbar, Ablauf nach 30 Tagen, und nur erfolgreiche Abrufe landen
/// hier.
///
/// **Warum die Staffel die Zeile ist und nicht die Folge:**
/// Abgerufen wird immer eine ganze Staffel, und gelesen wird sie auch immer
/// als Ganzes — es gibt keinen Aufrufer, der eine einzelne Folge nachschlägt. Die Aussage
/// „**diese Staffel wurde in dieser Sprache erfolgreich abgerufen**" hatte in einer Folgen-Tabelle
/// kein Zuhause und musste dreimal hineininterpretiert werden: Eine Staffel ohne Texte, eine
/// Staffel ohne verwertbare Folgennummern und eine leere Antwort erzeugten dort **gar keine
/// Zeilen** und galten deshalb als „nie abgerufen" — mit einem Netzabruf bei jedem Öffnen.
///
/// Mit der Staffel als Zeile gilt ohne Auslegung: **Treffer heißt, die Zeile existiert, die
/// Sprache passt und sie ist nicht abgelaufen.** Ob sie viele, wenige oder gar keine Texte trägt,
/// ist derselbe Fall — „wenig Inhalt", kein Sonderfall.
@Model
public final class CachedSeasonEnrichment {
    #Index<CachedSeasonEnrichment>([\.tmdbID, \.seasonNumber])

    /// TMDB-Kennung der **Serie** — dieselbe, unter der die Serienanreicherung liegt.
    public var tmdbID: Int = 0
    public var seasonNumber: Int = 0
    /// Die Beschreibungen als kodierte Nutzlast (`[SeasonEpisodePlotPayload]` in JSON). Bewusst
    /// nicht als Wörterbuch: SwiftData speichert ein `Data`-Feld unkompliziert, und der Inhalt
    /// wird ohnehin immer komplett gelesen und komplett ersetzt.
    public var payload: Data = Data()
    /// B-781: Der Aufbau der Nutzlast. **Bestandszeilen tragen 1** — das ist der Standardwert
    /// dieser Eigenschaft, und genau den bekommen bei der SwiftData-Migration alle Zeilen, die
    /// vor dieser Version geschrieben wurden. Der Initializer setzt dagegen immer die aktuelle
    /// Version, sodass beim Lesen ohne Auslegung gilt: Alles außer der aktuellen Version ist
    /// abgelaufen und wird einmal neu geholt.
    ///
    /// Nötig, weil Zeilen der Version 1 nur Beschreibungen tragen. Sie *decodieren* zwar
    /// weiterhin, lieferten aber bis zu 30 Tage lang keine Folgentitel — auf dem Bildschirm
    /// nicht von einem Fehler zu unterscheiden. Ein reiner Lesecache darf das kosten.
    public var payloadVersion: Int = 1
    /// Sprache der Texte — getrennt gehalten wie bei `CachedEnrichment`. Nicht optional: Diese
    /// Tabelle ist neu, es gibt keine Bestandszeilen ohne Sprachmarke.
    public var contentLanguageRawValue: String = ""
    public var fetchedAt: Date = Date()

    /// Der Aufbau, den frisch geschriebene Zeilen tragen: Titel **und** Beschreibung je Folge.
    public static let currentPayloadVersion = 2

    public init(
        tmdbID: Int = 0,
        seasonNumber: Int = 0,
        payload: Data = Data(),
        contentLanguageRawValue: String = "",
        fetchedAt: Date = Date(),
        payloadVersion: Int = CachedSeasonEnrichment.currentPayloadVersion
    ) {
        self.tmdbID = tmdbID
        self.seasonNumber = seasonNumber
        self.payload = payload
        self.contentLanguageRawValue = contentLanguageRawValue
        self.fetchedAt = fetchedAt
        self.payloadVersion = payloadVersion
    }
}

/// Ein Eintrag der kodierten Nutzlast. Eigener, kleiner Typ statt eines Wörterbuchs — als JSON
/// ist eine Liste von Paaren handlicher und stabiler als ein Wörterbuch mit Zahlschlüsseln.
public struct SeasonEpisodePlotPayload: Codable, Sendable, Equatable {
    public let episodeNumber: Int
    /// Seit B-781 optional: Eine Folge kann einen Titel haben und keine Beschreibung. Vorher
    /// fielen genau solche Folgen beim Schreiben heraus — mit Titeln wäre das ein Verlust.
    public let title: String?
    public let plot: String?
    /// B-822 (E4): englischer Rückfall, nur bei TheTVDB gefüllt. Optional, damit Nutzlasten ohne
    /// das Feld unverändert lesbar bleiben (`decodeIfPresent`).
    public let fallbackTitle: String?
    public let fallbackPlot: String?

    public init(
        episodeNumber: Int, title: String? = nil, plot: String?,
        fallbackTitle: String? = nil, fallbackPlot: String? = nil
    ) {
        self.episodeNumber = episodeNumber
        self.title = title
        self.plot = plot
        self.fallbackTitle = fallbackTitle
        self.fallbackPlot = fallbackPlot
    }
}
