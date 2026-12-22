import Foundation
import SwiftData

/// Lokaler EPG-Cache-Eintrag (Sendungsinfo) für einen Kanal.
/// NICHT über CloudKit synchronisiert — reiner Lesecache, jederzeit neu befüllbar.
@Model
public final class CachedProgramme {
    // Beschleunigt die Now/Next-Punktabfragen der Kanalliste (Fetch nach channelTvgID bzw.
    // channelTvgID+stop). Modell ist rein lokal (nie CloudKit) — Migration bleibt lightweight.
    // `[sourceID, generation]` ergänzt (B-600 PR 2): Die Aufräum- und Umschwenk-Löschungen
    // filtern über Quelle und Generation. Ohne diesen Index wären das vier Volltabellen-Scans je
    // erfolgreichem Refresh — bei sechsstelligen Beständen genau das, was Regel 7 verbietet. Der
    // führende `sourceID`-Vergleich trägt in allen vier Prädikaten, auch bei `generation != …`.
    // `#Index` ist Metadaten, die Migration bleibt lightweight.
    #Index<CachedProgramme>(
        [\.channelTvgID], [\.channelTvgID, \.stop], [\.sourceID, \.generation]
    )

    public var channelTvgID: String = ""
    public var title: String = ""
    public var desc: String?
    public var start: Date = Date()
    public var stop: Date = Date()
    /// Quelle, aus der diese Sendung importiert wurde — ermöglicht, bei einem Quellen-Refresh
    /// nur die eigenen Sendungen zu ersetzen. Additiv (Default `nil`), nicht CloudKit-relevant
    /// (dieses Modell liegt ohnehin in der lokalen Config).
    public var sourceID: UUID?

    /// Generation dieses Import-Durchlaufs (B-600) — die Grundlage des atomaren Umschwenkens.
    ///
    /// **Wozu das da ist:** Früher löschte der EPG-Import die alten Sendungen ZU BEGINN und schrieb
    /// danach neu. Jeder Fehler dazwischen — ein gepackter Feed, eine Fehlerseite, ein Absturz —
    /// hinterließ einen leeren oder halben Programmführer, obwohl vorher ein vollständiger da war.
    /// Jetzt schreibt der Import unter einer neuen Generation NEBEN den Bestand und schaltet erst
    /// am Ende um; misslingt er, wird die Generation verworfen und der alte Stand bleibt unberührt.
    ///
    /// **Sichtbar ist genau eine Generation je Quelle:** die in
    /// `CachedSourceMeta.activeProgrammeGeneration` genannte, plus `nil` für Altbestand aus der Zeit
    /// vor diesem Feld. Zeilen mit einer FREMDEN Generation sind Reste eines abgebrochenen Laufs und
    /// damit automatisch unsichtbar.
    ///
    /// **Nie direkt fetchen.** Jede Leseabfrage läuft über `ProgrammeFetch` in `IPTVSync` — sonst
    /// mischen sich Reste abgebrochener Läufe ins Bild, und genau das wäre unbemerkt falsch. Additiv
    /// (Default `nil`), Migration bleibt lightweight; nicht CloudKit-relevant.
    public var generation: UUID?

    public init(
        channelTvgID: String = "",
        title: String = "",
        desc: String? = nil,
        start: Date = Date(),
        stop: Date = Date(),
        sourceID: UUID? = nil,
        generation: UUID? = nil
    ) {
        self.channelTvgID = channelTvgID
        self.title = title
        self.desc = desc
        self.start = start
        self.stop = stop
        self.sourceID = sourceID
        self.generation = generation
    }
}
