import Foundation

/// Ort und Kodierung der Bühnen-Datei — B-747 PR 2.
public enum TopShelfStage: Sendable {
    /// Dieselbe Kennung wie im tvOS-Entitlement (Gate A, PR #430). Beide Prozesse — App und
    /// Erweiterung — kommen nur über sie an dieselbe Datei.
    public static let appGroupID = "group.de.lokalwerk.iptv"

    /// Die Fassung steht im Namen UND im Umschlag. Der Name sorgt dafür, dass eine neue Fassung
    /// die alte Datei nicht überschreibt, solange noch eine alte Erweiterung liest. Fassung 2
    /// (B-868) trägt Bild-Verweise statt Adressen.
    public static let fileName = "topshelf-stage-v2.json"

    /// Frühere Dateinamen. Der Schreiber räumt sie nach dem ersten Schreiben der neuen Fassung ab:
    /// Der Leser kennt nur die aktuelle Fassung, eine liegengebliebene v1 mit Bildadressen wäre
    /// bloß toter Inhalt im geteilten Bereich.
    static let legacyFileNames = ["topshelf-stage-v1.json"]

    /// Der Unterordner im geteilten Bereich — **nicht dessen Wurzel** (B-757).
    ///
    /// **Am Gerät belegt, nicht vermutet.** Bis zum 2026-09-01 lag die Datei in der Wurzel des
    /// Gruppen-Containers. Dort entstand sie auf der Apple TV **nie**: Der heruntergeladene
    /// Container enthielt ausschließlich `Library/`, und auch die SwiftData-Speicher der App
    /// liegen dort unter `Library/Caches` statt in der Wurzel. tvOS beschränkt den dauerhaften
    /// Speicher — dieselbe Grenze, an der schon B-738 der Reset-Marker scheiterte
    /// (`NSCocoaErrorDomain 513`, keine Schreibberechtigung).
    ///
    /// **Der Preis, bewusst getragen:** `Caches` darf das System jederzeit leeren. Das ist
    /// hinnehmbar, weil die Bühne kein Bestand ist, sondern eine Ableitung: Der nächste Aufbau
    /// der Startseite schreibt sie ohnehin neu. Fehlt sie zwischendurch, zeigt tvOS das
    /// statische Bild — derselbe Zustand wie vor dem ersten Schreiben.
    static let directoryName = "Library/Caches"

