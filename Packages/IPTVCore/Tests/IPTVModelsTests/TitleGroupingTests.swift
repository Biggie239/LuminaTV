import Testing
@testable import IPTVModels

/// B-908, Plan 3.2: die Rechenregeln der Titel-Kennung. Alle Titel sind ausgedacht.
@Suite struct TitleGroupingTests {
    private func xtream(_ name: String, _ number: String?, kind: ChannelKind = .vod) -> TitleGroupingEntry {
        TitleGroupingEntry(name: name, rawNumber: number, kind: kind, sourceKind: .xtream)
    }

    private func m3u(_ name: String, kind: ChannelKind = .vod, episode: Bool = false) -> TitleGroupingEntry {
        TitleGroupingEntry(name: name, kind: kind, sourceKind: .m3uURL, isEpisodeRow: episode)
    }

    private struct TableRow {
        let name: String
        let number: String?
        let expected: String

        init(_ name: String, _ number: String?, _ expected: String) {
            self.name = name
            self.number = number
            self.expected = expected
        }
    }

    @Test func regelversionIstEins() {
        #expect(TitleIdentity.ruleVersion == 1)
    }

    @Test func leereEingabeGibtLeereAusgabe() {
        #expect(TitleGrouping.assign([]).isEmpty)
    }

    // MARK: Nummern

    @Test func verunstalteteNummernFuehrenZurSelbenGruppe() {
        let ids = TitleGrouping.assign([
            xtream("DE - Zebra Street (2018)", "835767"),
            xtream("EN - Zebra Street (2018)", "835767-"),
            xtream("FR - Zebra Street (2018)", "/835767"),
        ])
        #expect(ids == ["t:835767", "t:835767", "t:835767"])
    }

    @Test func nummerNullLeerUndZweiBloeckeSindKeineNummer() {
        let ids = TitleGrouping.assign([
            xtream("Alpha (2020)", "0"),
            xtream("Beta (2020)", ""),
            xtream("Gamma (2020)", "12/34"),
            xtream("Delta", "0"),
        ])
        // Ohne Nummer, mit Jahr: Namensgruppe. Ohne beides: leer.
        #expect(ids == ["n:alpha|2020", "n:beta|2020", "n:gamma|2020", ""])
    }

    @Test func verschiedeneNummernBleibenGetrennt() {
        // „Pig (2021)“: gleicher Name und Jahr, zwei fremde Nummern.
        let ids = TitleGrouping.assign([xtream("Pig (2021)", "100"), xtream("Pig (2021)", "200")])
        #expect(ids == ["t:100", "t:200"])
    }

    // MARK: Kernfenster

    @Test func mehrheitBestimmtDasAnkerjahr() {
        let ids = TitleGrouping.assign([
            xtream("Fuchsjagd (2025)", "7"),
            xtream("Jäger (2021)", "7"),
            xtream("Jäger Teil (2021)", "7"),
        ])
        // Anker 2021 (zweimal); 2025 ist Ausreißer.
        #expect(ids == ["t:7:2025", "t:7", "t:7"])
    }

    @Test func gleichstandNimmtDasKleinereJahr() {
        let ids = TitleGrouping.assign([xtream("Eins (2025)", "9"), xtream("Eins (2021)", "9")])
        #expect(ids == ["t:9:2025", "t:9"])
    }

    @Test func fehlendesJahrGehoertZurNummerngruppe() {
        let ids = TitleGrouping.assign([xtream("Zwei (2020)", "9"), xtream("Zwei", "9")])
        #expect(ids == ["t:9", "t:9"])
    }

    @Test func nurEinJahrAbstandBleibtZusammen() {
        let ids = TitleGrouping.assign([
            xtream("Drei (2023)", "5"), xtream("Drei (2024)", "5"), xtream("Drei (2024)", "5"),
            xtream("Drei (2025)", "5"), xtream("Drei (2022)", "5"),
        ])
        // Anker 2024: 2023 und 2025 liegen innerhalb ±1, 2022 nicht.
        #expect(ids == ["t:5", "t:5", "t:5", "t:5", "t:5:2022"])
    }

