import Foundation

/// **Reiner Werttyp-Vergleich zwischen bekannten und importierten Episoden-Identitäten** (B-726
/// PR2, Umsetzungsschritt A; B-712 Maximum-Regel) — ohne jeden SwiftData-Zugriff, damit die
/// gesamte Regel-Auslegung isoliert und ohne Store testbar ist. Der Lesepfad (Schritt B) liefert
/// die drei Eingabe-Wörterbücher, der Schreibpfad (Schritt D) verwendet ausschließlich das Ergebnis.
///
/// **`visible` und `remembered` sind bewusst GETRENNTE Eingaben, nicht eine Vereinigung**
/// (vorherige Fassung nahm eine bereits verschmolzene „Bekannt-Menge"
/// entgegen). Der Grund ist eine Fehlerrichtung, die erst beim zweiten Import sichtbar wird:
/// - Eine dauerhaft verschwundene Episode stünde ab dem ZWEITEN Import, in dem sie fehlt, auch in
///   der Erinnerung selbst — und wäre dann Teil der „bekannten" Menge. Bildete `vanished` die
///   Differenz zur verschmolzenen Menge, bekäme sie bei JEDEM weiteren Import eine neue
///   Erinnerungszeile mit frischem `lastSeenAt`. Zwei Folgen: Die Tabelle wüchse unbegrenzt (eine
///   Zeile pro Import, nicht eine pro Episode), und die 3-Tage-Frist aus Produktregel 3 liefe
///   NIE ab, weil jeder Import die Frist neu startet — obwohl die Regel „3 Tage" sagt.
/// - Deshalb gilt für `vanished` ausschließlich `visible`: Gemerkt werden darf nur, was GERADE
///   EBEN verschwunden ist (im sichtbaren Katalog stand, im Import fehlt). Was ohnehin nur noch
///   Erinnerung ist, bekommt keine neue Zeile — seine Frist läuft unverändert weiter.
/// - Der Masseneinbruch-Anteil (Regel 7) misst weiterhin ausschließlich an `visible`: Dort geht es
///   um den Einbruch des SICHTBAREN Bestands, und Erinnerungszeilen sind per Definition nicht im
///   Import — sie in den Nenner zu nehmen drückte den Überlebensanteil künstlich, je mehr sich
///   davon ansammelt.
/// - **Die Massen-Neuzugang-Spiegelregel misst dagegen gegen `visible ∪ remembered`**:
///   „unbekannt" muss hier dasselbe heißen wie bei der Neuzugangs-ERKENNUNG selbst
///   (nächster Punkt), sonst widersprechen sich zwei Definitionen desselben Worts in derselben
///   Funktion. Vorher zählte `unknownInImport` nur gegen `visible` — ein großer erinnerter
///   Rückkehrerbestand plus eine einzelne echte neue Episode im selben Lauf konnte die 80-%-
///   Schwelle unnötig auslösen. Und weil dieselbe neue Episode im Folgelauf über `visible` sichtbar
///   und damit „bekannt" wird, wäre sie NIE gestempelt worden.
/// - Für die Neuzugangs-ERKENNUNG (ist DIESE Identität wirklich unbekannt?) zählt die Vereinigung
///   `visible ∪ remembered` — eine Episode, an die sich die App noch erinnert, ist kein Neuzugang,
///   auch wenn sie gerade nicht sichtbar ist.
///
/// **Produktregeln, die dieser Typ umsetzt** (B-726, B-712):
/// - Regel 1/6: Eine bekannte Episode, deren `seriesKey` sich ändert, ist kein Neuzugang für die
///   neue Serie — sie bleibt unter ihrer alten Zuordnung erkennbar und wird deshalb nicht als
///   „unbekannt" gezählt.
/// - Regel 3: Nur `visible` speist `vanished` (Begründung oben) — die Erinnerungs-Toleranz bleibt an
///   genau einer Zeile je Episode hängen, nicht an einer pro Import.
/// - Regel 4: Ohne Identität kommt eine Episode gar nicht erst in eines der Wörterbücher (Aufgabe
///   des Lesepfads) — dieser Typ sieht solche Zeilen nie.
/// - Regel 7 (Masseneinbruch) und ihre Spiegelregel (Massen-Neuzugang, Nutzerentscheid
///   2026-08-22): beide degradieren auf `suspended == true` — dann bleiben `newcomerSeriesKeys`
///   und `vanished` leer, der Aufrufer lernt nur den neuen Ausgangsbestand.
/// - Absoluter Verschwunden-Deckel (2026-08-23): unabhängig vom Anteil, weil
///   ein Einbruch knapp über der 20-%-Schwelle bei einer großen Quelle immer noch sechsstellig
///   viele Verschwunden-Zeilen für einen einzigen `save()` erzeugen kann.
/// - **B-712 Maximum-Regel (Nutzerentscheid 2026-09-08):** Ist für eine Serie aus dem sichtbaren
///   Bestand ein Staffel-/Folgen-Maximum bekannt, zählt eine unbekannte Identität nur dann als
///   Neuzugang, wenn ihre `(Staffel, Folge)` **streng größer** ist. Nachgelieferte ältere Staffeln
///   (Messung Testanbieter B Aug→Sep, Supergirl) stempeln damit nicht. Fehlt am Kandidaten die Zerlegung,
///   wird bei bekanntem Maximum nicht gestempelt (lieber übersehen). Fehlt das Maximum ganz
///   (kein parsebarer Vorbestand), bleibt die reine Identitätsregel — sonst wären Kataloge ohne
///   S/E-Marker dauerhaft stumm.
enum SeriesEpisodeNewcomerComparison {

