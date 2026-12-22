import Foundation
import Testing
@testable import IPTVDesignSystem

/// Der Plattenspeicher für Poster (B-723).
///
/// **Was hier ehrlich nicht prüfbar ist:** dass iOS das Cache-Verzeichnis unter Speicherdruck
/// selbst leert. Prüfbar ist nur, dass ein von außen geleertes Verzeichnis den Speicher nicht
/// beschädigt — für ihn ist die Systemleerung derselbe Fall wie der allererste Start. Ebenso wenig
/// prüfbar sind echte 500 MB; die Grenzen sind deshalb injizierbar.
@Suite struct PosterDiskStoreTests {

    private func makeRoot() throws -> URL {
        let root = URL.temporaryDirectory.appending(path: "poster-disk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func url(_ suffix: String) -> URL {
        URL(string: "https://image.example/\(suffix).jpg")!
    }

    private func bytes(_ count: Int, fill: UInt8 = 7) -> Data {
        Data(repeating: fill, count: count)
    }

    // MARK: - Grenzen

    /// B-823 (Nutzerentscheid 2026-10-17): Detailseiten-Bilder liegen jetzt auch auf iPhone/iPad
    /// hier, die gemeinsame Grenze steigt deshalb auf 500 MB, geräumt wird bis 400 MB. Das Ziel
    /// muss unter der Schwelle bleiben, sonst räumte jede Runde nichts.
    @Test func productionLimitsAreFiveHundredAndFourHundredMegabytes() {
        #expect(PosterDiskStore.defaultCapacityBytes == 500 * 1024 * 1024)
        #expect(PosterDiskStore.defaultTargetBytes == 400 * 1024 * 1024)
        #expect(PosterDiskStore.defaultTargetBytes < PosterDiskStore.defaultCapacityBytes)
    }

    // MARK: - Ablegen und Lesen

    @Test func storedBytesComeBackUnchangedAndUnknownAddressesReturnNothing() async throws {
        let store = PosterDiskStore(root: try makeRoot())
        let payload = bytes(128)

        await store.store(payload, for: url("a"))

        #expect(await store.data(for: url("a")) == payload)
        #expect(await store.data(for: url("unbekannt")) == nil)
    }

    @Test func anEmptyPayloadIsNeverStored() async throws {
        // Null Bytes sind kein Bild. Sie abzulegen hieße, einen Treffer zu erzeugen, der beim
        // Dekodieren scheitert — also genau den Umweg, den der Speicher sparen soll.
        let store = PosterDiskStore(root: try makeRoot())

        await store.store(Data(), for: url("leer"))

        #expect(await store.data(for: url("leer")) == nil)
        #expect(await store.measuredTotalBytes() == 0)
    }

    // MARK: - Verdrängung

    @Test func evictionRemovesTheLeastRecentlySeenFirst() async throws {
        // Der Nutzerentscheid: Was zuletzt angesehen wurde, bleibt. Ohne diese Reihenfolge fiele
        // ein täglich gesehenes Poster heraus, nur weil es lange im Speicher liegt.
        let root = try makeRoot()
        // Schwelle 250, Ziel 200: Die dritte Ablage bringt 300 und reißt die Schwelle wirklich —
        // exakt auf der Schwelle wird bewusst NICHT geräumt, „überschreiten" heißt überschreiten.
        // Geräumt wird dann nur bis 200, also genau ein Eintrag: der am längsten nicht angesehene.
        let store = PosterDiskStore(root: root, capacityBytes: 250, targetBytes: 200)

        await store.store(bytes(100, fill: 1), for: url("alt"))
        await store.store(bytes(100, fill: 2), for: url("mittel"))
        try setModified(root, url("alt"), daysAgo: 10)
        try setModified(root, url("mittel"), daysAgo: 5)

        await store.store(bytes(100, fill: 3), for: url("neu"))

        #expect(await store.data(for: url("alt")) == nil)
        // Beide jüngeren überleben — das erst belegt die Reihenfolge. Ohne diese Zusicherung wäre
        // der Test auch mit „räumt alles weg" grün.
        #expect(await store.data(for: url("mittel")) != nil)
        #expect(await store.data(for: url("neu")) != nil)
    }

    @Test func exactlyAtTheCapacityNothingIsEvicted() async throws {
        // Die Grenze ist ein Überschreiten, kein Erreichen. Ohne diesen Test wäre die Richtung des
        // Vergleichs frei wählbar, und ein späteres `>=` fiele niemandem auf.
        let root = try makeRoot()
        let store = PosterDiskStore(root: root, capacityBytes: 200, targetBytes: 100)

        await store.store(bytes(100, fill: 1), for: url("eins"))
        try setModified(root, url("eins"), daysAgo: 10)
        await store.store(bytes(100, fill: 2), for: url("zwei"))

        #expect(await store.data(for: url("eins")) != nil)
        #expect(await store.measuredTotalBytes() == 200)
    }

    @Test func theRoundClearsDownToTheTargetInsteadOfTrimmingOnce() async throws {
        // Geräumt wird bis zur Zielmarke, nicht einmal gekürzt. **Und die Untergrenze gehört dazu:**
        // Ohne sie wäre eine Fassung, die bei jeder Runde einfach alles löscht, ebenfalls grün.
        let root = try makeRoot()
        let store = PosterDiskStore(root: root, capacityBytes: 300, targetBytes: 150)

        for index in 0..<4 {
            await store.store(bytes(100, fill: UInt8(index)), for: url("bild-\(index)"))
            try setModified(root, url("bild-\(index)"), daysAgo: 10 - index)
        }
        await store.store(bytes(100, fill: 9), for: url("ausloeser"))

        let belegt = await store.measuredTotalBytes()
        #expect(belegt <= 300)
        #expect(belegt >= 150)
        // Die jüngste Ablage überlebt in jedem Fall.
        #expect(await store.data(for: url("ausloeser")) != nil)
    }

    @Test func aSingleEntryLargerThanTheTargetSurvivesItsOwnRound() async throws {
        // **Der Randfall, den die Runde ausdrücklich schont.** Ohne die Ausnahme löschte eine
        // Ablage oberhalb der Zielmarke sich am Ende selbst, und der ganze Schreibvorgang wäre
        // umsonst gewesen. Der Preis ist benannt: Die Obergrenze bleibt so lange gerissen, bis
        // etwas anderes verdrängbar ist.
        let root = try makeRoot()
        let store = PosterDiskStore(root: root, capacityBytes: 300, targetBytes: 150)

        await store.store(bytes(100, fill: 1), for: url("alt-eins"))
        await store.store(bytes(100, fill: 2), for: url("alt-zwei"))
        try setModified(root, url("alt-eins"), daysAgo: 10)
        try setModified(root, url("alt-zwei"), daysAgo: 9)

        await store.store(bytes(400, fill: 3), for: url("gross"))

        #expect(await store.data(for: url("gross")) != nil)
        #expect(await store.data(for: url("alt-eins")) == nil)
        #expect(await store.data(for: url("alt-zwei")) == nil)
    }

    @Test func anExternallyEmptiedDirectoryCorrectsTheRunningTotal() async throws {
        // **Die Selbstheilung gegen die Systemleerung.** Der laufende Stand ist eine obere
        // Schätzung; nimmt iOS Dateien weg, liegt er zu hoch. Die nächste Aufräumrunde zählt frisch
        // und ersetzt ihn — sie darf danach nicht zu viel löschen.
        let root = try makeRoot()
        let store = PosterDiskStore(root: root, capacityBytes: 300, targetBytes: 200)

        await store.store(bytes(150, fill: 1), for: url("eins"))
        await store.store(bytes(140, fill: 2), for: url("zwei"))

        // Von außen entfernt, so wie iOS es täte.
        try FileManager.default.removeItem(at: fileURL(root, url("eins")))

        // Der Schätzer steht jetzt bei 290 und wird durch diese Ablage über die Schwelle getrieben;
        // die Runde zählt aber nur noch 140 + 100 und darf deshalb nichts wegwerfen.
        await store.store(bytes(100, fill: 3), for: url("drei"))

        #expect(await store.data(for: url("zwei")) != nil)
        #expect(await store.data(for: url("drei")) != nil)
        #expect(await store.measuredTotalBytes() == 240)
    }

    // MARK: - Datums-Auffrischung

    @Test func theAccessDateIsRefreshedAtMostOncePerDay() async throws {
        // Ohne dieses Zusammenfassen erzeugte jedes Scrollen einen Schreibvorgang je sichtbarer
        // Karte — für einen Speicher, der Arbeit sparen soll, wäre das die falsche Richtung.
        let root = try makeRoot()
        let heute = Date(timeIntervalSince1970: 1_800_000_000)
        let store = PosterDiskStore(
            root: root, calendar: .current, now: { heute }
        )

        await store.store(bytes(64), for: url("a"))
        try setModified(root, url("a"), daysAgo: 3)

        _ = await store.data(for: url("a"))
        let nachErstemTreffer = try modified(root, url("a"))
        _ = await store.data(for: url("a"))
        let nachZweitemTreffer = try modified(root, url("a"))

        #expect(nachErstemTreffer == nachZweitemTreffer)
        // Und er wurde überhaupt aufgefrischt — sonst prüfte der Test nur, dass nichts passiert.
        #expect(nachErstemTreffer > Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func aFreshEntryIsNotTouchedAgainOnTheSameDay() async throws {
        // Eine gerade abgelegte Datei trägt schon das heutige Datum. Sie erneut zu beschreiben wäre
        // reine Arbeit ohne Wirkung.
        let root = try makeRoot()
        let heute = Date(timeIntervalSince1970: 1_800_000_000)
        let store = PosterDiskStore(root: root, calendar: .current, now: { heute })

        await store.store(bytes(64), for: url("a"))
        let nachAblage = try modified(root, url("a"))
        _ = await store.data(for: url("a"))

        #expect(try modified(root, url("a")) == nachAblage)
    }

    @Test func aNewProcessDoesNotRewriteADateItAlreadyFindsFresh() async throws {
        // **Der eigentliche Grund, warum das Datei-Datum gelesen wird und nicht nur ein Merker im
        // Speicher steht.** Ein reiner Prozess-Merker bräche bei jedem App-Start: Wer die App
        // dreimal am Tag öffnet, schriebe dreimal. Dieser Test ist der einzige, der den Zweig
        // überhaupt betritt — ohne ihn ließe sich der Datei-Zugriff ersatzlos entfernen, und alles
        // bliebe grün.
        let root = try makeRoot()
        let heute = Date(timeIntervalSince1970: 1_800_000_000)
        let ersterLauf = PosterDiskStore(root: root, calendar: .current, now: { heute })
        await ersterLauf.store(bytes(64), for: url("a"))
        // Das Dateisystem stempelt mit der ECHTEN Uhr; für die gestellte Uhr des Tests sähe dieser
        // Stempel uralt aus. Er wird deshalb ausdrücklich auf denselben Tag gesetzt — aber auf eine
        // ANDERE Uhrzeit als die gestellte. Sonst schriebe ein überflüssiger Schreibvorgang exakt
        // denselben Wert, und der Test könnte ihn nicht von „gar nicht geschrieben" unterscheiden;
        // genau daran ist seine erste Fassung gescheitert.
        let sameDayEarlier = heute.addingTimeInterval(3_600)
        try setModified(root, url("a"), to: sameDayEarlier)
        let nachAblage = try modified(root, url("a"))

        // Neuer Prozess, dieselbe Wurzel, leere Merker-Tabelle.
        let zweiterLauf = PosterDiskStore(root: root, calendar: .current, now: { heute })
        _ = await zweiterLauf.data(for: url("a"))

        #expect(try modified(root, url("a")) == nachAblage)
        #expect(try modified(root, url("a")) == sameDayEarlier)
    }

    // MARK: - Nebenläufigkeit und Leeren

    @Test func twoConcurrentStoresOfTheSameAddressLeaveOneFile() async throws {
        // Der Preheater fasst gleiche Adressen zu einem Flug zusammen, aber alle Wartenden dieses
        // Flugs legen je einmal ab. Die Entscheidung „erste gewinnt" gehört deshalb an die
        // Schreibtür und nicht an die Aufrufstelle.
        let root = try makeRoot()
        let store = PosterDiskStore(root: root)
        let eine = bytes(80, fill: 1)
        let andere = bytes(80, fill: 2)

        async let a = store.store(eine, for: url("gleich"))
        async let b = store.store(andere, for: url("gleich"))
        _ = await (a, b)

        // **Genau eine Datei** — das ist die Zusage. Welche der beiden Aufgaben den Aktor zuerst
        // erreicht, ist ausdrücklich NICHT zugesichert; eine frühere Fassung dieses Tests verlangte
        // die zuerst aufgerufene und lief damit auf Glück.
        #expect(await store.measuredTotalBytes() == 80)
        let gewinner = await store.data(for: url("gleich"))
        #expect(gewinner == eine || gewinner == andere)

        // Und der Gewinner steht fest: Eine spätere Ablage derselben Adresse ersetzt ihn nicht.
        await store.store(bytes(80, fill: 3), for: url("gleich"))
        #expect(await store.data(for: url("gleich")) == gewinner)
        #expect(await store.measuredTotalBytes() == 80)
    }

    @Test func resetAfterExternalClearForgetsTheEstimateWhenFilesAreAlreadyGone() async throws {
        let root = try makeRoot()
        let store = PosterDiskStore(root: root)
        await store.store(bytes(200), for: url("a"))
        #expect(await store.measuredTotalBytes() == 200)

        try FileManager.default.removeItem(at: root)
        await store.resetAfterExternalClear()
        #expect(await store.measuredTotalBytes() == 0)
        #expect(await store.data(for: url("a")) == nil)
    }

    @Test func clearingFreesTheSpaceAndLeavesTheStoreUsable() async throws {
        let store = PosterDiskStore(root: try makeRoot())
        await store.store(bytes(200), for: url("a"))

        await store.clear()
        #expect(await store.measuredTotalBytes() == 0)
        #expect(await store.data(for: url("a")) == nil)

        // Nach dem Leeren muss wieder abgelegt werden können — sonst wäre der Knopf in den
        // Einstellungen eine Falle.
        await store.store(bytes(50), for: url("b"))
        #expect(await store.data(for: url("b")) != nil)
    }

    @Test func removingASingleEntryLeavesTheRestAlone() async throws {
        // Der Weg für Bytes, die sich beim Dekodieren als unbrauchbar herausstellen.
        let store = PosterDiskStore(root: try makeRoot())
        await store.store(bytes(64, fill: 1), for: url("kaputt"))
        await store.store(bytes(64, fill: 2), for: url("heil"))

        await store.remove(url("kaputt"))

        #expect(await store.data(for: url("kaputt")) == nil)
        #expect(await store.data(for: url("heil")) != nil)
    }

    @Test func aFailedDirectoryListingDoesNotResetTheRunningTotalToZero() async throws {
        // Dieselbe Richtung wie beim Leeren: Ein zu niedriger Stand heilt sich nicht, weil die
        // Aufräumrunde nur anspringt, wenn der Schätzer die Schwelle reißt. Eine fehlgeschlagene
        // Auflistung ist nicht „leer" — sonst schriebe die Messung 0 und die 500-MB-Zusage
        // gölte erst nach weiteren 500 MB.
        let root = try makeRoot()
        let store = PosterDiskStore(root: root, capacityBytes: 300, targetBytes: 200)
        await store.store(bytes(150, fill: 1), for: url("eins"))
        #expect(await store.measuredTotalBytes() == 150)

        try FileManager.default.removeItem(at: root)
        try Data("kein Verzeichnis".utf8).write(to: root)

        #expect(await store.measuredTotalBytes() == 150)
    }

    @Test func aRootWithASpaceInThePathStillStoresAndReads() async throws {
        // Derselbe Fußangel wie B-652: Ein Leerzeichen im Pfad darf den Speicher nicht taub
        // machen, nur weil die Pfad-API Prozentkodierung mitschickt.
        let root = URL.temporaryDirectory.appending(
            path: "poster disk \(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = PosterDiskStore(root: root)

        await store.store(bytes(64), for: url("a"))

        #expect(await store.data(for: url("a"))?.count == 64)
        #expect(await store.measuredTotalBytes() == 64)
    }

    @Test func theFileNameIsStableAcrossProcessesAndCannotEscapeTheDirectory() {
        // Swifts `hashValue` ist je Prozessstart anders gesalzen — ein Schlüssel daraus überlebte
        // keinen Neustart und wäre für genau diesen Speicher wertlos.
        let name = PosterDiskStore.fileName(for: url("a"))

        #expect(name == PosterDiskStore.fileName(for: url("a")))
        #expect(name != PosterDiskStore.fileName(for: url("b")))
        #expect(name.count == 64)
        #expect(name.allSatisfy { $0.isHexDigit })
    }

    // MARK: - Hilfen

    private func fileURL(_ root: URL, _ address: URL) -> URL {
        root.appending(path: PosterDiskStore.fileName(for: address))
    }

    private func setModified(_ root: URL, _ address: URL, to date: Date) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: fileURL(root, address).path(percentEncoded: false)
        )
    }

    private func setModified(_ root: URL, _ address: URL, daysAgo: Int) throws {
        let date = Date().addingTimeInterval(TimeInterval(-daysAgo) * 86_400)
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: fileURL(root, address).path(percentEncoded: false)
        )
    }

    private func modified(_ root: URL, _ address: URL) throws -> Date {
        try #require(
            fileURL(root, address).resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
        )
    }
}