    @Test func dreiAufeinanderfolgendeJahreMitMehrheitInDerMitteBleibenZusammen() {
        let ids = TitleGrouping.assign([
            xtream("Vier (2023)", "6"), xtream("Vier (2024)", "6"), xtream("Vier (2024)", "6"), xtream("Vier (2025)", "6"),
        ])
        #expect(ids == ["t:6", "t:6", "t:6", "t:6"])
    }

    /// Lückenlose Jahreskette ab dem Anker: 2023/2024/2025 mit je einem Eintrag bleibt
    /// zusammen (Plan 3.2.2), obwohl 2025 zwei Jahre vom Anker 2023 entfernt ist.
    @Test func lueckenloseJahreskettenBleibenZusammen() {
        let ids = TitleGrouping.assign([xtream("Vier (2023)", "6"), xtream("Vier (2024)", "6"), xtream("Vier (2025)", "6")])
        #expect(ids == ["t:6", "t:6", "t:6"])
    }

    /// Eine Lücke von mehr als einem Jahr trennt ab (Muster „Fox Hunt (2025)“ / „Hunters (2021)“).
    @Test func jahresLueckeTrenntAb() {
        let ids = TitleGrouping.assign([xtream("Sieben (2021)", "9"), xtream("Sieben (2024)", "9"), xtream("Sieben (2025)", "9")])
        #expect(ids == ["t:9:2021", "t:9", "t:9"])
    }

    @Test func ausreisserBildenEigeneGruppenJeJahr() {
        let ids = TitleGrouping.assign([
            xtream("Fuenf (2010)", "8"), xtream("Fuenf (2010)", "8"),
            xtream("Fuenf (2020)", "8"), xtream("Fuenf (2020)", "8"), xtream("Fuenf (2020)", "8"),
        ])
        #expect(ids == ["t:8:2010", "t:8:2010", "t:8", "t:8", "t:8"])
    }

    // MARK: Namen

    @Test func ohneNummerMitJahrBildetNamensgruppe() {
        let ids = TitleGrouping.assign([
            xtream("DE - Sechs (2019)", nil), xtream("EN - Sechs (2019) (US)", nil), xtream("Sechs (2020)", nil),
        ])
        #expect(ids == ["n:sechs|2019", "n:sechs|2019", "n:sechs|2020"])
    }

    @Test func eindeutigesAnhaengenUebernimmtDieNummerngruppe() {
        let ids = TitleGrouping.assign([
            xtream("DE - Sieben (2019)", "11"),
            xtream("Sieben (2019) 4K", nil),
        ])
        #expect(ids == ["t:11", "t:11"])
    }

    @Test func mehrdeutigesAnhaengenBleibtNamensgruppe() {
        let ids = TitleGrouping.assign([
            xtream("Pig (2021)", "100"), xtream("Pig (2021)", "200"), xtream("Pig (2021)", nil),
        ])
        #expect(ids == ["t:100", "t:200", "n:pig|2021"])
    }

    @Test func keinePassendeNummerBleibtNamensgruppe() {
        let ids = TitleGrouping.assign([xtream("Acht (2019)", "12"), xtream("Neun (2019)", nil)])
        #expect(ids == ["t:12", "n:neun|2019"])
    }

    @Test func ohneJahrNieAnhaengenOderGruppieren() {
        let ids = TitleGrouping.assign([xtream("Zehn (2019)", "13"), xtream("Zehn", nil), xtream("Zehn", nil)])
        #expect(ids == ["t:13", "", ""])
    }

    @Test func anhaengenAnAusreisserGruppeNurMitPassendemJahr() {
        let ids = TitleGrouping.assign([
            xtream("Elf (2020)", "14"), xtream("Elf (2020)", "14"), xtream("Elf (2010)", "14"),
            xtream("Elf (2010)", nil), xtream("Elf (2020)", nil),
        ])
        #expect(ids == ["t:14", "t:14", "t:14:2010", "t:14:2010", "t:14"])
    }