    /// Serienzugehörigkeit plus optionale Staffel/Folge — die Maximum-Regel braucht beides am
    /// sichtbaren Vorbestand und am Import-Kandidaten; die Erinnerung trägt typischerweise keine
    /// Zahlen (nur Identität + Serie in `CachedSeriesEpisodeMemory`).
    struct EpisodeBinding: Equatable {
        let seriesKey: String
        let seasonNumber: Int?
        let episodeNumber: Int?

        init(seriesKey: String, seasonNumber: Int? = nil, episodeNumber: Int? = nil) {
            self.seriesKey = seriesKey
            self.seasonNumber = seasonNumber
            self.episodeNumber = episodeNumber
        }

        /// Vergleichsschlüssel Staffel→Folge; `nil`, wenn eine der beiden Zahlen fehlt.
        var seasonEpisode: (Int, Int)? {
            guard let seasonNumber, let episodeNumber else { return nil }
            return (seasonNumber, episodeNumber)
        }
    }

    /// Ergebnis eines Vergleichslaufs.
    struct Result: Equatable {
        /// `true`, wenn der Vergleich für diesen Lauf ausgesetzt wurde. Dann sind
        /// `newcomerSeriesKeys` und `vanished` immer leer — der Aufrufer lernt nur den neuen
        /// Ausgangsbestand, ohne zu stempeln und ohne zu merken.
        let suspended: Bool
        /// Serien mit mindestens einer eindeutig neuen Episoden-Identität in diesem Import.
        let newcomerSeriesKeys: Set<String>
        /// Episoden, die im SICHTBAREN Katalog standen, aber im Import fehlen — Episoden-Identität
        /// → zuletzt bekannte Serienzugehörigkeit. Der Schreibpfad merkt sie sich als neue
        /// `CachedSeriesEpisodeMemory`-Zeilen. **Enthält nie eine bereits erinnerte Episode** —
        /// sonst bekäme eine dauerhaft verschwundene Episode bei jedem Import eine neue Zeile
        /// (Begründung an der Typ-Doku).
        let vanished: [String: String]

        static let suspendedResult = Result(suspended: true, newcomerSeriesKeys: [], vanished: [:])
    }

    /// Die vier Schwellen als ein Wert (SwiftLint `function_parameter_count`) — inhaltlich sind es
    /// ohnehin nur die Konstanten aus `ChannelCacheRepository+SeriesEpisodeMemory.swift`,
    /// gebündelt statt einzeln durchgereicht.
    struct Thresholds {
        /// Erst ab dieser Größe von `visible` greifen die beiden relativen Regel-7-Schwellen —
        /// kleine Bestände sollen nicht wegen normaler Schwankung aussetzen.
        let massThresholdMinimumKnown: Int
        /// Regel 7 — bleibt weniger als dieser Anteil von `visible` im Import erhalten, wird
        /// ausgesetzt.
        let massDropSurvivalFraction: Double
        /// Spiegelregel (Massen-Neuzugang) — sind mehr als dieser Anteil des Imports NICHT in
        /// `visible ∪ remembered`, wird ebenfalls ausgesetzt (gegen die
        /// Vereinigung messen, nicht nur `visible` — Begründung an der Typ-Doku).
        let massArrivalUnknownFraction: Double
        /// Harter, anteilsunabhängiger Deckel auf die Verschwunden-Menge.
        let absoluteVanishedCap: Int
    }

