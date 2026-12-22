import Testing
import Foundation
@testable import IPTVSync

/// Die Dateiablage der Hintergrund-Übertragung (B-744).
///
/// **Das Alter wird gesetzt, nicht geerbt.** Ein Test, der den Zeitstempel des Dateisystems
/// stehen lässt, prüft nicht die Frischeregel, sondern das Verhältnis zweier Uhren — und das ist
/// nicht einmal stabil: `jetzt` entsteht beim Anlegen dieses Typs, die Datei Millisekunden
/// später, ihr Alter ist damit knapp **negativ**. Genau daran sind diese Tests einmal gescheitert,
/// nachdem die Regel (zu Recht) auch negative Alter ablehnte. Jeder Testfall stellt sein Alter
/// deshalb selbst her.
@Suite("PlaylistStagingStore")
struct PlaylistStagingStoreTests {
    private let jetzt = Date()

    private func makeRoot() throws -> URL {
        let root = URL(filePath: NSTemporaryDirectory())
            .appending(path: "playlist-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Legt eine Systemdatei an, wie sie eine Übertragung hinterlassen würde.
    private func makeTemporaryFile(_ inhalt: String) throws -> URL {
        let url = URL(filePath: NSTemporaryDirectory())
            .appending(path: "transfer-\(UUID().uuidString)")
        try Data(inhalt.utf8).write(to: url)
        return url
    }

    /// Der tatsächliche Inhalt der Ablage — für Zusagen der Form „danach liegt da nichts mehr".
    /// `usableFileURL` allein belegt das nicht: Es liefert auch `nil`, wenn die Datei noch da ist.
    private func stagingInhalt(_ root: URL) throws -> [URL] {
        let verzeichnis = root.appending(path: "Staging", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: verzeichnis.path(percentEncoded: false)) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: verzeichnis, includingPropertiesForKeys: nil)
    }

    /// Negative Werte sind ausdrücklich erlaubt — sie stellen einen Zeitstempel aus der Zukunft her.
    private func setAge(_ url: URL, seconds: TimeInterval, now: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-seconds)], ofItemAtPath: url.path(percentEncoded: false)
        )
    }

    /// Legt eine Playlist ab und setzt ihr Alter **ausdrücklich** relativ zur Testuhr.
    ///
    /// Gefunden wird die Datei über eine Uhr eine Stunde nach `jetzt`: Das ergibt garantiert ein
    /// positives Alter innerhalb der Frist, unabhängig davon, wie das Dateisystem stempelt. So
    /// bleibt die Namensbildung Sache der Ablage und wird hier nicht ein zweites Mal nachgebaut.
    @discardableResult
    private func stage(
        _ store: PlaylistStagingStore, _ inhalt: String,
        sourceID: UUID, digest: String, alter: TimeInterval = 60
    ) throws -> URL {
        try store.stage(from: try makeTemporaryFile(inhalt), sourceID: sourceID, playlistDigest: digest)
        let datei = try #require(
            store.usableFileURL(
                sourceID: sourceID, playlistDigest: digest, now: jetzt.addingTimeInterval(3_600)
            ),
            "Die eben abgelegte Datei war nicht auffindbar."
        )
        try setAge(datei, seconds: alter, now: jetzt)
        return datei
    }

    @Test("Eine übernommene Playlist ist danach lesbar")
    func uebernahmeUndLesen() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()

        try stage(store, "#EXTM3U", sourceID: quelle, digest: "abc")
        let datei = try #require(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt))

        #expect(try String(contentsOf: datei, encoding: .utf8) == "#EXTM3U")
    }

    /// **Der Abdruck ist die ganze Zuordnung.** Zeigt die Quelle inzwischen auf eine andere
    /// Playlist, ist die alte Datei wertlos — sie einzuspielen hieße, den Katalog aus einer
    /// Adresse zu füllen, die der Nutzer längst ersetzt hat.
    @Test("Ein anderer Abdruck derselben Quelle wird nicht verwendet")
    func andererAbdruckWirdVerworfen() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()

        try stage(store, "alt", sourceID: quelle, digest: "abdruck-alt")

        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abdruck-neu", now: jetzt) == nil)
        // Und sie liegt danach auch nicht mehr herum: Sie gehört zu keiner gültigen Playlist mehr.
        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abdruck-alt", now: jetzt) == nil)
    }

    @Test("Eine fremde Quelle sieht die Datei nicht")
    func fremdeQuelleSiehtNichts() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()

        try stage(store, "inhalt", sourceID: quelle, digest: "abc")

        #expect(store.usableFileURL(sourceID: UUID(), playlistDigest: "abc", now: jetzt) == nil)
        // Die Prüfung der fremden Quelle darf die fremde Datei nicht mitnehmen.
        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt) != nil)
    }

    /// Ein „Aktualisieren", das stillschweigend Stunden alte Daten einspielt, wäre gelogen.
    @Test("Jenseits der Frist gilt die Datei als veraltet")
    func fristGreift() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()

        try stage(
            store, "inhalt", sourceID: quelle, digest: "abc",
            alter: PlaylistTransferAssessment.stagedFileMaximumAge + 60
        )

        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt) == nil)
    }

    @Test("Knapp innerhalb der Frist bleibt sie gültig")
    func knappInnerhalbDerFrist() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()

        try stage(
            store, "inhalt", sourceID: quelle, digest: "abc",
            alter: PlaylistTransferAssessment.stagedFileMaximumAge - 60
        )

        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt) != nil)
    }

    /// Das Alter entsteht als „jetzt minus Änderungsdatum" und wird
    /// negativ, sobald der Zeitstempel in der Zukunft liegt — eine zurückgestellte Systemuhr
    /// genügt. Die frühere Prüfung war eine reine Obergrenze und hielt das für frisch: Die Datei
    /// wäre gültig geblieben, bis die Uhr aufgeholt hat, also **deutlich länger** als die
    /// zugesagten zwölf Stunden.
    @Test("Ein Zeitstempel aus der Zukunft macht die Datei nicht unsterblich")
    func zukunftszeitstempelWirdVerworfen() throws {
        let root = try makeRoot()
        let store = PlaylistStagingStore(root: root)
        let quelle = UUID()

        try stage(
            store, "inhalt", sourceID: quelle, digest: "abc",
            alter: -(PlaylistTransferAssessment.stagedFileMaximumAge * 10)
        )

        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt) == nil)
        // Und sie liegt danach nicht mehr da: Eine unbrauchbare Datei stillschweigend zu behalten
        // hieße, sie beim nächsten Blick auf die Uhr doch noch einzuspielen.
        #expect(try stagingInhalt(root).isEmpty)
    }

    @Test("Der Sweep räumt auch Dateien mit Zukunftszeitstempel")
    func sweepRaeumtZukunft() throws {
        let root = try makeRoot()
        let store = PlaylistStagingStore(root: root)
        let quelle = UUID()

        try stage(store, "a", sourceID: quelle, digest: "abc", alter: -3_600)

        // Die Quelle lebt — geräumt wird sie allein wegen des unmöglichen Alters.
        try store.sweep(keeping: [quelle], now: jetzt)

        #expect(try stagingInhalt(root).isEmpty)
    }

    @Test("Verworfen heißt weg")
    func verwerfen() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()
        try stage(store, "inhalt", sourceID: quelle, digest: "abc")

        try store.remove(sourceID: quelle)

        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt) == nil)
    }

    /// Ohne vorherige Übertragung gibt es das Verzeichnis noch gar nicht. Das ist der
    /// Normalzustand und kein Fehler.
    @Test("Räumen ohne Ablage ist still erlaubt")
    func raeumenOhneAblage() throws {
        let store = PlaylistStagingStore(root: try makeRoot())

        try store.remove(sourceID: UUID())
        try store.sweep(keeping: [], now: jetzt)
        try store.removeAll()
    }

    @Test("Der Sweep behält lebende Quellen und räumt den Rest")
    func sweep() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let lebt = UUID()
        let gelöscht = UUID()
        try stage(store, "a", sourceID: lebt, digest: "abc")
        try stage(store, "b", sourceID: gelöscht, digest: "def")

        try store.sweep(keeping: [lebt], now: jetzt)

        #expect(store.usableFileURL(sourceID: lebt, playlistDigest: "abc", now: jetzt) != nil)
        #expect(store.usableFileURL(sourceID: gelöscht, playlistDigest: "def", now: jetzt) == nil)
    }

    @Test("Der Sweep räumt auch zu alte Dateien lebender Quellen")
    func sweepRaeumtVeraltetes() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()
        try stage(
            store, "a", sourceID: quelle, digest: "abc",
            alter: PlaylistTransferAssessment.stagedFileMaximumAge + 60
        )

        try store.sweep(keeping: [quelle], now: jetzt)

        #expect(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt) == nil)
    }

    /// **Die zeitliche Räumung kennt keine Quellen.** Der Übertragungsdienst weiß nicht, welche
    /// Quellen es noch gibt — die liegen in SwiftData. Er kann aber gefahrlos wegräumen, was
    /// ohnehin niemand mehr verwenden dürfte, und darf dabei nichts Gültiges mitnehmen.
    @Test("Die zeitliche Räumung nimmt nur Abgelaufenes mit")
    func sweepExpiredNimmtNurAbgelaufenes() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let frisch = UUID()
        let alt = UUID()
        try stage(store, "a", sourceID: frisch, digest: "abc")
        try stage(
            store, "b", sourceID: alt, digest: "def",
            alter: PlaylistTransferAssessment.stagedFileMaximumAge + 60
        )

        try store.sweepExpired(now: jetzt)

        #expect(store.usableFileURL(sourceID: frisch, playlistDigest: "abc", now: jetzt) != nil)
        #expect(store.usableFileURL(sourceID: alt, playlistDigest: "def", now: jetzt) == nil)
    }

    /// Eine Datei, deren Name nicht dem Muster folgt, gehört niemandem — und kann niemandem
    /// fehlen. Ohne diesen Zweig bliebe sie für immer liegen.
    @Test("Der Sweep räumt namenlose Fremdkörper")
    func sweepRaeumtFremdkoerper() throws {
        let root = try makeRoot()
        let store = PlaylistStagingStore(root: root)
        try stage(store, "a", sourceID: UUID(), digest: "abc")
        let fremd = root.appending(path: "Staging", directoryHint: .isDirectory).appending(path: "kein-uuid-name")
        try Data("x".utf8).write(to: fremd)

        try store.sweep(keeping: [], now: jetzt)

        #expect(!FileManager.default.fileExists(atPath: fremd.path(percentEncoded: false)))
    }

    @Test("Das Zurücksetzen räumt die gesamte Ablage")
    func zuruecksetzenRaeumtAlles() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let erste = UUID()
        let zweite = UUID()
        try stage(store, "a", sourceID: erste, digest: "abc")
        try stage(store, "b", sourceID: zweite, digest: "def")

        try store.removeAll()

        #expect(store.usableFileURL(sourceID: erste, playlistDigest: "abc", now: jetzt) == nil)
        #expect(store.usableFileURL(sourceID: zweite, playlistDigest: "def", now: jetzt) == nil)
    }

    // MARK: - Wiederaufnahme (PR 3)

    /// Die Wiederaufnahme fragt ohne Abdruck, weil sie die Adresse nicht kennt — sie liegt in der
    /// Keychain. Gemeldet werden darf deshalb nur, was auch wirklich noch gilt.
    @Test("Gemeldet werden die Quellen mit gültiger Datei")
    func offeneQuellen() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let frisch = UUID()
        let alt = UUID()
        try stage(store, "a", sourceID: frisch, digest: "abc")
        try stage(
            store, "b", sourceID: alt, digest: "def",
            alter: PlaylistTransferAssessment.stagedFileMaximumAge + 60
        )

        #expect(store.stagedSourceIDs(now: jetzt) == [frisch])
    }

    /// Ein Zeitstempel aus der Zukunft ist genauso unbrauchbar wie ein zu alter — sonst führte er
    /// zu einer Wiederaufnahme, die anschließend doch nichts findet.
    @Test("Eine Datei aus der Zukunft wird nicht zur Wiederaufnahme gemeldet")
    func zukunftWirdNichtGemeldet() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()
        try stage(store, "a", sourceID: quelle, digest: "abc", alter: -3_600)

        #expect(store.stagedSourceIDs(now: jetzt).isEmpty)
    }

    @Test("Ohne Ablage gibt es nichts fortzusetzen")
    func nichtsFortzusetzen() throws {
        let store = PlaylistStagingStore(root: try makeRoot())

        #expect(store.stagedSourceIDs(now: jetzt).isEmpty)
    }

    /// **ADR 0002 am Dateisystem.** Der Name darf die Adresse nicht tragen — auch nicht in Teilen.
    /// Geprüft wird der tatsächlich geschriebene Name, nicht die Absicht.
    @Test("Kein Adressbestandteil landet im Dateinamen")
    func keineAdresseImNamen() throws {
        let root = try makeRoot()
        let store = PlaylistStagingStore(root: root)
        let quelle = UUID()
        let abdruck = ImportMapping.stableDigest("http://anbieter.example/live/nutzer/geheim123/playlist.m3u")

        try stage(store, "inhalt", sourceID: quelle, digest: abdruck)

        let name = try #require(try stagingInhalt(root).first).lastPathComponent
        #expect(!name.contains("anbieter.example"))
        #expect(!name.contains("geheim123"))
        #expect(name.hasPrefix(quelle.uuidString))
    }

    /// Zwei iPad-Fenster können dieselbe Quelle gleichzeitig fertig übertragen. „Letzter gewinnt"
    /// ist richtig — eine halb überschriebene Datei wäre es nicht.
    @Test("Eine zweite Übernahme ersetzt die erste vollständig")
    func zweiteUebernahmeErsetzt() throws {
        let store = PlaylistStagingStore(root: try makeRoot())
        let quelle = UUID()

        try stage(store, "erster-lauf", sourceID: quelle, digest: "abc")
        try stage(store, "zweiter", sourceID: quelle, digest: "abc")

        let datei = try #require(store.usableFileURL(sourceID: quelle, playlistDigest: "abc", now: jetzt))
        #expect(try String(contentsOf: datei, encoding: .utf8) == "zweiter")
    }
}
