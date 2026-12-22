import Foundation
import SwiftData

/// Lokales Serien-Verzeichnis für M3U-Quellen (B-425): eine Zeile pro (sourceID, groupTitle,
/// seriesKey) — Grundlage der Serien-Karten im Gruppen-Grid, damit der Serien-Tab Serien statt
/// tausender Einzelepisoden zeigt. Gepflegt beim Import in `replaceChannels(...)` aus den ohnehin
/// im Speicher liegenden DTOs (Muster `CachedChannelGroup`, kein Extra-Scan). Die Heilung für
/// Bestands-Installationen steht in `SeriesDirectoryReheal` und wird vom
/// `SeriesDirectoryHealCoordinator` (oder ausdrücklich) angestoßen — seit B-615 nie vom Lesen.
///
/// NICHT über CloudKit synchronisiert — reiner, aus `CachedChannel` ableitbarer Cache
/// (Quelle der Wahrheit bleibt `CachedChannel.seriesKey`; jederzeit neu berechenbar).
@Model
public final class CachedSeries {
    // Fenster-Abfrage des Gruppen-Grids: Filter sourceID+groupTitle, Sortierung displayTitle —
    // der zusammengesetzte Index deckt beides (Lehre aus B-430: nie ungedeckte Fenster-Scans).
    // B-439: ein Index auf die Erst-Sichtungsposition. Er deckt BEIDE Richtungen, weil eine
    // umgekehrte Sortierung denselben Index rückwärts liest (B-715).
    // B-612: `generation` direkt nach `sourceID` und damit vor Gruppen- und Sortierspalte —
    // dieselbe Positionsbegründung wie bei `CachedChannel` (ein Gleichheits-Filter darf nicht
    // zwischen die Sortierspalten geraten). Serien-Grids sind paginiert und sortiert, also gilt
    // hier dieselbe Deckungspflicht wie beim Kanal-Fenster.
    #Index<CachedSeries>(
        [\.sourceID, \.generation, \.groupTitle, \.displayTitle],
        // B-724: dieselbe Spaltenfolge auf den Sortiertitel. Der `displayTitle`-Index darüber
        // bleibt und trägt die Rückfall-Sortierung, solange der Stempel der Quelle nicht auf der
        // aktuellen Fassung steht — beide Wege sind jederzeit gedeckt (Begründung ausführlich am
        // Kanal-Index).
        [\.sourceID, \.generation, \.groupTitle, \.sortTitle],
        [\.sourceID, \.generation, \.groupTitle, \.importOrder],
        // B-726: Datum zuerst, Position als Gleichstands-Auflösung — genau die Spaltenfolge, die
        // die Datumssortierung des Serien-Rasters liest. Der `importOrder`-Index darüber bleibt
        // und trägt weiterhin die alphabetischen und die reinen Positions-Wege; beide sind damit
        // jederzeit gedeckt (Begründung ausführlich am Kanal-Index).
        [\.sourceID, \.generation, \.groupTitle, \.firstSeenAt, \.importOrder],
        // Schmaler Lösch-Index für Nachlauf und Waisen-Räumung, analog `CachedChannel`.
        [\.sourceID, \.generation],
        // B-908: Fassungen eines Titels (M3U-Serienverzeichnis) als Punktzugriff; die Generation
        // filtert die wenigen Treffer nach.
        [\.sourceID, \.titleKey]
    )

    public var sourceID: UUID?
    /// `nil` = „Ohne Gruppe"-Sammel-Bucket (wie `CachedChannelGroup.groupTitle`).
    public var groupTitle: String?
    /// Normalisierte Serien-Identität (siehe `SeriesGrouping.derive`).
    public var seriesKey: String = ""
    /// Anzeigeform (Original-Casing der ersten gesehenen Episode).
    public var displayTitle: String = ""
    /// **Der sichtbare Serientitel als Sortierschlüssel** (B-724) — `TitleSanitizer.displayTitle`
    /// über `displayTitle`. Begründung wie bei `CachedChannel.sortTitle`: Angezeigt wird seit B-716
    /// der kurze Titel, sortiert wurde weiter nach der Anbieter-Schreibweise.
    ///
    /// Leer heißt: vor B-724 geschrieben — dann greift der Stempel und es gilt `displayTitle`.
    public var sortTitle: String = ""
    /// Logo der ersten Episode — Platzhalter-Artwork, bis TMDB (Detailseite) etwas Besseres hat.
    public var logoURL: String?
    public var episodeCount: Int = 0
    /// Erst-Sichtungs-Reihenfolge der Serie. Seit B-715 trägt sie beide Richtungen — dieselbe
    /// Regel wie im Filme-Raster: „Neueste zuerst" aufsteigend, „Älteste zuerst" absteigend.
    /// Additiv, Default 0; lokales Cache-Modell (nie CloudKit) — Migration unkritisch (B-425).
    public var importOrder: Int = 0
    /// **Der Name ist historisch, die Bedeutung ist es seit B-726 PR 2 nicht mehr — und das ist
    /// die eine Stelle, die das trägt; andere Stellen verweisen hierher, statt es zu wiederholen.**
    ///
    /// Bis B-726 PR 1 stand hier tatsächlich der Erst-Sichtungs-Zeitpunkt der Serie. Seit PR 2
    /// bedeutet der Wert **„wann diese Serie zuletzt eine eindeutig neue Episode bekommen hat"**
    /// (`ChannelCacheRepository+SeriesEpisodeMemory.swift`). Eine wirklich neue Serie ist darin nur
    /// noch ein Spezialfall: Ihre erste Episode zählt ebenfalls als „neue Episode" und stempelt sie
    /// (`SeriesFirstSeenStamping.stamp(for:)`).
    ///
    /// **Umbenannt wird trotzdem nichts** — weder diese Spalte noch die DTO-Eigenschaft
    /// `CachedSeriesSnapshot.firstSeenAt`. Beide sind persistiert bzw. leiten sich direkt daraus
    /// ab; eine Umbenennung einer persistierten Eigenschaft ohne Migrationsplan verwürfe die Spalte
    /// und ließe JEDE Serie JEDER Quelle ohne Datum zurück, bis der Nutzer die Quelle einzeln
    /// aktualisiert — eine sichtbare Verschlechterung für alle, als Preis für einen besseren Namen.
    ///
    /// **`nil` heißt weiterhin „kein belegter Neuzugang seit Beobachtungsbeginn"** und ist deshalb
    /// ausdrücklich KEIN fehlender Wert, sondern eine Aussage: Diese Serie ist entweder älter als
    /// alles, was die App selbst beobachtet hat, oder ihr letzter Neuzugang liegt vor dem Start der
    /// Beobachtung. In der Datumssortierung landet sie damit hinter jedem gestempelten Zugang, und
    /// innerhalb dieses Topfes entscheidet weiter die Playlist-Position (`importOrder`).
    ///
    /// **Warum es diesen Wert überhaupt gibt** (B-726): Die feste Annahme „neue Titel stehen vorn"
    /// stimmt gemessen für die Filme beider Testquellen, aber nicht für die Serien der einen — Testanbieter B
    /// pflegt seine Serienlisten alphabetisch und hängt Neuzugänge UNTEN an, Testanbieter A oben. Eine
    /// einzige feste Leserichtung kann für beide nicht gelten; ein eigener Stempel muss nicht raten.
    ///
    /// Additiv, Default `nil`; lokales Cache-Modell (nie CloudKit) — Migration unkritisch (B-425).
    /// Bestände ohne Stempel behalten bis zum nächsten Aktualisieren genau das bisherige Verhalten.
    public var firstSeenAt: Date?
    // **`lastImportOrder` ist mit B-715 ersatzlos entfallen.** Das Feld hielt die Position der
    // LETZTEN Episode einer Serie und trug bis B-708 die Gegenrichtung der Sortierung. Seit beide
    // Richtungen aus der Erst-Sichtung entstehen, hatte es keinen Leser mehr — nur noch zwei
    // Schreiber (Import und Heilung) und einen Index, der bei jedem Import über zehntausende
    // Zeilen mitgepflegt wurde, ohne je eine Abfrage zu decken. Der Vermerk bleibt stehen, damit
    // ein späterer Leser den verschwundenen Wert nicht für ein Versehen hält.
    /// Generation dieser Zeile (B-612) — Bedeutung wie `CachedChannel.generation`. Das Verzeichnis
    /// wird im selben Vorgang wie die Kanäle aufgebaut und muss deshalb am selben Marker hängen;
    /// sonst blieben beim Umschalten Serienkarten eines alten Bestands neben neuen Episoden stehen.
    public var generation: UUID?

    /// **Serienbeschreibung aus der ersten Episodenzeile mit Text** (B-809) — übernommen aus
    /// `CachedChannel.plot` beim Verzeichnis-Aufbau. Additiv, Default `nil`; lokales Cache-Modell.
    public var plot: String?

    /// **Titel-Kennung** (B-908, `TitleIdentity`) des Verzeichniseintrags — nur `n:`-Formen, weil
    /// das M3U-Verzeichnis keine TMDB-Nummer trägt. Leer heißt „wird nicht zusammengefasst".
    /// Gültig erst mit dem Stempel `CachedSourceMeta.seriesDirectoryTitleKeyVersion`
    /// (Muster `CachedChannel.titleKey`). Additiv, Default `""`; lokales Cache-Modell.
    public var titleKey: String = ""

    public init(
        sourceID: UUID?,
        groupTitle: String? = nil,
        seriesKey: String = "",
        displayTitle: String = "",
        sortTitle: String? = nil,
        logoURL: String? = nil,
        episodeCount: Int = 0,
        importOrder: Int = 0,
        firstSeenAt: Date? = nil,
        generation: UUID? = nil,
        plot: String? = nil,
        titleKey: String = ""
    ) {
        self.titleKey = titleKey
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.seriesKey = seriesKey
        self.displayTitle = displayTitle
        self.sortTitle = sortTitle ?? displayTitle
        self.logoURL = logoURL
        self.episodeCount = episodeCount
        self.importOrder = importOrder
        self.firstSeenAt = firstSeenAt
        self.generation = generation
        self.plot = plot
    }
}
