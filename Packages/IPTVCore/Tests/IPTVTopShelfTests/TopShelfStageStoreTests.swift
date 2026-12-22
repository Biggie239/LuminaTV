import Foundation
import Testing
import IPTVModels
@testable import IPTVTopShelf

/// B-747 PR 2: Schreiber und Leser — Invarianten N1, N3 und N4 aus dem Plan.
@Suite struct TopShelfStageStoreTests {
    private let quelle = UUID()
    private static let bild = TopShelfImageFile(
        name: TopShelfImageFile.name(for: URL(string: "https://anbieter.example/cover.jpg")!)
    )!

    private func ziel() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-\(UUID().uuidString).json", isDirectory: false)
    }

    private func eintrag(_ streamID: String, progress: Double? = 0.4) -> TopShelfStageEntry {
        TopShelfStageEntry(
            section: .continueWatching,
            title: "Backrooms",
            imageFile: Self.bild,
            progress: progress,
            link: TopShelfDeepLink(kind: .vod, sourceID: quelle, streamID: streamID)!
        )!
    }

    /// B-757: Der Ablageort selbst, als Behauptung.
    ///
    /// **Warum das je fehlte:** In einem Testlauf gibt es keinen Gruppen-Container, also lieferte
    /// `fileURL(appGroupID:)` immer `nil` — der Ort war nirgends geprüft. Am Gerät lag die Datei
    /// deshalb bis zum 2026-09-01 in der **Wurzel** des Containers, wo tvOS nicht schreiben lässt,
    /// und die Bühne blieb leer.
    @Test func theFileLivesInLibraryCachesAndNotInTheContainerRoot() {
        let container = URL(fileURLWithPath: "/tmp/gruppe", isDirectory: true)
        let url = TopShelfStage.fileURL(inContainer: container)

        #expect(url.lastPathComponent == TopShelfStage.fileName)
        #expect(
            url.deletingLastPathComponent().path.hasSuffix("/gruppe/Library/Caches"),
            "Auf tvOS ist die Wurzel des geteilten Bereichs nicht beschreibbar (B-757, wie B-738)."
        )
        #expect(
            url.deletingLastPathComponent() != container,
            "Gegenprobe: Der alte Ort — die Wurzel — darf es nicht mehr sein."
        )
    }

    /// B-757: Der Schreiber legt einen fehlenden Ordner an.
    ///
    /// **Die alten Tests konnten das nicht finden**, weil sie ausnahmslos ins temporäre
    /// Verzeichnis schrieben — das existiert immer. `Data.write` legt keinen fehlenden Ordner an;
    /// auf einer frischen Installation hätte der erste Schreibvorgang deshalb scheitern können.
    @Test func writingCreatesAMissingDirectory() async throws {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-neu-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Library/Caches", isDirectory: true)
        #expect(
            !FileManager.default.fileExists(atPath: ordner.path),
            "Vorbedingung: Der Ordner darf noch nicht existieren, sonst prüft der Test nichts."
        )
        let url = ordner.appendingPathComponent(TopShelfStage.fileName, isDirectory: false)
        defer { try? FileManager.default.removeItem(at: ordner.deletingLastPathComponent()) }

        let schreiber = TopShelfStageWriter(fileURL: url)
        try await schreiber.write(TopShelfStageFile(generatedAt: .now, entries: [eintrag("1")]))

        let gelesen = TopShelfStageReader.read(from: url)
        #expect(gelesen?.entries.count == 1)
    }

    @Test func writtenFileIsReadBackUnchanged() async throws {
        let url = ziel()
        defer { try? FileManager.default.removeItem(at: url) }
        let schreiber = TopShelfStageWriter(fileURL: url)
        let datei = TopShelfStageFile(generatedAt: .now, entries: [eintrag("42"), eintrag("43")])

        try await schreiber.write(datei)
        #expect(TopShelfStageReader.read(from: url) == datei)
    }

    /// Ein zweiter Lauf ersetzt den Stand vollstaendig — es entsteht kein Mischstand aus
    /// alten und neuen Eintraegen.
    @Test func asecondWriteReplacesTheWholeStage() async throws {
        let url = ziel()
        defer { try? FileManager.default.removeItem(at: url) }
        let schreiber = TopShelfStageWriter(fileURL: url)

        try await schreiber.write(TopShelfStageFile(generatedAt: .now, entries: [eintrag("42")]))
        try await schreiber.write(TopShelfStageFile(generatedAt: .now, entries: [eintrag("99")]))

        let gelesen = try #require(TopShelfStageReader.read(from: url))
        #expect(gelesen.entries.map(\.link.streamID) == ["99"])
    }

    /// Invariante N4: Quelle weg, App zurueckgesetzt — eine geschriebene leere Datei, kein
    /// stehengelassener Altbestand.
    @Test func writingEmptyClearsThePreviousStage() async throws {
        let url = ziel()
        defer { try? FileManager.default.removeItem(at: url) }
        let schreiber = TopShelfStageWriter(fileURL: url)

        try await schreiber.write(TopShelfStageFile(generatedAt: .now, entries: [eintrag("42")]))
        try await schreiber.writeEmpty(generatedAt: .now)

        let gelesen = try #require(TopShelfStageReader.read(from: url))
        #expect(gelesen.isEmpty)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: - Invariante N3: jeder Defekt endet in nil

    /// **B-759: Eine zu alte Datei wird verworfen — leise.**
    ///
    /// Die Grenze sass vorher als `expirationDate` an jeder Kachel und war deshalb sichtbar: tvOS
    /// schrieb „noch 14 Tage" unter jedes Poster. Jetzt setzt der Leser sie durch, und das System
    /// zeigt einfach das statische Bild. Faellt dieser Test um, ist die Haushaltsfuehrung weg.
    @Test func eineZuAlteDateiWirdVerworfen() async throws {
        let url = ziel()
        let geschrieben = Date(timeIntervalSince1970: 1_000_000)
        let schreiber = TopShelfStageWriter(fileURL: url)
        try await schreiber.write(
            TopShelfStageFile(generatedAt: geschrieben, entries: [eintrag("42")])
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let kurzVorSchluss = geschrieben.addingTimeInterval(TopShelfStageFile.entryLifetime - 60)
        #expect(
            TopShelfStageReader.read(from: url, now: kurzVorSchluss)?.entries.count == 1,
            "Vorbedingung: Kurz vor der Grenze gilt die Datei noch."
        )

        let kurzDanach = geschrieben.addingTimeInterval(TopShelfStageFile.entryLifetime + 60)
        #expect(
            TopShelfStageReader.read(from: url, now: kurzDanach) == nil,
            "Nach der Grenze liefert der Leser nichts — tvOS zeigt dann das statische Bild."
        )
    }

    /// Eine Datei aus der Zukunft gilt als frisch. Eine verstellte Uhr ist kein Grund, eine Buehne
    /// zu leeren, die gerade erst geschrieben wurde.
    @Test func eineDateiAusDerZukunftGiltAlsFrisch() throws {
        let datei = TopShelfStageFile(
            generatedAt: Date(timeIntervalSince1970: 2_000_000), entries: [eintrag("42")]
        )
        #expect(datei.isStale(now: Date(timeIntervalSince1970: 1_000_000)) == false)
    }

    @Test func aMissingFileIsNotAnError() {
        #expect(TopShelfStageReader.read(from: ziel()) == nil)
    }

    /// Defekte am UMSCHLAG: gar kein JSON, fehlende oder unbekannte Fassung.
    @Test func everyEnvelopeDefectYieldsNoContent() throws {
        let jetzt = ISO8601DateFormatter().string(from: .now)
        let defekte: [(name: String, inhalt: String)] = [
            ("kein JSON", "das ist kein json"),
            ("leerer Text", ""),
            ("unbekannte Fassung", """
            {"version":99,"generatedAt":"\(jetzt)","entries":[]}
            """),
            ("Fassung fehlt", """
            {"generatedAt":"\(jetzt)","entries":[]}
            """),
        ]
        try pruefeAlleAbgewiesen(defekte)
    }

    /// Defekte am EINTRAG. Das Leser-Tor nimmt dieselbe Regel wie das Schreiber-Tor —
    /// eine von Hand geschriebene Datei kommt an keinem Konstruktor vorbei.
    @Test func everyEntryDefectYieldsNoContent() throws {
        let jetzt = ISO8601DateFormatter().string(from: .now)
        let bild = Self.bild.name
        let quelleRoh = quelle.uuidString

        func datei(_ eintrag: String) -> String {
            """
            {"version":2,"generatedAt":"\(jetzt)","entries":[\(eintrag)]}
            """
        }
        let defekte: [(name: String, inhalt: String)] = [
            ("unbekannte Art", datei("""
            {"section":"discover","title":"X","imageFile":"\(bild)","kind":"hoerspiel",
            "source":"\(quelleRoh)","stream":"42"}
            """)),
            ("Quelle keine UUID", datei("""
            {"section":"discover","title":"X","imageFile":"\(bild)","kind":"vod",
            "source":"nicht-uuid","stream":"42"}
            """)),
            ("leere Kennung", datei("""
            {"section":"discover","title":"X","imageFile":"\(bild)","kind":"vod",
            "source":"\(quelleRoh)","stream":""}
            """)),
            ("Fortschritt im falschen Abschnitt", datei("""
            {"section":"discover","title":"X","imageFile":"\(bild)","progress":0.5,
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
            ("fertig geschaut", datei("""
            {"section":"continue","title":"X","imageFile":"\(bild)","progress":1,
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
        ]
        try pruefeAlleAbgewiesen(defekte)
    }

    /// Defekte am BILD-VERWEIS (I2′): Alles außer einem Token wirft beim Lesen.
    @Test func everyImageTokenDefectYieldsNoContent() throws {
        let jetzt = ISO8601DateFormatter().string(from: .now)
        let bild = Self.bild.name
        let quelleRoh = quelle.uuidString

        func datei(_ eintrag: String) -> String {
            """
            {"version":2,"generatedAt":"\(jetzt)","entries":[\(eintrag)]}
            """
        }
        let defekte: [(name: String, inhalt: String)] = [
            ("Bildadresse statt Token", datei("""
            {"section":"discover","title":"X",
            "imageFile":"https://token:geheim@anbieter.example/p.jpg",
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
            ("Pfadzeichen im Token", datei("""
            {"section":"discover","title":"X","imageFile":"../../../etc/passwd",
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
            ("Token mit Dateiendung", datei("""
            {"section":"discover","title":"X","imageFile":"\(bild).jpg",
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
            ("Token in Großbuchstaben", datei("""
            {"section":"discover","title":"X","imageFile":"\(bild.uppercased())",
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
            ("Feld der Fassung 1 statt Token", datei("""
            {"section":"discover","title":"X","image":"https://artworks.thetvdb.com/p.jpg",
            "kind":"vod","source":"\(quelleRoh)","stream":"42"}
            """)),
        ]
        try pruefeAlleAbgewiesen(defekte)
    }

    private func pruefeAlleAbgewiesen(_ defekte: [(name: String, inhalt: String)]) throws {
        for defekt in defekte {
            let url = ziel()
            defer { try? FileManager.default.removeItem(at: url) }
            try Data(defekt.inhalt.utf8).write(to: url)
            #expect(TopShelfStageReader.read(from: url) == nil, "durchgelassen: \(defekt.name)")
        }
    }

    /// Ein einziger fauler Eintrag verdirbt die ganze Datei — bewusst so. Die Erweiterung
    /// soll das statische Bild zeigen, statt eine halb befuellte Buehne zu bauen und damit
    /// eine Luecke als Inhalt auszugeben.
    @Test func oneBadEntrySpoilsTheWholeFile() throws {
        let url = ziel()
        defer { try? FileManager.default.removeItem(at: url) }
        let jetzt = ISO8601DateFormatter().string(from: .now)
        let inhalt = """
        {"version":2,"generatedAt":"\(jetzt)","entries":[
        {"section":"continue","title":"Gut","imageFile":"\(Self.bild.name)",
         "progress":0.5,"kind":"vod","source":"\(quelle.uuidString)","stream":"1"},
        {"section":"continue","title":"Schlecht","imageFile":"kein-token",
         "progress":0.5,"kind":"vod","source":"\(quelle.uuidString)","stream":"2"}]}
        """
        try Data(inhalt.utf8).write(to: url)
        #expect(TopShelfStageReader.read(from: url) == nil)
    }
}
