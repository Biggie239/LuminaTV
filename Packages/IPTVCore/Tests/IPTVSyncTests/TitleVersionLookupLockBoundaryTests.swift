import Testing
import Foundation
import Synchronization
import SwiftData
import IPTVModels
@testable import IPTVSync

/// B-908 §20.5: Die Sperrgrenze der Fassungsliste je Eingabe des Alphabets (§20.3). Die Liste ist
/// eine Zeilenliste in **einer** `LockedRead`-Klammer; das Eintrags-Urteil liegt beim Tor.
@MainActor
@Suite struct TitleVersionLookupLockBoundaryTests {
    private let source = UUID()
    private let generation = UUID()
    private let container: ModelContainer

    init() throws {
        container = try ModelContainerFactory.makeInMemoryContainer()
        let meta = CachedSourceMeta(sourceID: source, lastRefreshedAt: Date())
        for kind in ChannelKind.allCases { meta.setActiveChannelGeneration(generation, for: kind) }
        meta.setTitleKeyVersion(TitleIdentity.ruleVersion, for: .vod)
        container.mainContext.insert(meta)
    }

    private func row(
        _ id: String, group: String?, order: Int = 0, generation: UUID? = nil, kind: ChannelKind = .vod,
        key: String = "t:1"
    ) {
        container.mainContext.insert(CachedChannel(
            streamID: id, name: "Titel", groupTitle: group, kind: kind, sourceID: source,
            importOrder: order, generation: generation ?? self.generation, titleKey: key
        ))
    }

    private func groupRow(_ title: String, count: Int = 10, adult: Int = 0) {
        container.mainContext.insert(CachedChannelGroup(
            sourceID: source, kind: .vod, groupTitle: title, channelCount: count,
            generation: generation, adultChannelCount: adult
        ))
    }

    private func enforced(
        recognized: Bool = true, locked: Set<String> = [], exempt: Set<String> = []
    ) -> ContentLockSnapshot {
        func keys(_ titles: Set<String>) -> Set<HiddenGroupKey> {
            Set(titles.map { HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: $0) })
        }
        return .enforced(ContentLockList(
            locksRecognizedAdult: recognized, lockedGroups: keys(locked), exemptGroups: keys(exempt)
        )!)
    }

    private func versions(
        _ locks: ContentLockSnapshot, reader: ChannelFetch.GenerationReader? = nil
    ) throws -> [String] {
        try container.mainContext.save()
        return try TitleVersionLookup.versions(
            in: ModelContext(container),
            scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:1"),
            hiddenKeys: [], locks: locks, generationReader: reader
        ).map(\.streamID)
    }

    // MARK: - E1 Sperrstand

    @Test func e1FreigabeHebtNurDieErkennungAufNieEineAusdruecklicheSperre() throws {
        row("a", group: "XXX Movies")
        groupRow("XXX Movies")
        let adult = "XXX Movies"
        #expect(try versions(enforced()) == [], "erkannt und gesperrt")
        #expect(try versions(enforced(exempt: [adult])) == ["a"], "freigegeben")
        #expect(try versions(enforced(locked: [adult], exempt: [adult])) == [], "Sperre gewinnt")
        #expect(try versions(enforced(recognized: false)) == ["a"], "Erkennung ausgeschaltet")
    }

    // MARK: - E7 Gruppenzeilen

    @Test func e7PerNameErkannteKategorieFehlt() throws {
        row("a", group: "Erotik Nacht")
        groupRow("Erotik Nacht")
        #expect(try versions(enforced()) == [])
        #expect(try versions(.off) == ["a"])
    }

    @Test func e7PerKennzeichenMehrheitErkannteKategorieFehltKnappeMinderheitNicht() throws {
        row("a", group: "Spezial")
        groupRow("Spezial", count: 10, adult: 6)
        #expect(try versions(enforced()) == [], "6 von 10: Mehrheit")
        let context = container.mainContext
        let rows = try context.fetch(FetchDescriptor<CachedChannelGroup>())
        rows.forEach { $0.adultChannelCount = 5 }
        #expect(try versions(enforced()) == ["a"], "5 von 10: keine Mehrheit")
    }

    // MARK: - E3 Markerwechsel

    /// Der Marker wechselt zwischen Marker-Lesung und Zeilen: Das Ergebnis stammt nur aus der neuen
    /// Generation.
    @Test func e3MarkerwechselErgebnisNurAusDerNeuenGeneration() throws {
        let (old, new) = (UUID(), UUID())
        row("alt", group: "G", order: 1, generation: old)
        row("neu", group: "G", order: 2, generation: new)
        let calls = Mutex(0)
        let reader: ChannelFetch.GenerationReader = { _, _ in
            let call = calls.withLock { value -> Int in value += 1; return value }
            return call == 1 ? old : new   // erste Lesung alt, danach neu
        }
        #expect(try versions(.off, reader: reader) == ["neu"])
    }

    /// Wechselt der Marker bei jeder Lesung, wirft die Klammer nach drei Versuchen — nie ein Ergebnis.
    @Test func e3DauerhaftWechselnderMarkerWirftNieEinErgebnis() throws {
        row("a", group: "G")
        try container.mainContext.save()
        let reader: ChannelFetch.GenerationReader = { _, _ in UUID() }
        #expect(throws: ChannelCacheError.inconsistentRead) {
            _ = try TitleVersionLookup.versions(
                in: ModelContext(container),
                scope: TitleVersionLookup.Scope(sourceID: source, kind: .vod, titleKey: "t:1"),
                hiddenKeys: [], locks: .off, generationReader: reader
            )
        }
    }

    // MARK: - E6 Kandidatenzeilen

    /// Der Scan-Deckel endet die Suche, auch wenn jede Seite leergefiltert wird.
    @Test func e6ScanDeckelEndetDieSucheBeiGesperrtenSeiten() throws {
        for index in 0..<(TitleVersionLookup.scanCap + 50) { row("g\(index)", group: "Gesperrt", order: index) }
        row("frei", group: "Frei", order: 5000)
        #expect(try versions(enforced(locked: ["Gesperrt"])) == [], "die freie Zeile liegt hinter dem Deckel")
    }

    // MARK: - Artgrenze (D2) und Vertrag

    /// Dieselbe Adresse als Eintrag einer anderen Art in einer gesperrten Kategorie: Sperren gelten je
    /// Art (D2). Die Liste zeigt die Fassung, und auch das Tor (eigene Art) gibt sie frei.
    @Test func d2DieArtGrenzeBleibtListeUndTorFolgenDerEigenenArt() async throws {
        row("dup", group: "Frei", order: 1)
        row("dup", group: "Gesperrt", order: 1, kind: .live, key: "")
        let locks: ContentLockSnapshot = .enforced(ContentLockList(
            lockedGroups: [HiddenGroupKey(sourceID: source, kind: .live, groupTitle: "Gesperrt")]
        )!)
        #expect(try versions(locks) == ["dup"])
        let target = ContentLockTarget.channel(LockedChannelKey(sourceID: source, kind: .vod, streamID: "dup"))
        #expect(await ContentLockResolver.make(modelContainer: container).verdict(for: target, snapshot: locks) == .allowed)
    }
}