    /// - Parameters:
    ///   - visible: Episoden-Identität → Bindung des SICHTBAREN Katalogs vor diesem Import
    ///     (Schritt B). Alleinige Grundlage für `vanished`, Regel-7-Schwellen und das S/E-Maximum.
    ///   - remembered: Episoden-Identität → zuletzt bekannte Bindung aus der noch gültigen
    ///     Episoden-Erinnerung (Schritt B). Fließt NUR in die Neuzugangs-Erkennung ein (Serie);
    ///     Staffel/Folge fehlen dort in der Praxis.
    ///   - imported: Episoden-Identität → Bindung dieses Imports.
    ///   - thresholds: siehe `Thresholds`.
    static func compare(
        visible: [String: EpisodeBinding],
        remembered: [String: EpisodeBinding],
        imported: [String: EpisodeBinding],
        thresholds: Thresholds
    ) -> Result {
        if shouldSuspendForMassRules(visible: visible, remembered: remembered, imported: imported, thresholds: thresholds) {
            return .suspendedResult
        }

        let vanishedIdentities = visible.keys.filter { imported[$0] == nil }
        guard vanishedIdentities.count <= thresholds.absoluteVanishedCap else { return .suspendedResult }

        var vanished: [String: String] = [:]
        vanished.reserveCapacity(vanishedIdentities.count)
        for identity in vanishedIdentities {
            guard let seriesKey = visible[identity]?.seriesKey else { continue }
            vanished[identity] = seriesKey
        }

        let maxSeasonEpisodeBySeries = maximumSeasonEpisodeBySeries(in: visible)

        var newcomerSeriesKeys: Set<String> = []
        for (identity, binding) in imported where visible[identity] == nil && remembered[identity] == nil {
            guard isNewcomerEpisode(binding, maxima: maxSeasonEpisodeBySeries) else { continue }
            newcomerSeriesKeys.insert(binding.seriesKey)
        }

        return Result(suspended: false, newcomerSeriesKeys: newcomerSeriesKeys, vanished: vanished)
    }

    /// Regel 7 und Spiegelregel — gemeinsame Vorprüfung vor dem eigentlichen Diff.
    private static func shouldSuspendForMassRules(
        visible: [String: EpisodeBinding],
        remembered: [String: EpisodeBinding],
        imported: [String: EpisodeBinding],
        thresholds: Thresholds
    ) -> Bool {
        guard visible.count >= thresholds.massThresholdMinimumKnown else { return false }

        let survivingVisible = visible.keys.reduce(into: 0) { count, identity in
            if imported[identity] != nil { count += 1 }
        }
        let survivalFraction = Double(survivingVisible) / Double(visible.count)
        guard survivalFraction >= thresholds.massDropSurvivalFraction else { return true }

        guard !imported.isEmpty else { return false }
        // Gegen `visible ∪ remembered` messen, nicht nur `visible`.
        let unknownInImport = imported.keys.reduce(into: 0) { count, identity in
            if visible[identity] == nil && remembered[identity] == nil { count += 1 }
        }
        let unknownFraction = Double(unknownInImport) / Double(imported.count)
        return unknownFraction > thresholds.massArrivalUnknownFraction
    }

    /// Höchstes `(Staffel, Folge)` je Serie aus dem sichtbaren Vorbestand — Grundlage der B-712-
    /// Maximum-Regel. Erinnerung fließt bewusst nicht ein: Dort liegen keine S/E-Zahlen.
    private static func maximumSeasonEpisodeBySeries(
        in visible: [String: EpisodeBinding]
    ) -> [String: (Int, Int)] {
        var maxima: [String: (Int, Int)] = [:]
        for binding in visible.values {
            guard let candidate = binding.seasonEpisode else { continue }
            if let current = maxima[binding.seriesKey] {
                if candidate > current { maxima[binding.seriesKey] = candidate }
            } else {
                maxima[binding.seriesKey] = candidate
            }
        }
        return maxima
    }

    /// Ob eine unbekannte Import-Bindung die Serie als Neuzugang qualifiziert (B-712).
    private static func isNewcomerEpisode(
        _ binding: EpisodeBinding, maxima: [String: (Int, Int)]
    ) -> Bool {
        guard let maximum = maxima[binding.seriesKey] else {
            // Kein parsebares Maximum für diese Serie → Identitätsregel (Rückwärtskompatibilität).
            return true
        }
        guard let candidate = binding.seasonEpisode else {
            // Maximum bekannt, Kandidat ohne S/E → nicht stempeln.
            return false
        }
        return candidate > maximum
    }
}
