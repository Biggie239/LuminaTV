import Foundation

/// B-425: Zerlegung von M3U-Episoden-Namen in Serien-Identität + Staffel/Folge — pure Funktion,
/// läuft einmal beim Import (Muster B-410: Vorberechnung statt Lesezeit-Scan). Angewendet wird
/// sie NUR auf `.series`-klassifizierte M3U-Einträge (`ImportMapping.m3uItem`); die Erkennung
/// selbst (B-415-Heuristik) bleibt unverändert.
public enum SeriesGrouping {
    /// **B-584** — Serienname aus einem Episoden-Namen, für Anzeigezwecke außerhalb des Imports.
    ///
    /// Die Weiterschauen-Rail braucht ihn, weil M3U-Episoden keinen Serienname am `WatchProgress`
    /// führen (das tut nur der Xtream-Weg). Bewusst DIESE Funktion statt einer Abfrage aufs
    /// Serien-Verzeichnis: Der Titel ist eine reine Ableitung aus dem Namen — dieselbe, aus der das
    /// Verzeichnis beim Import gebaut wurde —, also braucht es dafür weder Datenbank-Zugriff im
    /// Startpfad noch einen zusätzlichen Index.
    ///
    /// Groß-/Kleinschreibung darf dabei vom Verzeichnis-Eintrag abweichen: Der TMDB-Suchschlüssel
    /// schreibt den Titel ohnehin klein (`TitleSearchKey.make`).
    public static func seriesDisplayTitle(forEpisodeName name: String) -> String {
        derive(name: name).displayTitle
    }

    /// B-503: Version der Ableitung — pro Quelle in `CachedSeriesDerivation` gestempelt.
    /// Ein Bestand mit älterem Stempel wird beim nächsten Lesen einmalig neu abgeleitet.
    /// Historie: 1 = nur zusammenhängender Marker `S01E01` (B-425);
    /// 2 = Leerzeichen/übliche Trenner zwischen Staffel und Folge (B-503);
    /// 3 = Verzeichnis-Logo ist das erste NICHT-leere Episoden-Logo statt bloß das erste
    ///     (B-528 Fall B) — der Bump lässt den Heal die Regel auf bereits abgeleitete Bestände
    ///     anwenden, die sonst mit posterloser Serie hängen blieben.
    /// 4 = **kein** Ableitungs-Wechsel, sondern eine Bestands-Migration (B-609): Vor dem Fix
    ///     konnte ein unterbrochener Import ein Verzeichnis hinterlassen, dessen Karten keine
    ///     Episoden mehr haben — mit AKTUELLEM Stempel, weshalb die Selbstheilung nie ansprang.
    ///     Der Sprung ist der einzige Weg, diese bereits beschädigten Bestände einmalig zu
    ///     erreichen; neu entstehen kann der Zustand seit B-612 PR 2 nicht mehr, weil der
    ///     Katalog-Umschwenk Episoden, Verzeichnis und Stempel gemeinsam sichtbar macht — das
    ///     Fenster, in dem sie auseinanderfallen konnten, existiert nicht mehr.
    /// 5 = Das Verzeichnis speichert zusätzlich die letzte Episodenposition einer Serie
    ///     (B-659), damit „Neueste zuerst" bei verschachtelten M3U-Episoden wirklich mit der
    ///     Serie des letzten Playlist-Eintrags beginnt. Der Bump ergänzt den Wert in Beständen,
    ///     die bereits mit einer älteren Verzeichnisversion aufgebaut wurden.
    /// Bei jeder Verhaltensänderung von `derive` ODER des Verzeichnis-Aufbaus (`replaceSeries
    /// Directory`/`rederiveSeriesChannels`: Logo-/Titel-Aggregation) HIER hochzählen — nur so
    /// erreicht die Änderung Bestände, die schon auf der aktuellen Version gestempelt sind.
    static let derivationVersion = 5

