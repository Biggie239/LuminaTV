import Testing
@testable import IPTVSync

/// B-726 PR2, Schritt A: reine Regel-Auslegung des Episoden-Vergleichs, ohne SwiftData. Die
/// Schwellen entsprechen den Produktionswerten aus `ChannelCacheRepository+SeriesEpisodeMemory
/// .swift`, hier lokal benannt, damit ein künftiger Wertwechsel dort nicht diese Tests unbemerkt
/// verändert.
@Suite struct SeriesEpisodeNewcomerComparisonTests {
    private static let minimumKnown = 1_000
    private static let dropSurvivalFraction = 0.2
    private static let arrivalUnknownFraction = 0.8
    private static let vanishedCap = 100_000

    private static func thresholds(
        minimumKnown: Int = minimumKnown,
        dropSurvivalFraction: Double = dropSurvivalFraction,
        arrivalUnknownFraction: Double = arrivalUnknownFraction,
        vanishedCap: Int = vanishedCap
    ) -> SeriesEpisodeNewcomerComparison.Thresholds {
        SeriesEpisodeNewcomerComparison.Thresholds(
            massThresholdMinimumKnown: minimumKnown,
            massDropSurvivalFraction: dropSurvivalFraction,
            massArrivalUnknownFraction: arrivalUnknownFraction,
            absoluteVanishedCap: vanishedCap
        )
    }

