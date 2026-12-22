import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Wem ein Anzeigename gehört, wenn eine Quelle mehrere Programmführer-Dateien mitbringt**
/// (B-707).
///
/// Aus `EPGMultiFeedStagingTests` herausgezogen, als diese Suite die Längengrenze riss. Die Regel
/// ist eine eigene Sache und verdient einen eigenen Ort: **Erst besitzen, dann urteilen.** Ein
/// Anzeigename darf nur auf eine Kennung zeigen, wenn er aus genau dem Feed stammt, der sie mit
/// Sendungen belegt hat — und wenn über alle Feeds hinweg genau EINE besessene Kennung ihn führt.
///
/// Diese Suite ist schrittweise gewachsen. Jeder Schritt traf denselben Kern von einer neuen
/// Seite: Ein Name, der auf fremde Sendungen zeigt, ist schlimmer als gar keine Zuordnung
/// (Nutzerentscheid 2026-08-11).
@Suite struct EPGChannelNameOwnershipTests {
    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    private func writeXMLTV(_ xml: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-namen-test-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: url)
        return url
    }

    /// **Der Name folgt dem Besitz, nicht der Erwähnung**.
    ///
    /// Zwei Feeds nennen dieselbe Kennung, geben ihr aber verschiedene Anzeigenamen. Beim
    /// Kennungs-Dedup gewinnt der erste Feed — die Sendungen des zweiten fliegen. Würde sein Name
    /// trotzdem in die Zuordnung wandern, zeigte er auf die Kennung, unter der die Sendungen des
    /// ERSTEN Feeds liegen: Ein Sender namens „Doku Plus" bekäme das Programm von „Sport One".
    /// Genau der Weg, den B-707 schliessen soll.
    @Test func aLosingFeedsChannelNameNeverGainsAMapping() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV("""
            <tv><channel id="geteilt"><display-name>Sport One</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="geteilt"><title>Sport Heute</title></programme></tv>
            """)
        let second = try writeXMLTV("""
            <tv><channel id="geteilt"><display-name>Doku Plus</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="geteilt"><title>Doku Heute</title></programme></tv>
            """)
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        // Der Name des ersten Feeds trifft — seine Sendungen sind ja die verbliebenen.
        let gewinner = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(gewinner.now?.title == "Sport Heute")
        // Der Name des zweiten Feeds bekommt NICHTS — weder sein eigenes noch ein fremdes Programm.
        let verlierer = try await store.nowNext(
            tvgID: "", channelNames: ["Doku Plus"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(verlierer.now == nil)
        #expect(verlierer.next == nil)
    }

    /// **Die Gegenprobe zur Regel:** Nennt der erste Feed eine Kennung, liefert aber keine einzige
    /// Sendung dafür, hat er sie nicht belegt. Dann darf der zweite Feed sie benennen — seine
    /// Sendungen sind die einzigen, die es für diese Kennung gibt.
    @Test func aMerelyMentionedChannelDoesNotBlockTheNextFeedsName() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV("""
            <tv><channel id="geteilt"><display-name>Sport One</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="andere"><title>Etwas Anderes</title></programme></tv>
            """)
        let second = try writeXMLTV("""
            <tv><channel id="geteilt"><display-name>Doku Plus</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="geteilt"><title>Doku Heute</title></programme></tv>
            """)
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        let besitzer = try await store.nowNext(
            tvgID: "", channelNames: ["Doku Plus"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(besitzer.now?.title == "Doku Heute")
        // **Und die andere Hälfte derselben Regel**: Der Name des Feeds, der
        // die Kennung nur ERWÄHNT hat, darf nicht auf sie zeigen — sonst bekäme ein Sender namens
        // „Sport One" das Programm von „Doku Plus" zu sehen. Genau diese Zusage fehlte, weil eine
        // Kennung im Moment ihrer Definition noch niemandem gehört.
        let nurErwaehnt = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(nurErwaehnt.now == nil)
        #expect(nurErwaehnt.next == nil)
    }

    /// **Ein einzelner Feed verliert seine Namen nicht.** Der Besitz-Übertrag hängt an der Liste
    /// der Kennungen, die dieser Feed belegt hat — und die wurde zunächst nur gefüllt, solange
    /// noch weitere Feeds folgten. Beim letzten (und damit auch beim einzigen) Feed stünde sie
    /// leer, und alle seine Namen fielen still heraus.
    @Test func aSingleFeedKeepsItsChannelNames() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let einziger = try writeXMLTV("""
            <tv><channel id="allein"><display-name>Sport One</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="allein"><title>Sport Heute</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: einziger) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [einziger])

        let store = ProgrammeStore(modelContainer: container)
        let ergebnis = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"], sourceID: sourceID,
            at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ergebnis.now?.title == "Sport Heute")
    }

    /// Senderdefinition, Besitzprüfung und Sendungszeile müssen dieselbe kanonische Kennung
    /// verwenden. Sonst verlöre der Namens-Rückfall seine Zuordnung, sobald ein XMLTV-Feed die
    /// Kennung mit Großbuchstaben oder bedeutungslosem Rand-Leerraum schreibt.
    @Test func aNonCanonicalFeedIDKeepsItsNameMapping() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let feed = try writeXMLTV("""
            <tv><channel id="  BBC.ONE  "><display-name>BBC One</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="BBC.ONE"><title>BBC Nachrichten</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        let store = ProgrammeStore(modelContainer: container)
        let ergebnis = try await store.nowNext(
            tvgID: "", channelNames: ["BBC One"], sourceID: sourceID,
            at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ergebnis.now?.title == "BBC Nachrichten")
    }

    /// **Zwei behaltene Sender mit demselben Namen — keiner bekommt ihn**.
    ///
    /// Feed 1 besitzt `x` und nennt ihn „Foo". Feed 2 nennt `x` ebenfalls „Foo" (verliert dafür,
    /// die Kennung ist belegt) UND `y` ebenfalls „Foo", wofür er Sendungen liefert und `y` damit
    /// besitzt. Danach tragen ZWEI behaltene Kennungen den Namen „Foo" — er ist mehrdeutig
    /// geworden, und die alte Zuordnung darf nicht überleben.
    @Test func aNameOwnedByTwoFeedsBecomesAmbiguous() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV("""
            <tv><channel id="x"><display-name>Foo</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="x"><title>Erstes Programm</title></programme></tv>
            """)
        let second = try writeXMLTV("""
            <tv><channel id="x"><display-name>Foo</display-name></channel>
            <channel id="y"><display-name>Foo</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="x"><title>Verworfen</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="y"><title>Zweites Programm</title></programme></tv>
            """)
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        let store = ProgrammeStore(modelContainer: container)
        let ergebnis = try await store.nowNext(
            tvgID: "", channelNames: ["Foo"], sourceID: sourceID,
            at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ergebnis.now == nil)
        #expect(ergebnis.next == nil)
        // Die Sendungen selbst sind unberührt — nur die NAMENS-Zuordnung fällt weg. Über die
        // Kennung findet jeder der beiden Sender sein Programm weiterhin.
        let ueberKennung = try await store.nowNext(
            tvgID: "y", sourceID: sourceID, at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ueberKennung.now?.title == "Zweites Programm")
    }

    /// **Ein einzelner Feed mit zwei gleichnamigen Sendern** — dieselbe Regel innerhalb einer
    /// Datei. Ohne Kennung ist dann nicht entscheidbar, welcher gemeint ist.
    @Test func oneFeedNamingTwoChannelsAlikeYieldsNoMapping() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let einziger = try writeXMLTV("""
            <tv><channel id="x"><display-name>Foo</display-name></channel>
            <channel id="y"><display-name>Foo</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="x"><title>Erstes</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="y"><title>Zweites</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: einziger) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [einziger])

        let store = ProgrammeStore(modelContainer: container)
        let ergebnis = try await store.nowNext(
            tvgID: "", channelNames: ["Foo"], sourceID: sourceID,
            at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ergebnis.now == nil)
    }

    /// **Der Gegenfall zu beidem:** Zwei Feeds, zwei verschiedene Namen, jeder besitzt seine
    /// Kennung — dann trägt jeder Name seine Zuordnung. Ohne diesen Test bewiese die Suite nur,
    /// dass die Regel Dinge ablehnt.
    @Test func twoFeedsWithDistinctNamesBothKeepTheirMapping() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV("""
            <tv><channel id="x"><display-name>Sport One</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="x"><title>Sport Heute</title></programme></tv>
            """)
        let second = try writeXMLTV("""
            <tv><channel id="y"><display-name>Doku Plus</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="y"><title>Doku Heute</title></programme></tv>
            """)
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        let einer = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"], sourceID: sourceID, at: zeitpunkt
        )
        let anderer = try await store.nowNext(
            tvgID: "", channelNames: ["Doku Plus"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(einer.now?.title == "Sport Heute")
        #expect(anderer.now?.title == "Doku Heute")
    }

    /// **Eine Mehrdeutigkeit INNERHALB eines Feeds muss eine ältere Zuordnung stürzen.**
    ///
    /// Feed 1 besitzt `x` und nennt ihn „Foo". Feed 2 besitzt `y` UND `z` und nennt beide „Foo".
    /// Danach tragen drei behaltene Kennungen denselben Namen; die Zuordnung aus Feed 1 darf nicht
    /// überleben.
    ///
    /// **Dieser Test existiert wegen einer Gegenprobe, die nichts fand.** Die beiden Fälle darüber
    /// prüften den Streich-Zweig nur scheinbar: Beim einen besitzt der Feed nur eine der beiden
    /// Kennungen (dann greift der Widerspruch über Feeds hinweg), beim anderen gab es gar keine
    /// frühere Zuordnung, die hätte fallen können — „gestrichen" und „nie eingetragen" sehen von
    /// aussen gleich aus. Erst mit einer Vorgänger-Zuordnung wird der Unterschied sichtbar.
    @Test func ownAmbiguityAlsoInvalidatesAnEarlierMapping() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let first = try writeXMLTV("""
            <tv><channel id="x"><display-name>Foo</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="x"><title>Erstes Programm</title></programme></tv>
            """)
        let second = try writeXMLTV("""
            <tv><channel id="y"><display-name>Foo</display-name></channel>
            <channel id="z"><display-name>Foo</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="y"><title>Zweites Programm</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="z"><title>Drittes Programm</title></programme></tv>
            """)
        defer { [first, second].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [first, second]
        )

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        let ueberNamen = try await store.nowNext(
            tvgID: "", channelNames: ["Foo"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(ueberNamen.now == nil)
        // Die Sendungen aller drei Kennungen sind unberührt — nur der Name führt nicht mehr hin.
        let ueberKennung = try await store.nowNext(tvgID: "x", sourceID: sourceID, at: zeitpunkt)
        #expect(ueberKennung.now?.title == "Erstes Programm")
    }

    /// **Ein Platzhaltername an vielen Sendern bleibt mehrdeutig — und kostet nur zwei Einträge**.
    ///
    /// Grosse Programmführer geben oft dutzenden Kanälen denselben Füllnamen. Ab der zweiten
    /// verschiedenen Kennung steht das Urteil endgültig fest; jede weitere änderte nichts mehr am
    /// Ergebnis, füllte aber den Speicher. Der Test prüft das beobachtbare Ende davon: Auch bei
    /// vier gleichnamigen Sendern gibt es keine Zuordnung — die Kürzung ändert am Urteil nichts.
    @Test func aPlaceholderNameOnManyChannelsStaysAmbiguous() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let sender = (0..<4).map { index in
            """
            <channel id="k\(index)"><display-name>Kein Titel</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="k\(index)"><title>Sendung \(index)</title></programme>
            """
        }.joined()
        let feed = try writeXMLTV("<tv>\(sender)</tv>")
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        let ueberNamen = try await store.nowNext(
            tvgID: "", channelNames: ["Kein Titel"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(ueberNamen.now == nil)
        // Über die Kennung findet jeder Sender sein Programm weiterhin — gekürzt wird nur der
        // Zwischenstand der Namenszuordnung, nicht der Bestand.
        let ueberKennung = try await store.nowNext(tvgID: "k3", sourceID: sourceID, at: zeitpunkt)
        #expect(ueberKennung.now?.title == "Sendung 3")
    }
}
