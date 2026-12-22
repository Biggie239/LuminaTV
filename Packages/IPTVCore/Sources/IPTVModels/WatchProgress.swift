import Foundation
import SwiftData

@Model
public final class WatchProgress {
    public var id: UUID = UUID()
    public var streamID: String = ""
    public var positionSeconds: Double = 0
    public var durationSeconds: Double = 0
    public var updatedAt: Date = Date()
    /// Teil der Fortschritts-Identität (Muster `FavoriteChannel.sourceID`, PR #24/#26): ohne
    /// Quellen-Scoping würden zwei Quellen mit derselben `streamID` denselben Fortschritt teilen.
    /// ID-Verweis statt `@Relationship` (gleiches Muster wie `FavoriteChannel`).
    public var sourceID: UUID?
    /// Teil der Fortschritts-Identität: Xtream vergibt Live-/VOD-/Serien-IDs in GETRENNTEN
    /// Nummernkreisen — `streamID` allein kollidiert quer über die Kinds (Kanal 42, Film 42 und
    /// Serie 42 können koexistieren). Raw-String statt Enum wegen der `#Predicate`-Enum-
    /// Limitation (Muster `CachedChannel.kindRawValue`); additiv mit Default (synced Modell —
    /// CloudKit erlaubt nur additive Änderungen, Regel 5).
    public var kindRawValue: String = ChannelKind.live.rawValue
    /// DEPRECATED (B-440, PR #66): Profil-Scoping ist durch die aktive Quelle abgelöst — nicht mehr
    /// gelesen/geschrieben (immer `nil`). Bleibt nur, damit das CloudKit-synced Schema gegenüber
    /// Bestands-Stores unverändert bleibt (wie `Source.lastRefreshedAt`).
    public var profileID: UUID?
    /// Abschluss-Marker („fertig geschaut", PR #28): Serienfolgen behalten ab 95 % einer bekannten
    /// Dauer einen Marker, damit Detailseiten „Gesehen" und die nächste Folge bestimmen können.
    /// Andere Inhaltsarten löschen ihren Fortschritt weiterhin. `progress`/`recent`/Home blenden
    /// fertige Marker als „kein Resume" aus, bis erneutes Anschauen sie reaktiviert. Additiv mit
    /// Default (Regel 5).
    public var finished: Bool = false
    /// Nutzer-Kuratierung „Aus Weiterschauen entfernen" (B-436): blendet den Titel aus der
    /// Weiterschauen-Rail aus, OHNE die Zeile/Position zu löschen (synced, additiv). Bewusst
    /// getrennt von `finished` (=zu Ende geschaut), damit beide unabhängig sind. Erneutes Abspielen
    /// (`WatchProgressRepository.record`) setzt den Marker zurück auf `false` (Netflix-Verhalten) —
    /// „Entfernen" ist also nicht endgültig. Additiv mit Default (synced Modell, Regel 5).
    public var hiddenFromContinueWatching: Bool = false
    /// Titel-Snapshot (B-213): der Home-Join (Weiterschauen-Rail) verknüpft Fortschritt normal
    /// über `streamID`+`sourceID`+`kind` gegen `CachedChannel` — für Serien-EPISODEN gibt es
    /// dort aber bewusst KEINEN Treffer (Episoden werden nicht gecacht, nur die Serie selbst,
    /// siehe Architecture.md). Ohne eigenen Titel würde die Zeile im Rail unsichtbar bleiben
    /// (v1-Grenze aus PR #28). Getragen wird der bereits kombinierte Anzeige-Titel
    /// (`"Serie — Episode"`, Muster `PlayableItem(episode:)`) — NUR für Episoden-Fortschritt
    /// gefüllt; Kanal-/Film-Fortschritt lässt das Feld `nil`, der Join über `CachedChannel`
    /// liefert dort weiterhin Titel/Artwork. Additiv mit Default (synced Modell, Regel 5).
    public var displayTitle: String?
    /// Serientitel OHNE Episoden-Zusatz (B-213) — separat von `displayTitle`, weil der cache-only
    /// Artwork-Lookup (`RailArtworkStore`/`TitleEnrichmentStore`, Design-Doc-Entscheidung 2) über den
    /// TMDB-Suchschlüssel der SERIE sucht, nicht über den kombinierten Anzeige-Titel (der würde
    /// nie treffen). Best-effort: liefert der `seriesInfo`-Panel-Titel beim TMDB-Overlay-Aufruf
    /// einen leicht abweichenden Namen als den hier gemerkten Listen-Titel, bleibt die Karte
    /// beim Gradient-Fallback (kein Fehlerzustand, siehe `RailArtworkStore`-Doku). Additiv mit
    /// Default (synced Modell, Regel 5).
    public var episodeSeriesTitle: String?
    /// Container-Extension der Episode (B-213): der Direct-Resume-Tap
    /// im Weiterschauen-Rail (`HomeScreen.playEpisode`) baut das `PlayableItem` NEU aus dieser
    /// Zeile — ohne die Extension fällt `StreamURLResolver` auf den `"mp4"`-Default zurück
    /// (`StreamURLResolver.resolveXtream`), was Episoden mit anderem Container (z.B. `.mkv`)
    /// beim Resume bricht. Nur für Episoden-Fortschritt gefüllt (Muster `displayTitle`/
    /// `episodeSeriesTitle`), Kanal-/Film-Fortschritt lässt das Feld `nil` — dort baut
    /// `HomeScreen` das `PlayableItem` ohnehin aus dem frischen `CachedChannel`, der seine eigene
    /// Extension trägt. Additiv mit Default (synced Modell, Regel 5).
    public var containerExtension: String?
    /// **Titel-Kennung** (B-908 P3, Plan 3.5/§19 K1): die Kennung des Titels, zu dem dieser Stand
    /// gehört — dieselbe Zeichenkette wie `CachedChannel.titleKey`. Additiv und optional (synced
    /// Modell, Regel 5); alte Builds ignorieren das Feld. **Sie wird nur gesetzt, solange sie leer
    /// ist, und nie überschrieben** (K1): Eine Zeile mit gesetzter Kennung wechselt den Titel nie.
    /// Der Anker (`streamID`) bleibt die Fassung, in der der Stand entstand.
    ///
    /// **Schreibzugriff nur über den Trichter `SyncedTitleFields`** (Plan §21.2): Der Setter ist auf
    /// das Modul eingeschränkt, bis die Funktion freigeschaltet ist (`TitleGroupingReleaseGate`).
    public internal(set) var titleKey: String?
    /// Staffel- und Folgennummer (B-908 P3): Folgen-Fortschritt trug bisher weder Staffel noch
    /// Nummer; ohne sie lässt sich eine Folge über mehrere Fassungen derselben Serie nicht
    /// zusammenführen. Nur für Folgen gesetzt, nur gefüllt wo sie bekannt sind (nie geraten).
    /// Schreibzugriff nur über `SyncedTitleFields`.
    public internal(set) var seasonNumber: Int?
    public internal(set) var episodeNumber: Int?
    /// Kennung der **Elternserie** einer Xtream-Folge (B-908 P3, Nutzerentscheid U2): Eine Xtream-Folge
    /// hat keine Katalogzeile unter ihrer Nummer; ihr Anker ist die Serienzeile. Additiv und optional
    /// (synced Modell, Regel 5), anfangs leer, Schreibzugriff nur über `SyncedTitleFields`.
    public internal(set) var parentSeriesStreamID: String?

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .live }
        set { kindRawValue = newValue.rawValue }
    }

    public init(
        streamID: String,
        sourceID: UUID? = nil,
        kind: ChannelKind = .live,
        positionSeconds: Double = 0,
        durationSeconds: Double = 0,
        finished: Bool = false,
        displayTitle: String? = nil,
        episodeSeriesTitle: String? = nil,
        containerExtension: String? = nil
    ) {
        self.streamID = streamID
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.updatedAt = Date()
        self.finished = finished
        self.displayTitle = displayTitle
        self.episodeSeriesTitle = episodeSeriesTitle
        self.containerExtension = containerExtension
    }
}
