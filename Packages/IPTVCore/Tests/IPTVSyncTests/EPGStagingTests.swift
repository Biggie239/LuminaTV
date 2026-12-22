import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-600 PR 2 — das atomare Umschwenken des Programmführers.
///
/// **Die zentrale Zusage, die vorher unmöglich war:** Ein Fehler mitten im EPG-Import darf den
/// bestehenden Programmführer nicht anfassen. Früher löschte der Import zu Beginn und schrieb danach
/// neu; jeder Abbruch dazwischen hinterließ einen leeren Stand. Jetzt wird neben dem Bestand
/// geschrieben und erst am Ende umgeschaltet.
@Suite struct EPGStagingTests {
    private static let tvgID = "das.de"

    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    /// Bestehender, vollständiger Programmführer — der Stand, den ein Fehlschlag erhalten muss.
    private func seedGuide(_ cache: ChannelCacheRepository, sourceID: UUID, title: String) async throws {
        try await cache.replaceProgrammes(sourceID: sourceID, [
            CachedProgrammeDTO(
                channelTvgID: Self.tvgID, title: title,
                start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999)
            )
        ])
    }

    /// Zählt ALLE Zeilen der Quelle — inklusive unsichtbarer. Bewusst über einen **frischen**
    /// Kontext: Ein vor der Operation erzeugter sieht die Änderungen des Repository-Aktors nicht und
    /// lieferte veraltete Zahlen.
    private func totalRowCount(in container: ModelContainer, sourceID: UUID) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    /// Alle Zeilen der Quelle als lesbare Kurzform — auch die unsichtbaren. Im Fehlerfall zeigt die
    /// Meldung damit sofort, WELCHE Zeile liegengeblieben ist und zu welcher Generation sie gehört;
    /// eine nackte Zahl hätte hier eine Fehlersuche gekostet.
    private func describeAllRows(in container: ModelContainer, sourceID: UUID) throws -> [String] {
        try ModelContext(container).fetch(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        ).map { "\($0.title)/\($0.generation?.uuidString.prefix(4).description ?? "ohne")" }
    }

    private func writeXMLTV(_ xml: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-staging-test-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: url)
        return url
    }

    private var validXMLTV: String {
        """
        <tv>
          <programme start="20260701120000 +0200" stop="20260701130000 +0200" channel="\(Self.tvgID)">
            <title>Frisch A</title>
          </programme>
          <programme start="20260701130000 +0200" stop="20260701140000 +0200" channel="\(Self.tvgID)">
            <title>Frisch B</title>
          </programme>
        </tv>
        """
    }

    // MARK: - Der Erfolgsfall

    @Test func successfulImportSwapsToTheNewGuideAndClearsTheOld() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")

        let file = try writeXMLTV(validXMLTV)
        defer { try? FileManager.default.removeItem(at: file) }
        let written = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)

        #expect(written == 2)
        let titles = try await cache.programmes(sourceID: sourceID).map(\.title).sorted()
        #expect(titles == ["Frisch A", "Frisch B"], "der alte Stand ist ersetzt, nicht ergänzt")
    }

    // MARK: - Die eigentliche Zusage: Fehler lassen den Bestand unberührt

    /// Der Kernfall. Vorher unmöglich zu erfüllen: Der Import löschte zuerst, ein Parse-Fehler
    /// hinterließ also nichts.
    @Test func parseFailureLeavesTheExistingGuideCompletelyIntact() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")

        // Wohlgeformter Anfang, dann Müll — der Parser scheitert MITTEN im Lauf, also nachdem
        // bereits Staging-Zeilen geschrieben wurden.
        let broken = """
        <tv>
          <programme start="20260701120000 +0200" channel="\(Self.tvgID)"><title>Frisch</title></programme>
          <programme start="20260701130000 +0200" channel="\(Self.tvgID)"><title>Kaputt
        """
        let file = try writeXMLTV(broken)
        defer { try? FileManager.default.removeItem(at: file) }

        await #expect(throws: (any Error).self) {
            _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)
        }

        let remaining = try await cache.programmes(sourceID: sourceID)
        #expect(remaining.count == 1)
        #expect(remaining.first?.title == "Alt", "der bestehende Programmführer bleibt vollständig")
    }

    /// Sehr kleine Batch-Größe: Der Lauf speichert mehrfach zwischen, bevor er scheitert. Damit ist
    /// belegt, dass auch **schon persistierte** Staging-Zeilen den sichtbaren Bestand nicht
    /// verdrängen — der Rollback allein würde das nicht leisten.
    @Test func alreadyPersistedStagingRowsDoNotBecomeVisibleOnFailure() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")

        var xml = "<tv>\n"
        for index in 0..<12 {
            xml += """
            <programme start="2026070112\(String(format: "%02d", index))00 +0200" channel="\(Self.tvgID)">\
            <title>Staging \(index)</title></programme>\n
            """
        }
        xml += "<programme start=\"20260701130000 +0200\" channel=\"\(Self.tvgID)\"><title>Kaputt\n"
        let file = try writeXMLTV(xml)
        defer { try? FileManager.default.removeItem(at: file) }

        await #expect(throws: (any Error).self) {
            _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file, batchSize: 2)
        }

        let remaining = try await cache.programmes(sourceID: sourceID)
        #expect(remaining.count == 1)
        #expect(remaining.first?.title == "Alt")
    }

    /// **Der schwerste Fehler dieses PR, als Regressionsschutz**: Ein
    /// gescheiterter Umschwenk darf durch einen **späteren, völlig unbeteiligten** Schreibvorgang
    /// nicht nachträglich doch noch wirksam werden. Produktiv ist dieser spätere Schreibvorgang der
    /// Aktualisierungs-Zeitstempel, den der Import-Controller unmittelbar danach setzt.
    ///
    /// **Grenzen dieses Tests, beide gemessen und ehrlich benannt** — er beweist WENIGER, als sein
    /// Name vermuten lässt:
    ///
    /// ① Er lässt das **Schreiben** scheitern, nicht das Speichern des Markers selbst. Beide
    /// Speichervorgänge liegen benachbart in einem synchronen Aufruf und sind von außen nicht zu
    /// unterbrechen; einen Fehler-Einschleuse-Schalter dafür in den Kernpfad zu bauen wäre teurer
    /// als der Gewinn.
    ///
    /// ② Nachgeprüft durch Abschalten: Dieser Test bleibt **auch ohne `rollback()` grün**. In diesem
    /// Szenario ist der Marker nie angefasst worden, die verworfenen Zeilen sind unsichtbar — der
    /// Rollback ist hier also nicht der tragende Teil. Er ist damit ein Regressionsschutz für das
    /// **Ergebnis** („ein abgelehnter Umschwenk gilt auch nach einem späteren Schreibvorgang nicht"),
    /// kein Beweis für die Notwendigkeit des Rollbacks.
    ///
    /// **Was die Aussage tatsächlich trägt:** `SwiftDataBulkDeleteSemanticsTests` misst direkt, dass
    /// `rollback()` unbestätigte Änderungen — Feldänderung wie Insert — auch gegen ein **späteres**
    /// `save()` verwirft. Und dass der Fehlerpfad überhaupt greift, sichern die beiden
    /// Fehlerfall-Tests oben. Der eigentliche Fix gegen den gemeldeten Fehler ist strukturell: Es
    /// gibt diesen Fehlerpfad nur noch **einmal** für beide Schreibwege.
    @Test func aFailedSwapIsNotResurrectedByALaterUnrelatedSave() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")
        let markerVorher = try ProgrammeFetch.activeGeneration(
            sourceID: sourceID, in: ModelContext(container)
        )
        #expect(markerVorher != nil, "die Saat hat umgeschwenkt — sonst prüft der Test nichts")

        let broken = """
        <tv>
          <programme start="20260701120000 +0200" channel="\(Self.tvgID)"><title>Frisch</title></programme>
          <programme start="20260701130000 +0200" channel="\(Self.tvgID)"><title>Kaputt
        """
        let file = try writeXMLTV(broken)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: (any Error).self) {
            _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)
        }

        // Der entscheidende Schritt: der Zeitstempel-Schreiber läuft danach.
        try await cache.markRefreshed(sourceID: sourceID)

        let markerNachher = try ProgrammeFetch.activeGeneration(
            sourceID: sourceID, in: ModelContext(container)
        )
        #expect(markerNachher == markerVorher, "der abgelehnte Umschwenk darf nicht doch gelten")
        let remaining = try await cache.programmes(sourceID: sourceID)
        #expect(remaining.map(\.title) == ["Alt"], "der bestehende Programmführer bleibt sichtbar")
    }

    /// **Ein Umschwenk allein ist kein abgeschlossener Refresh**: Er legt
    /// die Meta-Zeile an, weil dort der Marker wohnt — aber ohne echten Zeitstempel. Ungefiltert
    /// zeigte die Quellenliste dafür „vor 2.025 Jahren".
    @Test func aSwapAloneDoesNotFakeARefreshTimestamp() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)

        try await cache.replaceProgrammes(sourceID: sourceID, [])

        #expect(
            try await cache.lastRefreshed(sourceID: sourceID) == nil,
            "ohne abgeschlossenen Refresh gibt es keinen Zeitstempel — auch keinen Platzhalter"
        )
    }

    // MARK: - Zustand nach einem App-Abbruch

    /// Äquivalent zum Beenden der App mitten im Import: Staging-Zeilen liegen im Store, es wurde
    /// aber nie umgeschwenkt. Der echte Abbruch ist nicht testbar — dieser Zustand ist es.
    @Test func stagingRowsWithoutASwapAreInvisibleAndClearedByTheNextImport() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")

        // Zustand nach dem Abbruch von Hand herstellen.
        let context = ModelContext(container)
        let abandoned = UUID()
        for index in 0..<3 {
            context.insert(CachedProgramme(
                channelTvgID: Self.tvgID, title: "Waise \(index)",
                start: Date(timeIntervalSince1970: 5_000), stop: Date(timeIntervalSince1970: 9_999_999_999),
                sourceID: sourceID, generation: abandoned
            ))
        }
        try context.save()

        // Unsichtbar über die Snapshot-API …
        let visible = try await cache.programmes(sourceID: sourceID)
        #expect(visible.count == 1)
        #expect(visible.first?.title == "Alt")

        // … und über den Now/Next-Lesepfad der Senderliste.
        let store = ProgrammeStore.make(modelContainer: container)
        let nowNext = try await store.nowNext(
            tvgID: Self.tvgID, sourceID: sourceID, at: Date(timeIntervalSince1970: 6_000)
        )
        #expect(nowNext.now?.title == "Alt")

        // Der nächste Import räumt sie mit.
        let file = try writeXMLTV(validXMLTV)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)

        let remainingRows = try describeAllRows(in: container, sourceID: sourceID)
        #expect(remainingRows.count == 2, "übrig: \(remainingRows)")
    }

    /// Reste eines **fehlgeschlagenen Nachlaufs** (Phase 3) — also
    /// generationslose Zeilen bei gesetztem Marker — bleiben unsichtbar und werden beim nächsten
    /// Import geräumt.
    @Test func leftoversFromAFailedReclaimAreInvisibleAndCleared() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let file = try writeXMLTV(validXMLTV)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)

        // Zustand nachbauen, den ein gescheiterter Nachlauf hinterlassen hätte.
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: Self.tvgID, title: "Rest ohne Generation",
            start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999),
            sourceID: sourceID
        ))
        try context.save()

        let visible = try await cache.programmes(sourceID: sourceID).map(\.title).sorted()
        #expect(visible == ["Frisch A", "Frisch B"], "der Rest ist unsichtbar")

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)
        let remainingRows = try describeAllRows(in: container, sourceID: sourceID)
        #expect(remainingRows.count == 2, "übrig: \(remainingRows)")
    }

    // MARK: - Der langlebige Lesekontext

    /// `ProgrammeStore` wird von `NowNextViewStore` **über Importe hinweg**
    /// gehalten. Liest er den Generations-Marker über seinen eigenen, langlebigen Kontext, kann er
    /// einen bereits registrierten `CachedSourceMeta`-Datensatz mit dem ALTEN Wert zurückbekommen —
    /// und filtert dann dauerhaft auf eine Generation, die der Import längst geräumt hat. Folge:
    /// leerer Programmführer, bis die App den Store neu erzeugt.
    ///
    /// **Der erste Schritt ist der entscheidende:** Ohne das einmalige Lesen VOR dem Import ist der
    /// Datensatz nicht registriert, und der Test würde nichts prüfen. Bewusst ohne Zeitbezug — die
    /// Aktor-Hops serialisieren von allein.
    @Test func longLivedStoreSeesTheNewGenerationAfterAnImport() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let readAt = Date(timeIntervalSince1970: 1_777_000_000)

        // Erster Umschwenk, damit ein Marker existiert.
        let first = try writeXMLTV("""
        <tv><programme start="20260101120000 +0000" stop="20460101120000 +0000" channel="\(Self.tvgID)">
        <title>Erste Generation</title></programme></tv>
        """)
        defer { try? FileManager.default.removeItem(at: first) }
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: first)

        // ① Langlebiger Store liest EINMAL — damit ist der Meta-Datensatz in seinem Kontext registriert.
        let store = ProgrammeStore.make(modelContainer: container)
        let before = try await store.nowNext(tvgID: Self.tvgID, sourceID: sourceID, at: readAt)
        #expect(before.now?.title == "Erste Generation")

        // ② Import über eine SEPARATE Repository-Instanz — schwenkt auf eine neue Generation um und
        // räumt die erste weg.
        let writer = ChannelCacheRepository.make(modelContainer: container)
        let second = try writeXMLTV("""
        <tv><programme start="20260101120000 +0000" stop="20460101120000 +0000" channel="\(Self.tvgID)">
        <title>Zweite Generation</title></programme></tv>
        """)
        defer { try? FileManager.default.removeItem(at: second) }
        _ = try await writer.replaceProgrammes(sourceID: sourceID, streamingFrom: second)

        // ③ DERSELBE langlebige Store muss den neuen Stand sehen.
        let after = try await store.nowNext(tvgID: Self.tvgID, sourceID: sourceID, at: readAt)
        #expect(after.now?.title == "Zweite Generation",
                "der langlebige Store filtert noch auf die alte, geräumte Generation")
    }

    // MARK: - Bestandsverhalten, das nicht brechen darf

    /// Zeilen aus der Zeit vor dem Feld (keine Generation, kein Umschwenk) bleiben sichtbar —
    /// sonst hätte das Update den Programmführer aller Bestandsnutzer geleert.
    @Test func legacyRowsWithoutAGenerationStayVisible() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: Self.tvgID, title: "Altbestand",
            start: Date(timeIntervalSince1970: 1_000), stop: Date(timeIntervalSince1970: 9_999_999_999),
            sourceID: sourceID
        ))
        try context.save()

        let visible = try await cache.programmes(sourceID: sourceID)
        #expect(visible.count == 1)
        #expect(visible.first?.title == "Altbestand")
    }

    /// Das Löschen einer Quelle muss ALLE Generationen mitnehmen — sonst bliebe unsichtbarer Müll
    /// dauerhaft liegen.
    @Test func removingASourceClearsEveryGeneration() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let file = try writeXMLTV(validXMLTV)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)

        let context = ModelContext(container)
        context.insert(CachedProgramme(
            channelTvgID: Self.tvgID, title: "Waise", start: Date(), stop: Date(),
            sourceID: sourceID, generation: UUID()
        ))
        try context.save()

        try await cache.removeAll(sourceID: sourceID)

        #expect(try totalRowCount(in: container, sourceID: sourceID) == 0)
    }

    /// Der Räum-Weg (`[]`, wenn die Playlist keine Adresse mehr nennt) muss auch NACH einem
    /// Umschwenk greifen — er setzt den Marker zurück, sonst bliebe der alte Stand sichtbar.
    @Test func clearingAfterASwapEmptiesTheGuide() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let file = try writeXMLTV(validXMLTV)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)
        #expect(try await cache.programmes(sourceID: sourceID).count == 2)

        try await cache.replaceProgrammes(sourceID: sourceID, [])

        #expect(try await cache.programmes(sourceID: sourceID).isEmpty)
    }

    /// Zwei Quellen dürfen sich nicht ins Gehege kommen: Der Umschwenk der einen darf den
    /// Programmführer der anderen nicht anfassen.
    @Test func swappingOneSourceLeavesTheOtherUntouched() async throws {
        let (cache, container) = try makeCache()
        let first = UUID()
        let second = UUID()
        try seedSource(sourceID: first, in: container)
        try seedSource(sourceID: second, in: container)
        try await seedGuide(cache, sourceID: second, title: "Zweite Quelle")

        let file = try writeXMLTV(validXMLTV)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await cache.replaceProgrammes(sourceID: first, streamingFrom: file)

        #expect(try await cache.programmes(sourceID: first).count == 2)
        let other = try await cache.programmes(sourceID: second)
        #expect(other.count == 1)
        #expect(other.first?.title == "Zweite Quelle")
    }
}

