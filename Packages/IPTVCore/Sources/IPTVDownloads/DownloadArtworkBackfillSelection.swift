import Foundation
import IPTVModels

/// **Welche Download-Zeilen eine Serienseite nachtragen darf** (B-696).
///
/// **Warum das eine eigene, reine Funktion ist:** Die Auswahl wird an ZWEI Stellen gebraucht — im
/// Nachtrag selbst und in der Auslöse-Kennung des Tasks. Zweimal geschrieben laufen sie
/// auseinander, und dann trüge die Kennung eine andere Menge als der Durchlauf. Hier liegt sie
/// einmal und ist im Paket prüfbar; die Oberfläche selbst hat kein Testziel.
///
/// **Die Einschränkung auf die eigene Serie ist keine Feinheit, sondern die Kernbedingung**.
/// Ohne sie schriebe die Seite von Serie A ihr Poster in bildlose Zeilen
/// von Serie B — und weil ein einmal geschriebenes Bild nie mehr ersetzt wird, könnte auch die
/// Downloads-Liste das nicht mehr heilen. Die Verschärfung aus demselben Punkt machte den Fehler
/// dauerhaft.
///
/// **Verglichen wird buchstabengenau gegen den Titel, mit dem eingereiht wurde.** Er wandert
/// unverändert von der Seite über `PlayableItem` und den Auftrag bis in die Zeile. Bei Xtream ist
/// das ausdrücklich der Serientitel der Seite und **nicht** ihr Anzeigetitel: Letzterer wechselt
/// nach dem Laden auf den Namen aus dem Panel und wiche dann vom Einreihwert ab.
///
/// **Der Titel allein reicht bei M3U nicht.** Dieselbe Quelle kann denselben Serientitel in zwei
/// Gruppen führen — Sprache oder Qualität. Das Verzeichnis trennt sie über Gruppe plus Schlüssel;
/// die Download-Zeile kennt diese Identität nicht. Deshalb zählt zusätzlich die Folgenmenge der
/// offenen Seite: Nur Zeilen, deren Stream-Kennung dort vorkommt, gehören dazu. Ohne geladene
/// Folgen trifft die Auswahl nichts — die Titel-Regel darf in diesem Fenster nicht als Rückfall
/// greifen, sonst schriebe sie ins Falsche, und die erste Schreibung machte den Fehler dauerhaft.
///
/// **Nach einer Token-Rotation reicht die genaue Kennung nicht mehr.** Eine Playlist-Aktualisierung
/// ändert den Digest der vollen Adresse, lässt den tokenstabilen Schlüssel aber gleich — dieselbe
/// Zweistufigkeit wie im Resolver. Der Schlüssel ist kein Ersatz für die genaue Kennung und keine
/// Wiedererkennung für Doppelanlagen; er heilt nur den Fall, in dem die Folge auf der Seite
/// dieselbe ist und bloß das Token gewechselt hat. Query-Selektion und Token-Rotation gleichzeitig
/// bleiben die dokumentierte Restgrenze.
///
/// **Kein Normalisieren, kein Kleinschreiben, kein Trimmen.** Weicht der Titel doch einmal ab —
/// der Anbieter benennt die Serie um, oder die M3U-Ableitung ändert sich —, trifft die Auswahl
/// nichts, und die Downloads-Liste heilt die Zeile weiterhin über ihren eigenen Titel. Die
/// Fehlerrichtung ist damit „tut nichts", nicht „schreibt das Falsche".
public enum DownloadArtworkBackfillSelection {

    /// Die Identität der offenen Seite: Quelle, Einreihtitel und die Folgen, die sie gerade kennt.
    public struct Scope: Sendable, Equatable {
        public let sourceID: UUID?
        public let seriesTitle: String
        public let episodeStreamIDs: Set<String>
        public let episodeNormalizedKeys: Set<String>

        public init(
            sourceID: UUID?, seriesTitle: String, episodeStreamIDs: Set<String>,
            episodeNormalizedKeys: Set<String> = []
        ) {
            self.sourceID = sourceID
            self.seriesTitle = seriesTitle
            self.episodeStreamIDs = episodeStreamIDs
            self.episodeNormalizedKeys = episodeNormalizedKeys
        }
    }