    /// Produktionspfad mit Staffel/Folge (B-712 Maximum-Regel).
    private static func compare(
        visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding],
        remembered: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [:],
        imported: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding],
        minimumKnown: Int = minimumKnown,
        dropSurvivalFraction: Double = dropSurvivalFraction,
        arrivalUnknownFraction: Double = arrivalUnknownFraction,
        vanishedCap: Int = vanishedCap
    ) -> SeriesEpisodeNewcomerComparison.Result {
        SeriesEpisodeNewcomerComparison.compare(
            visible: visible, remembered: remembered, imported: imported,
            thresholds: thresholds(
                minimumKnown: minimumKnown,
                dropSurvivalFraction: dropSurvivalFraction,
                arrivalUnknownFraction: arrivalUnknownFraction,
                vanishedCap: vanishedCap
            )
        )
    }

    /// Legacy-Helfer ohne S/E — übt bewusst den Fallback „kein parsebares Maximum → Identitätsregel“.
    private static func compare(
        visible: [String: String], remembered: [String: String] = [:], imported: [String: String],
        minimumKnown: Int = minimumKnown, dropSurvivalFraction: Double = dropSurvivalFraction,
        arrivalUnknownFraction: Double = arrivalUnknownFraction, vanishedCap: Int = vanishedCap
    ) -> SeriesEpisodeNewcomerComparison.Result {
        func bindings(_ map: [String: String]) -> [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] {
            map.mapValues { SeriesEpisodeNewcomerComparison.EpisodeBinding(seriesKey: $0) }
        }
        return compare(
            visible: bindings(visible), remembered: bindings(remembered), imported: bindings(imported),
            minimumKnown: minimumKnown, dropSurvivalFraction: dropSurvivalFraction,
            arrivalUnknownFraction: arrivalUnknownFraction, vanishedCap: vanishedCap
        )
    }

    @Test func eineNeueEpisodeAnEinerBekanntenSerieIstEinNeuzugang() {
        let result = Self.compare(
            visible: ["e1": "serie-a"],
            imported: ["e1": "serie-a", "e2": "serie-a"]
        )
        #expect(result.suspended == false)
        #expect(result.newcomerSeriesKeys == ["serie-a"])
    }

    @Test func eineUnveraenderteBekannteEpisodeIstKeinNeuzugang() {
        let result = Self.compare(visible: ["e1": "serie-a"], imported: ["e1": "serie-a"])
        #expect(result.newcomerSeriesKeys.isEmpty)
    }

    @Test func eineBekannteEpisodeDieDieSerieWechseltIstKeinNeuzugang() {
        // Regel 6: `e1` war bekannt (unter `serie-a`), taucht jetzt unter `serie-b` auf.
        let result = Self.compare(
            visible: ["e1": "serie-a"],
            imported: ["e1": "serie-b"]
        )
        #expect(result.newcomerSeriesKeys.isEmpty)
    }

    @Test func eineImImportFehlendeSichtbareEpisodeLandetInDerVerschwundenMenge() {
        let result = Self.compare(visible: ["e1": "serie-a"], imported: [:])
        #expect(result.vanished == ["e1": "serie-a"])
        #expect(result.suspended == false)
    }

    // MARK: - `remembered` darf `vanished` nie füttern

    /// **Der Kernfall des Fehlers.** Eine Episode ist NICHT mehr sichtbar (`visible` enthält sie
    /// nicht), aber noch erinnert (`remembered` enthält sie) — z.B. weil sie beim vorherigen
    /// Import bereits als verschwunden gemerkt wurde und weiterhin fehlt. Sie darf dann NICHT
    /// erneut in `vanished` landen: Sonst bekäme eine dauerhaft verschwundene Episode bei jedem
    /// weiteren Import eine neue Erinnerungszeile, die Tabelle wüchse unbegrenzt, und die
    /// Erinnerungsfrist liefe nie ab (Produktregel 3 würde faktisch „für immer").
    @Test func eineNurNochErinnerteEpisodeLandetNichtErneutInDerVerschwundenMenge() {
        let result = Self.compare(
            visible: [:], remembered: ["e1": "serie-a"], imported: [:]
        )
        #expect(result.vanished.isEmpty)
    }

    /// Gegenprobe zum vorigen Test: Eine erinnerte (nicht mehr sichtbare) Episode zählt trotzdem
    /// NICHT als Neuzugang, wenn sie im Import wieder auftaucht — die Erinnerung schützt sie.
    @Test func eineErinnerteEpisodeDieWiederAuftauchtIstKeinNeuzugang() {
        let result = Self.compare(
            visible: [:], remembered: ["e1": "serie-a"], imported: ["e1": "serie-a"]
        )
        #expect(result.newcomerSeriesKeys.isEmpty)
        #expect(result.vanished.isEmpty)
    }

    /// Fehlt die Erinnerung dagegen (z.B. weil sie zwischenzeitlich abgelaufen und geräumt wurde),
    /// gilt dieselbe wieder auftauchende Episode als echter Neuzugang — genau der Beweis, dass die
    /// Erinnerungsfrist wirklich abläuft, nicht „für immer" gilt.
    @Test func eineOhneErinnerungWiederAuftauchendeEpisodeIstEinNeuzugang() {
        let result = Self.compare(
            visible: [:], remembered: [:], imported: ["e1": "serie-a"]
        )
        #expect(result.newcomerSeriesKeys == ["serie-a"])
    }

    /// Eine große Erinnerungsmenge darf Regel 7 nicht auslösen, solange der SICHTBARE Bestand
    /// stabil ist — sonst setzte der Vergleich mit wachsender Erinnerung immer öfter aus, ganz
    /// ohne dass sich am tatsächlichen Katalog etwas geändert hätte.
    @Test func eineGrosseErinnerungsmengeLoestRegel7NichtAusSolangeSichtbarStabilBleibt() {
        var visible: [String: String] = [:]
        for i in 0..<500 { visible["sichtbar\(i)"] = "serie-a" }
        var remembered: [String: String] = [:]
        for i in 0..<5_000 { remembered["erinnert\(i)"] = "serie-a" }

        let result = Self.compare(visible: visible, remembered: remembered, imported: visible)
        #expect(result.suspended == false)
    }

    @Test func masseneinbruchSetztAus() {
        var visible: [String: String] = [:]
        for i in 0..<1_000 { visible["e\(i)"] = "serie-a" }
        // Nur 10 % bleiben erhalten — unter der 20-%-Schwelle.
        var imported: [String: String] = [:]
        for i in 0..<100 { imported["e\(i)"] = "serie-a" }

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.suspended)
        #expect(result.newcomerSeriesKeys.isEmpty)
        #expect(result.vanished.isEmpty)
    }

    @Test func masseneinbruchUnterDerBekanntSchwelleSetztNichtAus() {
        // Nur 500 sichtbare Episoden — unter `minimumKnown` (1.000). Regel 7 greift nicht, der
        // normale Vergleich läuft trotzdem.
        var visible: [String: String] = [:]
        for i in 0..<500 { visible["e\(i)"] = "serie-a" }
        let result = Self.compare(visible: visible, imported: [:])
        #expect(result.suspended == false)
        #expect(result.vanished.count == 500)
    }

    @Test func massenNeuzugangSetztAus() {
        var visible: [String: String] = [:]
        for i in 0..<1_000 { visible["e\(i)"] = "serie-a" }
        // Sichtbarer Bestand bleibt vollständig erhalten, aber 90 % des Imports sind fremd —
        // Zugangsdaten-Rotation im Pfad, jede Episoden-Identität ändert sich auf einmal.
        var imported = visible
        for i in 0..<9_000 { imported["neu\(i)"] = "serie-b" }

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.suspended)
        #expect(result.newcomerSeriesKeys.isEmpty)
    }

    @Test func absoluterVerschwundenDeckelSetztAusOhneTeilweiseZuMerken() {
        var visible: [String: String] = [:]
        for i in 0..<1_000 { visible["e\(i)"] = "serie-a" }
        // 21 % bleiben erhalten (über der 20-%-Schwelle), aber der absolute Deckel ist winzig.
        var imported: [String: String] = [:]
        for i in 0..<210 { imported["e\(i)"] = "serie-a" }

        let result = Self.compare(visible: visible, imported: imported, vanishedCap: 500)
        #expect(result.suspended)
        #expect(result.vanished.isEmpty)
    }

    /// **Diese Funktion kennt „Erstimport" nicht als Sonderfall** — das ist Aufgabe des Aufrufers
    /// (`ChannelCacheRepository+SeriesEpisodeMemory.episodeMemoryComparability`), der bei einem
    /// leeren/fehlenden Playlist-Fingerabdruck `compare` gar nicht erst aufruft (Produktregel 5).
    /// Ruft man die reine Funktion trotzdem mit leeren Eingaben auf, ist jede importierte Episode
    /// konsequenterweise unbekannt — der Test hält genau das fest, nicht das Gegenteil.
    @Test func ohneBekanntenBestandGiltJedeImportierteEpisodeAlsUnbekannt() {
        let result = Self.compare(visible: [:], imported: ["e1": "serie-a"])
        #expect(result.suspended == false)
        #expect(result.newcomerSeriesKeys == ["serie-a"])
        #expect(result.vanished.isEmpty)
    }

    // MARK: - `unknownInImport` muss gegen `visible ∪
    // remembered` messen, nicht nur `visible`

    /// **Der Kernfall des Fehlers.** Ein großer erinnerter Rückkehrerbestand (5.000 Episoden, die
    /// zwischenzeitlich als verschwunden gemerkt waren) taucht im selben Lauf wieder auf, zusammen
    /// mit genau EINER echten neuen Episode. Vorher zählte `unknownInImport` nur gegen `visible` —
    /// die 5.000 Rückkehrer wären fälschlich als „unbekannt" gezählt worden, die 80-%-Schwelle
    /// hätte den ganzen Lauf ausgesetzt, und weil dieselbe neue Episode im NÄCHSTEN Lauf über
    /// `visible` sichtbar und damit „bekannt" wird, wäre sie NIE gestempelt worden. Gegen
    /// `visible ∪ remembered` gemessen zählen die Rückkehrer nicht mehr als unbekannt — nur die
    /// eine echte neue Episode tut es, weit unter der Schwelle.
    @Test func grosserErinnerterRueckkehrerbestandLoestMassenNeuzugangNichtAusUndDieEchteNeueEpisodeWirdErkannt() {
        var visible: [String: String] = [:]
        for i in 0..<1_000 { visible["sichtbar\(i)"] = "serie-a" }
        var remembered: [String: String] = [:]
        for i in 0..<5_000 { remembered["rueckkehrer\(i)"] = "serie-a" }

        var imported = visible
        for (identity, seriesKey) in remembered { imported[identity] = seriesKey }
        imported["echt-neu"] = "serie-a"

        let result = Self.compare(visible: visible, remembered: remembered, imported: imported)
        #expect(result.suspended == false, "der Rückkehrerbestand darf die 80-%-Schwelle nicht auslösen")
        #expect(result.newcomerSeriesKeys == ["serie-a"], "die echte neue Episode wird weiterhin erkannt")
    }

    @Test func doppelzeileImImportUeberschreibtNichtsAmVergleich() {
        // Zwei Episoden derselben Serie im Import — der Vergleich arbeitet ohnehin auf
        // Identitäten, keine Sonderbehandlung nötig, aber die Zusage soll nicht überraschen.
        let result = Self.compare(
            visible: [:],
            imported: ["e1": "serie-a", "e2": "serie-a"]
        )
        #expect(result.newcomerSeriesKeys == ["serie-a"])
    }

    // MARK: - B-712: Nur Episoden über dem bisherigen S/E-Maximum zählen

    /// Supergirl-Muster aus der Aug→Sep-Messung bei Testanbieter B: Bekannte Serie hatte nur S06; der Anbieter
    /// liefert nachträglich S01–S05. Ohne Maximum-Regel wäre das ein Neuzugang — mit der Regel nicht.
    @Test func nachgelieferteAeltereStaffelnSindKeinNeuzugang() {
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [
            "s06e01": .init(seriesKey: "supergirl", seasonNumber: 6, episodeNumber: 1),
            "s06e20": .init(seriesKey: "supergirl", seasonNumber: 6, episodeNumber: 20),
        ]
        var imported = visible
        imported["s01e01"] = .init(seriesKey: "supergirl", seasonNumber: 1, episodeNumber: 1)
        imported["s05e19"] = .init(seriesKey: "supergirl", seasonNumber: 5, episodeNumber: 19)

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.suspended == false)
        #expect(result.newcomerSeriesKeys.isEmpty)
    }

    @Test func echteFolgeUeberDemBisherigenMaximumIstEinNeuzugang() {
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [
            "s06e01": .init(seriesKey: "serie-a", seasonNumber: 6, episodeNumber: 1),
            "s06e20": .init(seriesKey: "serie-a", seasonNumber: 6, episodeNumber: 20),
        ]
        var imported = visible
        imported["s06e21"] = .init(seriesKey: "serie-a", seasonNumber: 6, episodeNumber: 21)

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.newcomerSeriesKeys == ["serie-a"])
    }

    @Test func neueStaffelUeberDemBisherigenMaximumIstEinNeuzugang() {
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [
            "s06e20": .init(seriesKey: "serie-a", seasonNumber: 6, episodeNumber: 20),
        ]
        var imported = visible
        imported["s07e01"] = .init(seriesKey: "serie-a", seasonNumber: 7, episodeNumber: 1)

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.newcomerSeriesKeys == ["serie-a"])
    }

    /// Ohne parsebare Staffel/Folge am Kandidaten und bei bekanntem Maximum: lieber übersehen
    /// als falsch stempeln (B-712, Fehlerrichtung wie Produktregel 4).
    @Test func unbekannteIdentitaetOhneStaffelFolgeBeiBekanntemMaximumIstKeinNeuzugang() {
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [
            "s01e01": .init(seriesKey: "serie-a", seasonNumber: 1, episodeNumber: 1),
        ]
        var imported = visible
        imported["ohne-marker"] = .init(seriesKey: "serie-a", seasonNumber: nil, episodeNumber: nil)

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.newcomerSeriesKeys.isEmpty)
    }

    /// Ohne parsebares Maximum am Vorbestand bleibt die Identitätsregel aktiv —
    /// Kataloge ohne S/E-Marker sollen nicht dauerhaft stumm werden.
    @Test func vorbestandOhneParsebaresMaximumStempeltWeiterPerIdentitaet() {
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [
            "alt": .init(seriesKey: "serie-a", seasonNumber: nil, episodeNumber: nil),
        ]
        var imported = visible
        imported["neu"] = .init(seriesKey: "serie-a", seasonNumber: nil, episodeNumber: nil)

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.newcomerSeriesKeys == ["serie-a"])
    }

    /// Strikte `>`-Grenze — gleiche Staffel/Folge unter neuer Identität ist kein Neuzugang
    /// (Re-Key / Duplikat, kein echter Fortschritt über dem Maximum).
    @Test func kandidatGleichMaximumIstKeinNeuzugang() {
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [
            "s06e20": .init(seriesKey: "serie-a", seasonNumber: 6, episodeNumber: 20),
        ]
        var imported = visible
        imported["andere-id"] = .init(seriesKey: "serie-a", seasonNumber: 6, episodeNumber: 20)

        let result = Self.compare(visible: visible, imported: imported)
        #expect(result.newcomerSeriesKeys.isEmpty)
    }
}