    @Test func nummerneintragBekommtNieEineNamenskennung() {
        let ids = TitleGrouping.assign([xtream("Zwoelf (2019)", "15"), xtream("Zwoelf (2019)", "15")])
        #expect(ids.allSatisfy { $0.hasPrefix("t:") })
    }

    // MARK: Quellen und Arten

    @Test func m3uBildetNurNamensgruppen() {
        let ids = TitleGrouping.assign([
            m3u("DE - Dreizehn (2018)"), m3u("EN - Dreizehn (2018)"), m3u("Vierzehn"),
        ])
        #expect(ids == ["n:dreizehn|2018", "n:dreizehn|2018", ""])
    }

    @Test func m3uIgnoriertEineMitgelieferteNummer() {
        let entry = TitleGroupingEntry(name: "Fuenfzehn (2018)", number: 5, kind: .vod, sourceKind: .m3uURL)
        #expect(TitleGrouping.assign([entry]) == ["n:fuenfzehn|2018"])
    }

    @Test func liveUndFolgenzeilenBleibenLeer() {
        let ids = TitleGrouping.assign([
            xtream("Sender Eins (2020)", "1", kind: .live),
            m3u("Serie S01E01 (2020)", kind: .series, episode: true),
            m3u("Serie (2020)", kind: .series),
        ])
        #expect(ids == ["", "", "n:serie|2020"])
    }

    @Test func serienEinerXtreamQuelleNutzenDieNummer() {
        let ids = TitleGrouping.assign([
            xtream("4K-DE - Proud Harbor (2026) (PL)", "21", kind: .series),
            xtream("EN - Proud Harbor (2026)", "21", kind: .series),
        ])
        #expect(ids == ["t:21", "t:21"])
    }

    @Test func spanneZaehltMitIhremAnfangsjahr() {
        let ids = TitleGrouping.assign([
            xtream("Mondtal (2007-2009)", "30"), xtream("Mondtal (2007)", "30"), xtream("DE - Mondtal (2007-2009) (US)", nil),
        ])
        #expect(ids == ["t:30", "t:30", "t:30"])
    }

    @Test func nummerDesEingangsfeldsHatVorrangVorDemRohwert() {
        let entry = TitleGroupingEntry(name: "Titel (2020)", number: 44, rawNumber: "55", kind: .vod, sourceKind: .xtream)
        #expect(TitleGrouping.assign([entry]) == ["t:44"])
    }

    // MARK: Struktur

    @Test func ausgabeFolgtDerEingabeReihenfolge() {
        let entries = (0..<50).map { xtream("Film \($0 % 10) (2020)", "\($0 % 10 + 1)") }
        let ids = TitleGrouping.assign(entries)
        #expect(ids.count == entries.count)
        for (index, identity) in ids.enumerated() {
            #expect(identity == "t:\(index % 10 + 1)")
        }
    }

    @Test func ergebnisHaengtNichtVonDerReihenfolgeAb() {
        let entries = [
            xtream("Fuchsjagd (2025)", "7"), xtream("Jäger (2021)", "7"), xtream("Jäger Teil (2021)", "7"),
            xtream("Sieben (2019)", "11"), xtream("Sieben (2019)", nil), xtream("Pig (2021)", nil),
            xtream("Pig (2021)", "100"), xtream("Pig (2021)", "200"),
        ]
        let forward = TitleGrouping.assign(entries)
        let backward = TitleGrouping.assign(entries.reversed())
        #expect(forward == Array(backward.reversed()))
    }