    /// Die Zeilen dieser Serie — Folgen derselben Quelle, deren Serientitel exakt übereinstimmt
    /// und deren Stream-Kennung auf der offenen Seite vorkommt.
    ///
    /// Eine Zeile ohne Serientitel wird nie ausgewählt: Sie lässt sich keiner Seite zuordnen, und
    /// „irgendeine nehmen" wäre genau der Fehler, den diese Funktion verhindert.
    public static func rows(in rows: [DownloadSnapshot], scope: Scope) -> [DownloadSnapshot] {
        guard let sourceID = scope.sourceID, !scope.episodeStreamIDs.isEmpty else { return [] }
        return rows.filter {
            $0.kind == .series
                && $0.sourceID == sourceID
                && $0.episodeSeriesTitle == scope.seriesTitle
                && belongsToOpenPage($0, scope: scope)
        }
    }

    /// Dieselbe seriengenaue Auswahl, zusätzlich gegen die lokale Bildablage geprüft.
    ///
    /// Die I/O-Prüfung liegt nach dem billigen Identitätsfilter: Eine fremde Serie darf weder
    /// Nachtrag noch Dateizugriff auslösen. Ein abgebrochener Task liefert keine Teilauswahl —
    /// Nachtragen ist reine Heilung und darf beim Verschwinden der Seite vollständig entfallen.
    public static func rowsWithoutStoredArtwork(
        in rows: [DownloadSnapshot], scope: Scope,
        hasStoredArtwork: @Sendable (UUID) async -> Bool
    ) async -> [DownloadSnapshot] {
        var missing: [DownloadSnapshot] = []
        for row in self.rows(in: rows, scope: scope) {
            guard !Task.isCancelled else { return [] }
            if !(await hasStoredArtwork(row.id)) { missing.append(row) }
        }
        return missing
    }

    /// Die Auslöse-Kennung des Nachtrag-Tasks: Zeilenmenge, Verbindungslage und Bildregel.
    ///
    /// **Über dieselbe Auswahl gebildet wie der Durchlauf** — sonst löste die Kennung bei einer
    /// fremden Serie aus oder bliebe bei der eigenen stehen. Die Folgenmenge der Seite gehört
    /// deshalb hier hinein: Erst nach dem Laden stehen die Stream-Kennungen fest.
    ///
    /// **Die Verbindung gehört mit hinein:** Ein offline oder vorübergehend fehlgeschlagener
    /// Bildabruf beendet den SwiftUI-Task regulär. Ohne eine neue Identität bliebe er nach der
    /// Rückkehr des Netzes beendet, solange die Seite sichtbar und ihre Zeilenmenge gleich bleibt.
    ///
    /// **Die TMDB-Bildregel gehört ebenfalls hinein:** Läuft der erste Durchlauf ohne Erlaubnis,
    /// speichert er nichts. Wird der Schalter auf der offenen Seite umgelegt, muss ein neuer Task
    /// entstehen — dieselbe Regel wie beim Laden der Seite selbst (B-629).
    public static func taskKey(
        in rows: [DownloadSnapshot], scope: Scope,
        networkClass: DownloadNetworkClass?,
        artworkPolicy: String
    ) -> String {
        let rowIDs = self.rows(in: rows, scope: scope)
            .map(\.id.uuidString).sorted().joined(separator: ",")
        return "rows=\(rowIDs);network=\(networkClass?.rawValue ?? "unknown");policy=\(artworkPolicy)"
    }

    /// Zuerst die genaue Kennung, dann der tokenstabile Schlüssel — dieselbe Reihenfolge wie
    /// `StreamURLResolver.cacheLookup`. Ohne Schlüssel auf der Zeile oder auf der Seite gibt es
    /// keinen zweiten Versuch.
    private static func belongsToOpenPage(_ row: DownloadSnapshot, scope: Scope) -> Bool {
        if scope.episodeStreamIDs.contains(row.streamID) { return true }
        guard let key = row.normalizedStreamKey, !key.isEmpty else { return false }
        return scope.episodeNormalizedKeys.contains(key)
    }
}