    struct Derivation: Equatable {
        /// Gruppierungs-Identität pro Quelle: lowercase, Marker + Rest entfernt,
        /// Whitespace kollabiert. Gleiche Serie in verschiedenen Schreibweisen → gleicher Key.
        let seriesKey: String
        /// Anzeigeform (Original-Casing, ohne Marker/Episodenrest).
        let displayTitle: String
        let seasonNumber: Int?
        let episodeNumber: Int?
    }

    // B-503: Das EINE Markermuster für Klassifikation (`ImportMapping`) und Zerlegung — zwischen
    // Staffel- und Folgenblock sind Leerzeichen und übliche Trenner (`.`,`-`,`_`, max. 3 Zeichen,
    // z. B. „ - ") erlaubt; die Erkennung bleibt konservativ an BEIDE Zahlen gebunden.
    // Funktion statt `static let`: Regex ist nicht Sendable (Swift-6-Strict-Concurrency).
    // Der Tupel-Typ ist Regex-Output (Gesamttreffer + zwei Capture-Gruppen), kein eigener Datentyp.
    // swiftlint:disable large_tuple
    private static func markerPattern() -> Regex<(Substring, Substring, Substring)> {
        /[Ss](\d{1,2})[\s._-]{0,3}[Ee](\d{1,3})/
    }
    // swiftlint:enable large_tuple

    /// Serien-Signal für die Kind-Heuristik (B-415/B-503) — dieselbe Erkennung wie `derive`,
    /// damit ein klassifizierter Eintrag immer auch eine Staffel-/Folgen-Ableitung bekommt.
    static func containsEpisodeMarker(_ name: String) -> Bool {
        name.firstMatch(of: markerPattern()) != nil
    }

    /// Anfang des ersten Folgenmarkers, sonst `nil`: die Grenze, an der `derive` den Serientitel abtrennt.
    static func episodeMarkerStart(in name: String) -> String.Index? {
        name.firstMatch(of: markerPattern())?.range.lowerBound
    }

    static func derive(name: String) -> Derivation {
        // Erster Marker im Namen trennt Serientitel (davor) und Episodenrest (danach).
        // Mehrfach-Marker: der ERSTE gewinnt (deterministisch).
        guard let match = name.firstMatch(of: markerPattern()) else {
            let title = collapseWhitespace(name)
            return Derivation(
                seriesKey: title.lowercased(), displayTitle: title,
                seasonNumber: nil, episodeNumber: nil
            )
        }

        let season = Int(match.output.1)
        let episode = Int(match.output.2)
        let prefix = String(name[name.startIndex..<match.range.lowerBound])
        var title = collapseWhitespace(trimSeparators(prefix))
        if title.isEmpty {
            // Nichts vor dem Marker: der volle Name bleibt Identität/Anzeige — ein leerer
            // Schlüssel würde alle solchen Einträge zu EINER Pseudo-Serie vermengen.
            title = collapseWhitespace(name)
        }
        return Derivation(
            seriesKey: title.lowercased(), displayTitle: title,
            seasonNumber: season, episodeNumber: episode
        )
    }

    /// Trenner-Reste am Rand („The Wire - " → „The Wire") — alles außer Buchstaben/Zahlen/
    /// schließenden Klammern zählt am Ende als Trenner.
    private static func trimSeparators(_ value: String) -> String {
        var characters = CharacterSet.alphanumerics
        characters.insert(charactersIn: ")]")
        // `trimmingCharacters(in: inverted)` würde auch INNERE Zeichen erhalten — hier nur
        // die Ränder: führende/abschließende Nicht-Wort-Zeichen entfernen.
        var result = Substring(value)
        while let first = result.unicodeScalars.first, !characters.contains(first) {
            result = result.dropFirst()
        }
        while let last = result.unicodeScalars.last, !characters.contains(last) {
            result = result.dropLast()
        }
        return String(result)
    }

    private static func collapseWhitespace(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
