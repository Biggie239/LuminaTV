import Foundation
import Testing
import IPTVModels
@testable import IPTVTopShelf

/// B-747 PR 2 / B-868: Die Bühnen-Datei (Fassung 2) — Invarianten I1, I2′, I3 und N1/N3/N4 aus dem Plan.
///
/// Der Prüfmaßstab hier ist nicht „der Schreiber macht es richtig", sondern **„etwas Falsches
/// kann gar nicht entstehen"**. Deshalb prüfen die Tests durchweg gegen den öffentlichen
/// Initializer und gegen den Dekodierweg, nicht gegen interne Hilfsfunktionen.
@Suite struct TopShelfStageFileTests {
    private let quelle = UUID()

    private func link(_ streamID: String, kind: ChannelKind = .vod) -> TopShelfDeepLink {
        TopShelfDeepLink(kind: kind, sourceID: quelle, streamID: streamID)!
    }

    private func bild(_ adresse: String = "https://anbieter.example/cover.jpg") -> TopShelfImageFile {
        TopShelfImageFile(name: TopShelfImageFile.name(for: URL(string: adresse)!))!
    }

    private func eintrag(
        _ streamID: String,
        section: TopShelfStageEntry.Section = .continueWatching,
        progress: Double? = 0.4,
        titel: String = "Backrooms",
        bildDatei: TopShelfImageFile? = nil
    ) -> TopShelfStageEntry {
        TopShelfStageEntry(
            section: section,
            title: titel,
            imageFile: bildDatei ?? bild(),
            progress: section == .discover ? nil : progress,
            link: link(streamID)
        )!
    }

    // MARK: - I2′: nur ein geprüftes Token

