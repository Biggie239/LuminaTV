import CryptoKit
import Foundation
import IPTVModels

/// Poster-Bilddaten auf der Platte (B-723).
///
/// **Warum es das gibt:** Bis hierher war jedes Poster nach dem Beenden der App weg. Dauerhaft lag
/// nur die *Adresse* (`CachedEnrichment.posterURL`); das Bild selbst hing im Arbeitsspeicher
/// (`PosterImageCache`, 64 MB), und die Bytes kamen über `URLSession.shared` ohne eigenen
/// `URLCache`. Nach jedem Start — und schon vorher bei Speicherdruck — wurde alles neu geholt.
///
/// **Gespeichert werden die Rohbytes, geschlüsselt über die Adresse — nicht je Anzeigegröße.**
/// Verkleinert wird ohnehin erst beim Dekodieren (`decodePosterImage(maxPixelSize:)`), und eine
/// Datei je Adresse teilen sich Zeile, Raster und Bühne. Der Schlüssel ist damit derselbe wie der
/// der Flug-Zusammenfassung im Preheater — die beiden Schichten können nicht auseinanderlaufen.
///
/// **Der Speicher spart, er trägt keine Korrektheit.** Jeder Plattenfehler ist folgenlos und wird
/// nicht wiederholt: nicht lesbar heißt „aus dem Netz laden", nicht schreibbar heißt „diesmal eben
/// nicht". Dieselbe Regel wie beim Synthese-Merker aus B-719.
///
/// **Er liegt bewusst im Cache-Verzeichnis** — anders als `DownloadArtworkStore`, der neben den
/// Downloads liegt und überleben *muss*, weil ein Offline-Titel sein Bild dabeihaben soll. Ein
/// Katalog-Poster muss das nicht. Die Folge wird ausdrücklich angenommen: **iOS darf sich diesen
/// Platz zurückholen.** Die Obergrenze ist eine Zusage von uns an das Gerät, keine Zusage des
/// Systems an uns. Ein `isExcludedFromBackup`-Flag gibt es hier deshalb **nicht**: `Library/Caches`
/// wird ohnehin nie ins iCloud-Backup aufgenommen, und ein Flag, das nichts bewirkt, sähe nur so
/// aus, als täte es etwas.
public actor PosterDiskStore {

    /// Ab hier wird aufgeräumt. Nutzerentscheid 2026-08-16: 250 MB; Nutzerentscheid 2026-10-17
    /// (B-823): 500 MB, weil seit dem auch Szenenbilder, Besetzungs- und Folgenbilder der
    /// Detailseiten auf iPhone/iPad hier liegen.
    public static let defaultCapacityBytes = 500 * 1024 * 1024
    /// Bis hierher wird heruntergeräumt — in einer Runde statt einzeln, sonst räumte jeder weitere
    /// Abruf sofort erneut auf. Seit B-823: 400 MB.
    public static let defaultTargetBytes = 400 * 1024 * 1024

    public static let shared = PosterDiskStore()

    private let root: URL
    private let capacityBytes: Int
    private let targetBytes: Int
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    /// **Eine obere Schätzung, kein Kassenbuch.** Sie darf zu hoch liegen — etwa nachdem iOS selbst
    /// Dateien entfernt hat. Jede Aufräumrunde ersetzt sie durch den frisch gezählten Wert, und die
    /// Runde muss das Verzeichnis für die Sortierung ohnehin auflisten. Ein zu hoher Stand kostet
    /// damit höchstens eine Runde zu früh, die sich selbst korrigiert.
    private var estimatedTotalBytes: Int?
    private var didSweepTemporaryFiles = false

    /// Welche Datei in diesem Lauf schon ihr Datum bekommen hat, und für welchen Tag. Ohne diese
    /// Tabelle erzeugte jedes Scrollen einen Schreibvorgang je sichtbarer Karte.
    ///
    /// Gedeckelt: Eine lange Sitzung über einen großen Katalog darf hier keine Zehntausende
    /// Einträge anlegen. Ist der Deckel voll, wird die Tabelle geleert — sie ist eine reine
    /// Ersparnis, ihr Verlust kostet höchstens je Datei einen zusätzlichen Zugriff.
    private var refreshedOn: [String: Date] = [:]
    private let refreshedOnCapacity = 10_000

    private var fileManager: FileManager { .default }

    /// `root` ist in Produktion das Cache-Verzeichnis, in Tests ein Temp-Verzeichnis. Die Grenzen
    /// und die Uhr sind injizierbar, weil sonst weder die Verdrängung (niemand schreibt 500 MB in
    /// einem Test) noch das Zusammenfassen der Datums-Auffrischung prüfbar wäre.
    public init(
        root: URL? = nil,
        capacityBytes: Int = PosterDiskStore.defaultCapacityBytes,
        targetBytes: Int = PosterDiskStore.defaultTargetBytes,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.root = root ?? Self.defaultRoot()
        self.capacityBytes = max(1, capacityBytes)
        // Ein Ziel oberhalb der Schwelle ergäbe eine Runde, die nichts räumt und sofort wieder
        // anspringt. Lieber eine klare Untergrenze als ein stiller Sonderfall.
        self.targetBytes = min(max(0, targetBytes), max(1, capacityBytes))
        self.calendar = calendar
        self.now = now
    }

    private static func defaultRoot() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL.temporaryDirectory
        return caches.appending(path: "PosterImages", directoryHint: .isDirectory)
    }

    /// B-728: Der App-Reset braucht diese Wurzel als Löschziel (`DirectoryTreeReset`) — nur die
    /// URL, keine Verhaltensänderung. `PosterDiskStore.shared` bleibt die einzige echte Instanz;
    /// dieser Zugriff öffnet keinen zweiten Schreibweg.
    public static func productionCacheDirectory() -> URL {
        defaultRoot()
    }

    // MARK: - Lesen

    /// Die gespeicherten Bytes dieser Adresse, oder `nil`.
    ///
    /// Ein Treffer frischt nebenbei das „zuletzt angesehen"-Datum auf — **höchstens einmal je Tag
    /// und Datei**, siehe `touchIfStale`.
    public func data(for url: URL) -> Data? {
        let name = Self.fileName(for: url)
        guard let data = try? Data(contentsOf: fileURL(name)) else { return nil }
        touchIfStale(name)
        return data
    }

    // MARK: - Schreiben

    /// Legt die Bytes ab, falls für diese Adresse noch nichts da ist, und räumt danach auf.
    ///
    /// **Die erste Schreibung gewinnt.** Der Preheater fasst gleiche Adressen zwar zu einem Flug
    /// zusammen, aber alle Wartenden dieses Flugs rufen hier je einmal an. Die Prüfung sitzt
    /// deshalb an der Schreibtür und nicht an der Aufrufstelle: Eine Regel „bitte vorher fragen"
    /// vergisst die nächste hinzukommende Aufrufstelle.
    ///
    /// **Die Schreibtür meldet ihren Ausgang** (B-898 R3b): Wer wissen muss, ob die Datei danach
    /// wirklich liegt (`PosterImagePreheater.warmDisk`), unterscheidet „geschrieben“, „war schon da“ und
    /// „nicht geschrieben“ (Vorbereitung gescheitert, Schreiben pausiert während eines Resets). Die
    /// übrigen Aufrufer ignorieren das Ergebnis wie bisher.
    @discardableResult
    public func store(_ data: Data, for url: URL) -> StoreOutcome {
        guard !data.isEmpty else { return .notWritten }
        let name = Self.fileName(for: url)
        // Stand vor dem Schreiben holen. Danach hätte die frische Zählung die neue Datei schon
        // dabei, und die Addition zählte sie ein zweites Mal.
        let bisher = estimatedTotalBytes ?? measuredTotalBytes()
        let outcome = writeAtomically(data, name: name)
        guard outcome == .written else { return outcome }
        estimatedTotalBytes = bisher + data.count
        remember(name, on: calendar.startOfDay(for: now()))
        evictIfNeeded(keeping: name)
        return .written
    }

    /// Wie `store(_:for:)`, aber nur, solange der rufende Auftrag nicht abgebrochen ist — geprüft
    /// auf dem Aktor, unmittelbar vor dem Schreiben (EPG-Icons: ein Abruf, auf den
    /// niemand mehr wartet, legt nichts ab).
    @discardableResult
    func storeUnlessCancelled(_ data: Data, for url: URL) -> StoreOutcome {
        guard !Task.isCancelled else { return .notWritten }
        return store(data, for: url)
    }

    /// Ausgang von `store(_:for:)`.
    public enum StoreOutcome: Sendable, Equatable {
        /// Eine neue Datei ist entstanden.
        case written
        /// Für diese Adresse lag schon eine Datei da (die erste Schreibung gewinnt).
        case alreadyPresent
        /// Es liegt nichts: leere Bytes, Vorbereitung gescheitert, Schreiben pausiert oder Fehler.
        case notWritten
    }

    /// Entfernt die Datei **nur, wenn sie noch genau die Bytes trägt, die der Aufrufer geprüft hat**
    /// (B-898 R3b). Zwischen dem Lesen und dem Urteil „unbrauchbar“ liegt eine asynchrone Probe;
    /// hat inzwischen ein anderer Lauf die Datei repariert, darf die späte Probe die gute Datei nicht löschen.
    /// `true`: Die Datei ist weg (oder war nicht mehr da). `false`: Sie wurde inzwischen ersetzt und bleibt stehen —
    /// der Aufrufer liest den aktuellen Treffer erneut.
    @discardableResult
    public func remove(_ url: URL, ifMatching observed: Data) -> Bool {
        guard let current = try? Data(contentsOf: fileURL(Self.fileName(for: url))) else { return true }
        guard current == observed else { return false }
        remove(url)
        return true
    }

    /// Entfernt eine einzelne Datei — für Bytes, die sich beim Dekodieren als unbrauchbar
    /// herausgestellt haben.
    ///
    /// **Der Stand wird dabei bewusst NICHT korrigiert:** Wie groß die Datei war, weiß hier
    /// niemand mehr, und ein geratener Abzug wäre schlechter als ein Stand, den die nächste
    /// Aufräumrunde ohnehin frisch zählt.
    public func remove(_ url: URL) {
        let name = Self.fileName(for: url)
        try? fileManager.removeItem(at: fileURL(name))
        refreshedOn[name] = nil
    }

    /// Leert den Speicher vollständig — der Knopf aus den Einstellungen.
    ///
    /// Verlustfrei: Jedes Bild kommt beim nächsten Ansehen von allein zurück. Eine Ladung, die
    /// gerade unterwegs ist, legt ihr Ergebnis danach ab; die Zeile zeigt dann eine frische Datei
    /// statt einer Null. Das ist richtig so und wird nicht verhindert — dafür bräuchte es eine
    /// Epoche, die hier nichts kauft.
    public func clear() {
        try? fileManager.removeItem(at: directory)
        // `nil`, nicht `0`. Das Löschen kann scheitern; ein zu niedriger Stand heilt sich nicht,
        // weil die Aufräumrunde nur anspringt, wenn der Schätzer die Schwelle reißt.
        forgetInMemoryState()
    }

    /// B-728: Der App-Reset löscht das Verzeichnis von außen (`DirectoryTreeReset`). Der
    /// Prozess-Singleton merkt sich sonst Schätzer und Datums-Tabelle für Dateien, die
    /// nicht mehr da sind. Kein zweites Löschen — nur den Arbeitsspeicher zurücksetzen.
    public func resetAfterExternalClear() {
        forgetInMemoryState()
    }

    /// **Barriere für den App-Reset** (B-817): kehrt erst zurück, wenn ein
    /// gerade laufender Schreibvorgang durch ist.
    ///
    /// Die Sperre (`ActivityQuiesce`) hält nur Schreiber auf, die NACH ihrem Schließen beginnen.
    /// Einer, der die Prüfung schon passiert hat, legt das Verzeichnis noch an — auch nachdem
    /// der Reset es gelöscht hat, und dann scheitert dessen Nachbedingung an einem Ordner, den
    /// er eben erst geräumt hatte. Schreiben läuft ohne Unterbrechung auf diesem Actor; wer hier
    /// ankommt, hat jeden bereits laufenden Schreiber hinter sich, und jeder spätere scheitert
    /// an der geschlossenen Sperre. Der Aufrufer schließt die Sperre deshalb VOR diesem Aufruf.
    public func waitForInFlightWrite() {}

    private func forgetInMemoryState() {
        estimatedTotalBytes = nil
        refreshedOn.removeAll()
        didSweepTemporaryFiles = false
    }

    // MARK: - Auskunft

    /// Der tatsächlich belegte Platz, frisch gezählt.
    ///
    /// Bewusst nicht der Schätzer: Die Einstellungen zeigen dem Nutzer die Wahrheit, und eine
    /// Auflistung je Besuch der Einstellungen fällt nicht ins Gewicht.
    public func measuredTotalBytes() -> Int {
        guard let entries = contents() else {
            // Auflistung fehlgeschlagen ist nicht „leer". 0 wäre zu niedrig — die eine Richtung,
            // in der sich der Schätzer nicht heilt.
            return estimatedTotalBytes ?? 0
        }
        let gezaehlt = entries.reduce(0) { $0 + $1.size }
        estimatedTotalBytes = gezaehlt
        return gezaehlt
    }

    // MARK: - Innenleben

    private var directory: URL { root }

    /// **SHA-256 über die Adresse, hex-kodiert.** Swifts `hashValue` scheidet aus — er ist je
    /// Prozessstart anders gesalzen, und ein Schlüssel, der einen Neustart nicht übersteht, wäre
    /// für genau diesen Speicher wertlos. Ein Hex-String enthält strukturell weder Schrägstrich
    /// noch `..`; ein Ausbruch aus dem Verzeichnis ist damit ausgeschlossen, so wie beim
    /// Download-Bildspeicher die UUID diese Rolle trägt.
    static func fileName(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(_ name: String) -> URL { directory.appending(path: name) }

    /// `percentEncoded: false` — sonst verneint ein Leerzeichen im Pfad ein Verzeichnis, das es
    /// gibt (B-652, „Application Support").
    private func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Erst daneben schreiben, dann an seinen Platz rücken — ein Abbruch mitten im Schreiben
    /// hinterlässt damit höchstens eine temporäre Datei, nie ein halbes Bild unter dem Namen, den
    /// die Anzeige liest. Zwischen `exists` und `moveItem` liegt kein `await`; auf dem Aktor kann
    /// sich also nichts dazwischenschieben.
    ///
    /// Gibt zurück, was entstanden ist — nur bei `.written` darf der Stand wachsen.
    private func writeAtomically(_ data: Data, name: String) -> StoreOutcome {
        // Still: Ein Bild-Cache ist best-effort und meldet ohnehin nur `Bool`. Ein werfender
        // Poster-Cache wäre eine Vertragsänderung ohne Nutzen — hier zählt nur, dass der Reset
        // sein Verzeichnis nicht neu befüllt bekommt, während er es löscht (B-728).
        guard ActivityQuiesce.current.mayStart() else { return .notWritten }
        guard prepareDirectory() else { return .notWritten }
        let temporaryURL = directory.appending(path: "\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporaryURL, options: .atomic)
            let destination = fileURL(name)
            guard !exists(destination) else {
                try? fileManager.removeItem(at: temporaryURL)
                return .alreadyPresent
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)
            return .written
        } catch {
            try? fileManager.removeItem(at: temporaryURL)
            return .notWritten
        }
    }

    private func prepareDirectory() -> Bool {
        if exists(directory) {
            sweepTemporaryFilesOnce()
            return true
        }
        didSweepTemporaryFiles = true
        return (try? fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true
        )) != nil
    }

    /// Verwaiste `.tmp` einmal je Lauf entfernen. Stirbt der Prozess vor dem Rücken, bleiben sie
    /// sonst liegen: `contents()` übergeht sie, sie zählen nicht und werden nie verdrängt.
    private func sweepTemporaryFilesOnce() {
        guard !didSweepTemporaryFiles else { return }
        didSweepTemporaryFiles = true
        let urls = (try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        for url in urls where url.pathExtension == "tmp" {
            try? fileManager.removeItem(at: url)
        }
    }

    private struct Entry {
        let url: URL
        let size: Int
        let modified: Date
    }

    /// `nil` heißt: Auflistung fehlgeschlagen. `[]` heißt: wirklich leer — der Ordner fehlt oder
    /// enthält nichts. Die beiden Fälle dürfen nicht zusammenfallen, sonst landet 0 im Schätzer.
    private func contents() -> [Entry]? {
        if !exists(directory) { return [] }
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return nil }
        return urls.compactMap { url in
            guard url.pathExtension != "tmp",
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize
            else { return nil }
            return Entry(
                url: url,
                size: size,
                modified: values.contentModificationDate ?? .distantPast
            )
        }
    }

    /// Räumt auf „am längsten nicht angesehen zuerst", wenn der Bestand die Schwelle reißt.
    ///
    /// **Die Runde zählt frisch und ersetzt damit den Schätzer** — das ist die Selbstheilung gegen
    /// einen Stand, der nach einer Systemleerung zu hoch liegt. Sie ist gratis, weil die Runde das
    /// Verzeichnis für die Sortierung ohnehin auflisten muss.
    ///
    /// **Die eben abgelegte Datei ist von der Runde ausgenommen.** Ohne diese Ausnahme löschte eine
    /// Ablage, die größer als die Zielmarke ist, sich am Ende selbst — der Schreibvorgang wäre
    /// vollständig umsonst gewesen. Für Poster ist der Fall theoretisch (rund 100 KB gegen 200 MB),
    /// aber eine Regel, die im Randfall sinnlose Arbeit verlangt, ist die falsche Regel. Der Preis
    /// ist benannt: Ein einzelner Eintrag oberhalb der Zielmarke überlebt sie und die Obergrenze
    /// bleibt so lange gerissen, bis etwas anderes verdrängbar ist.
    private func evictIfNeeded(keeping schonend: String? = nil) {
        guard (estimatedTotalBytes ?? 0) > capacityBytes else { return }
        guard var entries = contents() else { return }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > capacityBytes else {
            estimatedTotalBytes = total
            return
        }
        entries.sort { $0.modified < $1.modified }
        entries.removeAll { $0.url.lastPathComponent == schonend }
        for entry in entries where total > targetBytes {
            guard (try? fileManager.removeItem(at: entry.url)) != nil else { continue }
            refreshedOn[entry.url.lastPathComponent] = nil
            total -= entry.size
        }
        estimatedTotalBytes = total
    }

    /// Frischt das „zuletzt angesehen"-Datum auf, aber höchstens einmal je Tag und Datei.
    ///
    /// **Die Grundlage ist das Datum der Datei selbst, nicht nur ein Merker im Speicher.** Ein
    /// reiner Prozess-Merker bräche bei jedem App-Start: Wer die App dreimal am Tag öffnet,
    /// schriebe dreimal. Beim ersten Treffer je Lauf wird deshalb einmal gelesen — und nur
    /// geschrieben, wenn das Datum von einem früheren Tag stammt.
    private func touchIfStale(_ name: String) {
        let today = calendar.startOfDay(for: now())
        if refreshedOn[name] == today { return }
        let url = fileURL(name)
        let stored = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        guard let stored, calendar.startOfDay(for: stored) < today else {
            remember(name, on: today)
            return
        }
        try? fileManager.setAttributes(
            [.modificationDate: now()],
            ofItemAtPath: url.path(percentEncoded: false)
        )
        remember(name, on: today)
    }

    private func remember(_ name: String, on day: Date) {
        if refreshedOn.count >= refreshedOnCapacity, refreshedOn[name] == nil {
            refreshedOn.removeAll(keepingCapacity: true)
        }
        refreshedOn[name] = day
    }
}