    /// `nil`, wenn der geteilte Bereich fehlt — auf einem Gerät ohne das Entitlement, im
    /// Simulator ohne bereitgestellte Gruppe, oder in einem Testlauf.
    public static func fileURL(appGroupID: String = appGroupID) -> URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
            .map(fileURL(inContainer:))
    }

    /// Die reine Zusammensetzung, ohne `FileManager` — **damit der Ablageort prüfbar ist**
    /// (B-757). In einem Testlauf gibt es keinen Gruppen-Container, `fileURL(appGroupID:)`
    /// liefert dort also immer `nil` und könnte den Ort nie belegen. Genau diese Lücke ließ den
    /// Fehler durch: Der Ort war nirgends behauptet, also fiel auch nicht auf, dass er falsch war.
    public static func fileURL(inContainer containerURL: URL) -> URL {
        containerURL
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    /// Das Bildverzeichnis (B-868): `<Container>/Library/Caches/TopShelfImages`. Der Pfad wird
    /// **nur hier** gebaut; die Erweiterung erhält nie einen Pfad aus der Datei.
    public static func imageDirectoryURL(inContainer containerURL: URL) -> URL {
        containerURL.appendingPathComponent(TopShelfImageFile.directoryName, isDirectory: true)
    }

    /// Die Bilddatei zu einem geprüften Verweis: `<Bildverzeichnis>/<name>.jpg`.
    public static func imageURL(inContainer containerURL: URL, file: TopShelfImageFile) -> URL {
        imageURL(inDirectory: imageDirectoryURL(inContainer: containerURL), file: file)
    }

    /// Die **eine** Stelle, an der Bildverzeichnis und Verweis zu einem Dateipfad werden
    /// (Plan §4.2) — Erweiterung und `TopShelfImageStore` gehen beide hierüber.
    static func imageURL(inDirectory directoryURL: URL, file: TopShelfImageFile) -> URL {
        directoryURL.appendingPathComponent(file.fileName, isDirectory: false)
    }

    /// ISO-8601 statt Sekunden seit 1970: Die Datei wird bei der Sichtprüfung im Container von
    /// Hand gelesen, und ein Zeitstempel, den ein Mensch sofort einordnet, ist dort mehr wert
    /// als ein paar gesparte Zeichen.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// Der einzige Schreiber (Invariante N2).
///
/// **Warum ein Actor.** Mehrere Startseiten-Aufbauten kurz hintereinander sind der Normalfall,
/// nicht der Randfall — Quellenwechsel, nachgeladenes Artwork, Rückkehr aus der Wiedergabe.
/// Ohne Serialisierung liefen zwei Schreibläufe ineinander. Die Sperre sitzt hier an der
/// Mutation selbst und nicht beim Auslöser.
///
/// **Warum trotzdem atomar geschrieben wird** (Invariante N1): Der Actor schützt nur gegen die
/// eigenen Läufe. Der Leser sitzt in einem FREMDEN Prozess und kennt diesen Actor nicht — er
/// darf nie ein Fragment sehen. `Data.write(options: .atomic)` schreibt in eine Nachbardatei
/// und tauscht sie um; der Leser bekommt damit entweder den alten oder den neuen Stand.
public actor TopShelfStageWriter {
    private let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `nil`, wenn der geteilte Bereich nicht erreichbar ist. Der Aufrufer lässt das Schreiben
    /// dann weg, statt einen Ersatzort zu erfinden.
    public init?(appGroupID: String = TopShelfStage.appGroupID) {
        guard let url = TopShelfStage.fileURL(appGroupID: appGroupID) else { return nil }
        self.fileURL = url
    }

    /// **Der Ordner wird vor dem Schreiben angelegt** (B-757). `Library/Caches` im geteilten
    /// Bereich existiert auf einem eingerichteten Gerät bereits, aber nicht zwangsläufig auf
    /// einer frischen Installation — und `Data.write` legt keinen fehlenden Ordner an. Ein
    /// bestehender Ordner ist dabei kein Fehler (`withIntermediateDirectories: true`).
    @discardableResult
    public func write(_ file: TopShelfStageFile) throws -> URL {
        let daten = try TopShelfStage.makeEncoder().encode(file)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try daten.write(to: fileURL, options: .atomic)
        removeLegacyFiles()
        return fileURL
    }

    /// Best effort: Ein nicht löschbarer Altbestand ist harmlos (der Leser ignoriert ihn) und
    /// darf das erfolgreiche Schreiben der neuen Datei nicht scheitern lassen.
    private func removeLegacyFiles() {
        let directory = fileURL.deletingLastPathComponent()
        for name in TopShelfStage.legacyFileNames {
            try? FileManager.default.removeItem(
                at: directory.appendingPathComponent(name, isDirectory: false)
            )
        }
    }

    /// Invariante N4: Quelle gelöscht oder deaktiviert, App zurückgesetzt, nichts mehr
    /// anzuzeigen. Eine leere Datei ist eine Aussage; eine stehengelassene alte ist eine Lüge.
    @discardableResult
    public func writeEmpty(generatedAt: Date) throws -> URL {
        try write(.empty(generatedAt: generatedAt))
    }
}

/// Der Leser (Invariante N3) — er wirft nie und repariert nie.
///
/// Er läuft im Prozess der Erweiterung, die binnen Sekundenbruchteilen antworten muss und den
/// Bildschirm des Nutzers blockiert. Jeder Defekt — Datei fehlt, unlesbar, unbekannte Fassung,
/// ein Eintrag verletzt I1/I2 — endet in `nil`. Das System zeigt dann das statische Bühnenbild.
/// Ein Reparaturversuch im fremden Prozess wäre die falsche Stelle: Schreiben darf dort nichts.
public enum TopShelfStageReader: Sendable {
    /// **Eine zu alte Datei ist ein Defekt wie jeder andere (B-759)** und endet deshalb ebenso in
    /// `nil`. Die Grenze sass vorher als `expirationDate` an jeder Kachel — dort war sie wirksam,
    /// aber sichtbar: tvOS schrieb „noch 14 Tage" unter jedes Poster. Hier tut sie dasselbe, ohne
    /// dem Nutzer eine Frist zu versprechen, die es nicht gibt.
    public static func read(from fileURL: URL, now: Date = Date()) -> TopShelfStageFile? {
        guard let daten = try? Data(contentsOf: fileURL),
              let datei = try? TopShelfStage.makeDecoder().decode(TopShelfStageFile.self, from: daten),
              !datei.isStale(now: now)
        else { return nil }
        return datei
    }

    public static func read(
        appGroupID: String = TopShelfStage.appGroupID, now: Date = Date()
    ) -> TopShelfStageFile? {
        guard let url = TopShelfStage.fileURL(appGroupID: appGroupID) else { return nil }
        return read(from: url, now: now)
    }
}
