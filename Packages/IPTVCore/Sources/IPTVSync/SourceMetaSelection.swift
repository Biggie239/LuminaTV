import Foundation
import SwiftData
import IPTVModels

/// Die Marker-Arten einer Quelle: je eine Katalogart (`ChannelKind.allCases`) und der Programmführer
/// (B-939). Jede Art hat ihren eigenen Marker auf der Meta-Zeile — und damit auch ihre eigene
/// Zeilenwahl.
public enum MetaMarkerArt: Hashable, Sendable {
    case catalog(ChannelKind)
    case programme

    /// Alle Arten. Über `allCases`, damit eine vierte Katalogart hier nicht vergessen werden kann.
    public static var all: [MetaMarkerArt] { ChannelKind.allCases.map { .catalog($0) } + [.programme] }
}

extension CachedSourceMeta {
    /// Der Marker dieser Art auf DIESER Zeile.
    func marker(for art: MetaMarkerArt) -> UUID? {
        switch art {
        case .catalog(let kind): activeChannelGeneration(for: kind)
        case .programme: activeProgrammeGeneration
        }
    }

    /// Übernimmt die Art-Aussage der Zeile `source` **als Einheit** auf diese Zeile: Marker und alles,
    /// was denselben Bestand beschreibt (B-724-Regel „eine Zeile"). Katalog: Sortier- und
    /// Kennungsstempel, bei `.live` die Nummern-Flagge, bei `.series` der Verzeichnis-Stempel.
    /// Programmführer: Herkunft, Programm-Zeitstempel, der Status des letzten Abrufs und die Listenmarke
    /// der Kennungsliste (B-905 Stufe 2, W6) — sie gilt nur neben genau dem Marker, mit dem sie
    /// geschrieben wurde.
    ///
    /// Je Feld einzeln gemischt stünde ein Stempel neben einem Marker, zu dem er nicht gehört.
    func adopt(_ art: MetaMarkerArt, from source: CachedSourceMeta) {
        switch art {
        case .catalog(let kind):
            setActiveChannelGeneration(source.activeChannelGeneration(for: kind), for: kind)
            setSortTitleVersion(source.sortTitleVersion(for: kind), for: kind)
            setTitleKeyVersion(source.titleKeyVersion(for: kind), for: kind)
            if kind == .live { liveHasChannelNumbers = source.liveHasChannelNumbers }
            if kind == .series { seriesDirectoryTitleKeyVersion = source.seriesDirectoryTitleKeyVersion }
        case .programme:
            activeProgrammeGeneration = source.activeProgrammeGeneration
            programmeChannelListGeneration = source.programmeChannelListGeneration
            epgOriginRaw = source.epgOriginRaw
            lastProgrammeRefreshAt = source.lastProgrammeRefreshAt
            lastProgrammeAttemptAt = source.lastProgrammeAttemptAt
            lastProgrammeAttemptID = source.lastProgrammeAttemptID
            lastProgrammeFailureRaw = source.lastProgrammeFailureRaw
        }
    }
}

/// **Die eine Zeilenwahl für Marker** (B-939): Leser, Zusammenführung, Statusschreiber und alle
/// Prüfungen, die wissen müssen „was sieht der Leser?", fragen hier.
///
/// **Regel:** Gewählt wird die **jüngste Zeile, die für diese Art einen Marker trägt**, sonst die
/// jüngste Zeile überhaupt.
///
/// **Warum so:** Seit B-612 heißt „kein Marker" auf der gelesenen Zeile praktisch immer „leerer
/// Bestand" — generationslose Zeilen werden nach dem ersten Umschwenk geräumt. Die jüngste Zeile ohne
/// Marker zu lesen hieße also, einen vorhandenen Bestand unsichtbar zu machen (Katalog) oder den
/// gemeinsamen Altpool statt der eigenen Generation zu lesen (Programmführer), nur weil irgendein
/// Schreiber eine neuere Duplikat-Zeile angelegt hat. Die Zusammenführung hat den Marker einer älteren
/// Zeile schon immer gerettet; der Leser folgt ihr jetzt, damit er auch ohne vorherige Zusammenführung
/// dasselbe sieht — und die Zusammenführung den sichtbaren Stand nie ändert.
///
/// **Entscheidungsregel bei Gleichstand** (gleich junge Zeilen, gleiche Art):
/// 1. verschiedene Marker: **die kleinste Marker-UUID** (Vergleich der Großschreibung-Hexform);
/// 2. gleicher Marker oder keiner: die Zeile mit der kleinsten `persistentModelID` (typisierte Ordnung).
///
/// **Warum die kleinste Marker-UUID:** Sie hängt nur am Inhalt der Zeilen, nicht an der Fetch-
/// oder Einfügereihenfolge, und braucht keinen Zusatzzustand. Bessere Gründe für die eine oder die
/// andere Generation gibt es nicht — beide sind gleich jung —, wichtig ist allein, dass Leser und
/// Zusammenführung dieselbe nehmen. Die zweite Stufe wird nur erreicht, wenn auch der Marker gleich
/// ist; dann unterscheiden sich die Zeilen höchstens in Stempeln, und die Wahl bleibt stabil, solange
/// beide Zeilen gespeichert sind.
public enum SourceMetaSelection {

    /// Die gewählte Zeile aus `rows` (Reihenfolge der Eingabe ohne Bedeutung).
    ///
    /// **Öffentlich, damit die App-Oberfläche auf ihren beobachteten `@Query`-Zeilen dieselbe Wahl trifft**
    /// (B-939): Jeder Leser eines Markers oder eines an ihn gebundenen Feldes (Herkunft, Stempel,
    /// Fingerabdruck) wählt hier.
    public static func selectMetaRow(for art: MetaMarkerArt, among rows: [CachedSourceMeta]) -> CachedSourceMeta? {
        let withMarker = rows.filter { $0.marker(for: art) != nil }
        if let chosen = withMarker.min(by: { precedes($0, $1, for: art) }) { return chosen }
        return youngest(among: rows)
    }

    /// Die jüngste Zeile, ohne Rücksicht auf Marker — der Überlebende einer Zusammenführung und die
    /// Rückfall-Wahl. Gleichstand: kleinste `persistentModelID`.
    static func youngest(among rows: [CachedSourceMeta]) -> CachedSourceMeta? {
        rows.min { precedes($0, $1, for: nil) }
    }

    /// Liest alle Zeilen der Quelle und wählt. Reine Lesung: verändert den Kontext nicht.
    static func selectMetaRow(
        for art: MetaMarkerArt, sourceID: UUID, in context: ModelContext
    ) throws -> CachedSourceMeta? {
        let rows = try context.fetch(FetchDescriptor<CachedSourceMeta>(
            predicate: #Predicate { $0.sourceID == sourceID }
        ))
        return selectMetaRow(for: art, among: rows)
    }

    /// Ordnung „wer gewinnt": jünger zuerst, dann kleinere Marker-UUID, dann kleinere ID.
    private static func precedes(_ lhs: CachedSourceMeta, _ rhs: CachedSourceMeta, for art: MetaMarkerArt?) -> Bool {
        if lhs.lastRefreshedAt != rhs.lastRefreshedAt { return lhs.lastRefreshedAt > rhs.lastRefreshedAt }
        if let art, let left = lhs.marker(for: art)?.uuidString, let right = rhs.marker(for: art)?.uuidString,
           left != right {
            return left < right
        }
        return lhs.persistentModelID < rhs.persistentModelID
    }
}