    /// Eine Datei, die statt eines Tokens irgendetwas anderes trägt — eine Adresse (auch die der
    /// Fassung 1), einen Pfad, einen zu kurzen oder zu langen Namen —, kommt beim Lesen nicht
    /// durch. Der Test geht über den Dekodierweg, weil dort ein von Hand geschriebener Wert
    /// ankommt; der Typ selbst prüft das Alphabet in `TopShelfImageFileTests`.
    @Test func onlyValidTokensSurviveDecoding() throws {
        let gueltig = bild().name
        func json(_ token: String) -> Data {
            Data("""
            {"version":2,"generatedAt":"2026-11-14T10:00:00Z","entries":[
            {"section":"discover","title":"X","imageFile":"\(token)",
            "kind":"vod","source":"\(quelle.uuidString)","stream":"1"}]}
            """.utf8)
        }
        let decoder = TopShelfStage.makeDecoder()
        #expect(try decoder.decode(TopShelfStageFile.self, from: json(gueltig)).entries.count == 1)

        let verboten = [
            "https://artworks.thetvdb.com/t/p/w500/poster.jpg",
            "../\(gueltig.dropFirst(3))",
            "\(gueltig.dropLast()).",
            "\(gueltig)0",
            String(gueltig.dropLast()),
            String(repeating: "A", count: 64),
            "",
        ]
        for token in verboten {
            #expect(throws: DecodingError.self, "durchgelassen: \(token)") {
                try decoder.decode(TopShelfStageFile.self, from: json(token))
            }
        }
    }

    /// Eine Datei der Fassung 1 (mit Bildadresse unter `image`) wird nicht gedeutet.
    @Test func aVersionOneFileIsRejected() {
        let alt = Data("""
        {"version":1,"generatedAt":"2026-11-14T10:00:00Z","entries":[]}
        """.utf8)
        #expect(throws: DecodingError.self) {
            try TopShelfStage.makeDecoder().decode(TopShelfStageFile.self, from: alt)
        }
    }

    // MARK: - Fortschritt

    @Test func progressIsOnlyValidWhereItMeansSomething() {
        // Fertig geschaut und nie begonnen gehoeren beide nicht auf die Buehne.
        for wert in [0.0, 1.0, -0.5, 1.5] {
            #expect(TopShelfStageEntry(
                section: .continueWatching, title: "X", imageFile: bild(),
                progress: wert, link: link("1")
            ) == nil, "durchgelassen: \(wert)")
        }
        // Angefangen, Position unbekannt: erlaubt, die Erweiterung zeigt dann keinen Balken.
        #expect(TopShelfStageEntry(
            section: .continueWatching, title: "X", imageFile: bild(),
            progress: nil, link: link("1")
        ) != nil)
        // Ein Entdecken-Eintrag hat keinen Fortschritt.
        #expect(TopShelfStageEntry(
            section: .discover, title: "X", imageFile: bild(), progress: 0.4, link: link("1")
        ) == nil)
    }

    @Test func titlesAreTrimmedAndBounded() {
        #expect(TopShelfStageEntry(
            section: .discover, title: "   ", imageFile: bild(), progress: nil, link: link("1")
        ) == nil)
        let zuLang = String(repeating: "a", count: TopShelfStageEntry.maxTitleLength + 1)
        #expect(TopShelfStageEntry(
            section: .discover, title: zuLang, imageFile: bild(), progress: nil, link: link("1")
        ) == nil)
        let getrimmt = TopShelfStageEntry(
            section: .discover, title: "  Backrooms \n", imageFile: bild(), progress: nil,
            link: link("1")
        )
        #expect(getrimmt?.title == "Backrooms")
    }

    // MARK: - Deckel und Dubletten

    @Test func sectionsAreCappedAndDuplicatesDropped() {
        var roh: [TopShelfStageEntry] = []
        for nummer in 1...20 {
            roh.append(eintrag("c\(nummer)"))
        }
        for nummer in 1...20 {
            roh.append(eintrag("d\(nummer)", section: .discover))
        }
        let datei = TopShelfStageFile(generatedAt: .now, entries: roh)
        #expect(datei.entries(in: .continueWatching).count == TopShelfStageFile.maxContinueEntries)
        #expect(datei.entries(in: .discover).count == TopShelfStageFile.maxDiscoverEntries)
        // Reihenfolge bleibt: Weiterschauen zuerst, innerhalb der Abschnitte wie uebergeben.
        #expect(datei.entries.first?.link == link("c1"))
        #expect(datei.entries(in: .discover).first?.link == link("d1"))
    }

    /// Derselbe Titel steht in Weiterschauen UND in Entdecken. Weiterschauen gewinnt, weil es
    /// zuerst kommt — sonst stuende dieselbe Kachel zweimal auf der Buehne.
    @Test func theSameTargetNeverAppearsTwice() {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("42"),
            eintrag("42", section: .discover),
            eintrag("43", section: .discover),
        ])
        #expect(datei.entries.count == 2)
        #expect(datei.entries(in: .continueWatching).map(\.link) == [link("42")])
        #expect(datei.entries(in: .discover).map(\.link) == [link("43")])
    }

    // MARK: - Roundtrip und Verfall

    @Test func roundTripKeepsEverythingThatMatters() throws {
        let jetzt = Date(timeIntervalSince1970: 1_788_000_000)
        let original = TopShelfStageFile(generatedAt: jetzt, entries: [
            eintrag("42", progress: 0.25),
            eintrag("43", progress: nil),
            eintrag("44", section: .discover),
        ])
        let daten = try TopShelfStage.makeEncoder().encode(original)
        let gelesen = try TopShelfStage.makeDecoder().decode(TopShelfStageFile.self, from: daten)
        #expect(gelesen == original)
        #expect(gelesen.version == TopShelfStageFile.currentVersion)
        #expect(gelesen.version == 2)
        #expect(gelesen.staleAfter == jetzt.addingTimeInterval(TopShelfStageFile.entryLifetime))
    }

    @Test func theEmptyStageIsAStatementNotAGap() throws {
        let datei = TopShelfStageFile.empty(generatedAt: .now)
        #expect(datei.isEmpty)
        let daten = try TopShelfStage.makeEncoder().encode(datei)
        let gelesen = try TopShelfStage.makeDecoder().decode(TopShelfStageFile.self, from: daten)
        #expect(gelesen.isEmpty)
    }

    // MARK: - I1: Die erzeugte Datei gegengelesen

    /// Nicht die Absicht wird geprueft, sondern der ERZEUGTE Text: Es darf darin **nirgends** eine
    /// Adresse stehen (kein `://`), und die Schluesselmenge ist genau die aufgezaehlte.
    @Test func theWrittenFileCarriesNoAddressAtAll() throws {
        let datei = TopShelfStageFile(generatedAt: .now, entries: [
            eintrag("42"), eintrag("43", section: .discover),
        ])
        let daten = try TopShelfStage.makeEncoder().encode(datei)
        let roh = try JSONSerialization.jsonObject(with: daten)

        // Gelesen wird der DEKODIERTE Text, nicht der rohe: JSONEncoder maskiert Schraegstriche
        // als \\/, ein Mustervergleich auf dem Rohtext faende eine Adresse deshalb nicht.
        var zeichenketten: [String] = []
        func sammle(_ knoten: Any) {
            switch knoten {
            case let text as String: zeichenketten.append(text)
            case let liste as [Any]: liste.forEach(sammle)
            case let objekt as [String: Any]: objekt.values.forEach(sammle)
            default: break
            }
        }
        sammle(roh)
        #expect(!zeichenketten.isEmpty, "Der Test prueft nichts, wenn gar kein Text gesammelt wurde.")
        #expect(zeichenketten.allSatisfy { !$0.contains("://") })

        // Die Schluesselmenge ist EXAKT diese — kein Feld auf Vorrat, in dem spaeter unbemerkt
        // ein Host landen koennte, und keins davon fehlt still.
        let eintraege = try #require((roh as? [String: Any])?["entries"] as? [[String: Any]])
        #expect(eintraege.count == 2)
        for eintrag in eintraege {
            #expect(Set(eintrag.keys).isSubset(of: [
                "section", "title", "imageFile", "progress", "kind", "source", "stream",
            ]))
        }
        let ersterEintrag = try #require(eintraege.first)
        #expect(Set(ersterEintrag.keys) == [
            "section", "title", "imageFile", "progress", "kind", "source", "stream",
        ])
    }
}