    @Test func kuratierteTabelleAusgedachterTitel() {
        // Kleine Tabelle: Name, Nummer, erwartete Kennung. Keine echten Anbieternamen.
        let table: [TableRow] = [
            TableRow("DE - Silberfluss (2019)", "501", "t:501"),
            TableRow("EN - Silver River (2019)", "501", "t:501"),
            TableRow("4K-DE - Silberfluss (2019)", "501-", "t:501"),
            TableRow("DE - Nebelhorn (2021)", "502", "t:502"),
            TableRow("EN - Foghorn (2025)", "502", "t:502:2025"),
            TableRow("DE - Nebelhorn (2021)", "502", "t:502"),
            TableRow("Kupferstadt (2015)", "0", "n:kupferstadt|2015"),
            TableRow("DE - Kupferstadt (2015)", nil, "n:kupferstadt|2015"),
            TableRow("Kupferstadt", "", ""),
            TableRow("DE - Lichtung (2022) (KR)", "503", "t:503"),
            TableRow("Lichtung (2022)", nil, "t:503"),
            TableRow("Mondtal (2007-2009)", "504", "t:504"),
            TableRow("NF - Mondtal (2007-2009)", "504", "t:504"),
            TableRow("Wolkenreiter (2012) ANDY GARCIA", nil, "n:wolkenreiter|2012"),
            TableRow("Sternstaub (2015) (MULTI SUB)", nil, "n:sternstaub|2015"),
            TableRow("Eisenbahn (2020) (4K)", nil, "n:eisenbahn|2020"),
            TableRow("Pig (2021)", "601", "t:601"),
            TableRow("Pig (2021)", "602", "t:602"),
            TableRow("Pig (2021)", nil, "n:pig|2021"),
        ]
        let entries = table.map { xtream($0.name, $0.number) }
        let ids = TitleGrouping.assign(entries)
        for (index, row) in table.enumerated() {
            #expect(ids[index] == row.expected, "\(row.name)")
        }
    }

    // MARK: Mehrwort-Qualitäten und Kernausfall

    /// „Full HD“ ist eine Qualitätsangabe wie „FHD“; ein bloßes „Full“ als Titelwort bleibt.
    @Test func fullHDGruppiertWieFHDUndNichtWieFull() {
        let ids = TitleGrouping.assign([
            xtream("Mondtal Full HD (2020)", nil), xtream("Mondtal FHD (2020)", nil), xtream("Mondtal Full (2020)", nil),
            xtream("Mondtal Ultra HD (2020)", nil), xtream("Mondtal UHD (2020)", nil),
        ])
        #expect(ids[0] == ids[1])
        #expect(ids[0] == ids[3])
        #expect(ids[3] == ids[4])
        #expect(ids[0] != ids[2])
    }

    /// Trenner wie bei der Qualitätserkennung: Gedankenstrich, Schrägstrich, Bindestrich.
    @Test func mehrwortQualitaetMitBeliebigemTrenner() {
        let ids = TitleGrouping.assign([
            xtream("Mondtal FHD (2020)", nil), xtream("Mondtal Full – HD (2020)", nil), xtream("Mondtal Full-HD (2020)", nil),
            xtream("Mondtal Full / HD (2020)", nil), xtream("Mondtal UHD (2020)", nil), xtream("Mondtal Ultra / HD (2020)", nil),
            xtream("Mondtal Full (2020)", nil), xtream("Fullmetal HD (2020)", nil),
        ])
        #expect(Set(ids[0...5]).count == 1)
        #expect(ids[6] != ids[0])
        #expect(ids[7] == "n:fullmetal|2020")
    }

    /// K1: Fällt der Kern einer Nummer weg, kann `t:N` auf die frühere Ausreißergruppe übergehen.
    /// Deshalb darf eine synchronisierte Zeile ihre Kennung nie blind nachziehen (Plan §19 K1).
    @Test func kernausfallLaesstDieKennungAufDenAusreisserUebergehen() {
        let before = TitleGrouping.assign([
            xtream("Acht (2020)", "8"), xtream("Acht (2020)", "8"), xtream("Anderes Werk (2010)", "8"),
        ])
        #expect(before == ["t:8", "t:8", "t:8:2010"])
        let after = TitleGrouping.assign([xtream("Anderes Werk (2010)", "8")])
        #expect(after == ["t:8"])
    }
}
