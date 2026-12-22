import Foundation
import IPTVModels
import IPTVSync

/// Read-only Kontext fürs Player-Overlay (tvOS 8b/9a, B-533④): Poster/Kategorie/Kurzbeschreibung
/// für die Kopfzeile bzw. das Info-Panel, plus ein optionales Live-Zapping-Fenster. Reiner
/// Wert-Typ (Muster `ChannelDetailTarget`, B-432) — entsteht am Aufruf-Ort aus bereits geladenen
/// Werten, löst selbst nie nach. `nil`-Felder blenden den jeweiligen Overlay-Teil aus
/// (Design-Entscheid: kein Platzhalter-Text/-Bild).
///
/// Task 2 (Plumbing): der Typ wird bis in `VLCPlayerControls` durchgereicht, dort aber noch NICHT
/// gerendert — das folgt mit dem 8b-Layout (Task 3). `liveZap` bleibt in dieser Task überall
/// `nil`; die Befüllung folgt erst mit dem Zap-Controller (Task 5/6).
public struct PlayerOverlayContext: Sendable {
    /// Poster- ODER Backdrop-URL, je nachdem was der Aufrufer bereits geladen hat.
    public var posterURL: String?
    /// B-668: **ausschließlich ein Hochformat-Plakat** — nie ein Backdrop.
    ///
    /// `posterURL` darf beides tragen, und die Detailseiten füllen es bewusst mit dem Backdrop auf,
    /// wenn kein Plakat vorliegt. Für das Plakat im Player taugt das nicht: Es wird auf 2:3
    /// beschnitten, und ein Querformatbild darin sieht aus wie ein Fehler. Ein eigenes Feld hält
    /// die Bildart fest, statt sie an der Anzeigestelle zu raten — bleibt es leer, entfällt das
    /// Plakat, und genau das ist die richtige Antwort auf „kein Plakat vorhanden".
    public var portraitPosterURL: String?
    /// Kategorie-/Genre-/Gruppenzeile unter dem Titel (z. B. Genre bei Film/Serie, Sendergruppe
    /// bei Live-Kanälen).
    public var categoryLabel: String?
    /// Kurzbeschreibung fürs Info-Panel (Task 4) — Chip erscheint nur, wenn hier ein Wert steht.
    public var summary: String?
    /// Live-Zapping-Startkontext (Task 5/6) — in Task 2 an jeder Aufrufstelle noch `nil`.
    public var liveZap: LiveZapContext?

    public init(
        posterURL: String? = nil,
        portraitPosterURL: String? = nil,
        categoryLabel: String? = nil,
        summary: String? = nil,
        liveZap: LiveZapContext? = nil
    ) {
        self.posterURL = posterURL
        self.portraitPosterURL = portraitPosterURL
        self.categoryLabel = categoryLabel
        self.summary = summary
        self.liveZap = liveZap
    }
}

/// Live-Zapping-Startkontext (B-533④ Task 5/6): Quelle + Sendergruppe + Startposition/-gesamtzahl
/// im geladenen Fenster — reicht dem künftigen `PlayerZapController` (Task 5), Nachbarn initial zu
/// laden, ohne selbst erst eine DB-Abfrage anzustoßen. In dieser Task nur der Typ; Befüllung folgt
/// mit dem Live-Tap in `ChannelGroupScreen` (Task 6).
public struct LiveZapContext: Sendable {
    public let sourceID: UUID
    public let groupTitle: String?
    public let startIndex: Int
    public let totalCount: Int
    /// Die Reihenfolge der Liste, aus der der Player gestartet wurde (B-903). Das Zappen und die
    /// Player-Senderliste lesen sie von hier und nicht aus den Einstellungen: Der Kontext ist
    /// eingefroren, eine spätere Umstellung (etwa in einem zweiten Fenster) ändert ihn nicht.
    /// **Ohne Vorgabewert** — wer sie vergisst, zappte still in der falschen Reihenfolge.
    public let order: LiveChannelSortOrder

    public init(
        sourceID: UUID, groupTitle: String?, startIndex: Int, totalCount: Int,
        order: LiveChannelSortOrder
    ) {
        self.order = order
        self.sourceID = sourceID
        self.groupTitle = groupTitle
        self.startIndex = startIndex
        self.totalCount = totalCount
    }
}