extension EPGStagingTests {
    @Test func importVerwirftNurBereitsAbgelaufeneSendungen() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cutoff = try #require(
            ISO8601DateFormatter().date(from: "2026-07-01T11:00:00Z")
        )
        let xml = """
        <tv>
          <programme start="20260701100000 +0200" stop="20260701105959 +0200" channel="\(Self.tvgID)">
            <title>Abgelaufen</title>
          </programme>
          <programme start="20260701110000 +0200" stop="20260701130000 +0200" channel="\(Self.tvgID)">
            <title>Endet an Grenze</title>
          </programme>
          <programme start="20260701123000 +0200" stop="20260701133000 +0200" channel="\(Self.tvgID)">
            <title>Läuft</title>
          </programme>
          <programme start="20260701140000 +0200" stop="20260701150000 +0200" channel="\(Self.tvgID)">
            <title>Zukunft</title>
          </programme>
        </tv>
        """
        let file = try writeXMLTV(xml)
        defer { try? FileManager.default.removeItem(at: file) }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFrom: file, retainingFrom: cutoff
        )

        #expect(written == 2)
        let titles = try await cache.programmes(sourceID: sourceID).map(\.title).sorted()
        #expect(titles == ["Läuft", "Zukunft"])
    }

    @Test func retainingKeepsMissingUnparseableAndContradictoryStops() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let cutoff = try #require(
            ISO8601DateFormatter().date(from: "2026-07-01T11:00:00Z")
        )
        let xml = """
        <tv>
          <programme start="20260701090000" channel="\(Self.tvgID)">
            <title>Ende fehlt</title>
          </programme>
          <programme start="20260701091500" stop="kein-datum" channel="\(Self.tvgID)">
            <title>Ende unlesbar</title>
          </programme>
          <programme start="20260701100000" stop="20260701090000" channel="\(Self.tvgID)">
            <title>Ende widerspricht Start</title>
          </programme>
          <programme start="20260701103000" stop="20260701140000" channel="\(Self.tvgID)">
            <title>Läuft</title>
          </programme>
        </tv>
        """
        let file = try writeXMLTV(xml)
        defer { try? FileManager.default.removeItem(at: file) }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFrom: file, retainingFrom: cutoff
        )

        #expect(written == 4)
        let titles = try await cache.programmes(sourceID: sourceID).map(\.title).sorted()
        #expect(titles == ["Ende fehlt", "Ende unlesbar", "Ende widerspricht Start", "Läuft"])
    }

    @Test func lowLevelDefaultKeepsExpiredProgrammes() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let file = try writeXMLTV("""
        <tv>
          <programme start="20260701090000" stop="20260701100000" channel="\(Self.tvgID)">
            <title>Alt bleibt im Default</title>
          </programme>
        </tv>
        """)
        defer { try? FileManager.default.removeItem(at: file) }

        let written = try await cache.replaceProgrammes(sourceID: sourceID, streamingFrom: file)

        #expect(written == 1)
        #expect(try await cache.programmes(sourceID: sourceID).map(\.title) == ["Alt bleibt im Default"])
    }

    @Test func anExclusivelyExpiredGenerationReplacesTheOldGuideWithAnEmptyStand() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alter Stand")
        let cutoff = try #require(
            ISO8601DateFormatter().date(from: "2026-07-01T11:00:00Z")
        )
        let file = try writeXMLTV("""
        <tv>
          <programme start="20260701090000" stop="20260701100000" channel="\(Self.tvgID)">
            <title>Nur alt</title>
          </programme>
        </tv>
        """)
        defer { try? FileManager.default.removeItem(at: file) }

        let written = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFrom: file, retainingFrom: cutoff
        )

        #expect(written == 0)
        #expect(try await cache.programmes(sourceID: sourceID).isEmpty)
        #expect(try totalRowCount(in: container, sourceID: sourceID) == 0)
    }

    @Test func parseFailureAfterDiscardedRowsLeavesTheExistingGuideIntact() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")
        let cutoff = try #require(
            ISO8601DateFormatter().date(from: "2026-07-01T11:00:00Z")
        )
        let file = try writeXMLTV("""
        <tv>
          <programme start="20260701090000" stop="20260701100000" channel="\(Self.tvgID)">
            <title>Wird vor dem Schreiben verworfen</title>
          </programme>
          <programme start="20260701120000" stop="20260701130000" channel="\(Self.tvgID)">
            <title>Kaputt
        """)
        defer { try? FileManager.default.removeItem(at: file) }

        await #expect(throws: (any Error).self) {
            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFrom: file, retainingFrom: cutoff
            )
        }

        #expect(try await cache.programmes(sourceID: sourceID).map(\.title) == ["Alt"])
        #expect(try totalRowCount(in: container, sourceID: sourceID) == 1)
    }

    @Test func cancellationAfterDiscardedRowsLeavesTheExistingGuideIntact() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        try await seedGuide(cache, sourceID: sourceID, title: "Alt")
        let cutoff = try #require(
            ISO8601DateFormatter().date(from: "2026-07-01T11:00:00Z")
        )
        let file = try writeXMLTV("""
        <tv>
          <programme start="20260701090000" stop="20260701100000" channel="\(Self.tvgID)">
            <title>Wird verworfen</title>
          </programme>
          <programme start="20260701120000" stop="20260701140000" channel="\(Self.tvgID)">
            <title>Wird abgebrochen</title>
          </programme>
        </tv>
        """)
        defer { try? FileManager.default.removeItem(at: file) }

        final class TaskBox: @unchecked Sendable { var task: Task<Void, Error>? }
        let box = TaskBox()
        box.task = Task {
            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFrom: file, batchSize: 1,
                onBatch: { _ in box.task?.cancel() }, retainingFrom: cutoff
            )
        }

        await #expect(throws: CancellationError.self) { try await box.task?.value }
        #expect(try await cache.programmes(sourceID: sourceID).map(\.title) == ["Alt"])
        #expect(try totalRowCount(in: container, sourceID: sourceID) == 1)
    }
}
