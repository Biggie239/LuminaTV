import Testing
import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// **Hauptname schlägt Zweitname** (B-707, Nutzerentscheid 2026-08-12).
///
/// XMLTV erlaubt einem Sender mehrere `<display-name>`: Kurzform, Langform, andere Sprache. Früher
/// zählte nur der erste — ein Playlist-Name, der auf eine Kurzform zeigte, lief ins Leere.
///
/// **Alle Namen gleichwertig zu behandeln wäre aber ein Rückschritt gewesen:** Trüge Sender A die
/// Namen „Sport One" und „Sport", und hiesse Sender B schlicht „Sport", würde „Sport" mehrdeutig
/// — B verlöre sein Programm, obwohl niemand einen Fehler gemacht hat. Die Reihenfolge ist deshalb
/// ein Rang: Ein Name, den genau ein Sender als HAUPTnamen trägt, gehört ihm; Zweitnamen greifen
/// nur dort, wo sie eindeutig sind.
@Suite struct EPGChannelNameRankTests {
    private func makeCache() throws -> (ChannelCacheRepository, ModelContainer) {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return (ChannelCacheRepository.make(modelContainer: container), container)
    }

    private func writeXMLTV(_ xml: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("epg-rang-test-\(UUID().uuidString).xml")
        try Data(xml.utf8).write(to: url)
        return url
    }

    /// **Ein Sender findet sein Programm auch über einen Zweitnamen.** XMLTV erlaubt mehrere
    /// `<display-name>`; bis hierher zählte nur der erste, und ein Playlist-Name, der auf eine
    /// Kurzform zeigte, lief ins Leere.
    @Test func aSecondaryNameAlsoFindsTheProgramme() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let feed = try writeXMLTV("""
            <tv><channel id="bbc1"><display-name>BBC One HD</display-name>
            <display-name>BBC One</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="bbc1"><title>Sendung</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        for name in ["BBC One HD", "BBC One"] {
            let ergebnis = try await store.nowNext(
                tvgID: "", channelNames: [name], sourceID: sourceID, at: zeitpunkt
            )
            #expect(ergebnis.now?.title == "Sendung", "Name \(name) haette treffen muessen.")
        }
    }

    /// **Der Kern des Nutzerentscheids: Ein HAUPTname schlägt den Zweitnamen eines anderen.**
    ///
    /// Sender A heißt „Sport One" und zusätzlich „Sport". Sender B heißt schlicht „Sport". Ohne
    /// Rangordnung würde „Sport" mehrdeutig, und B verlöre sein Programm — obwohl niemand einen
    /// Fehler gemacht hat. Mit Rängen behält B seinen Hauptnamen, und A gewinnt zusätzlich über
    /// seine Kurzform.
    @Test func aPrimaryNameBeatsAnotherChannelsSecondaryName() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let feed = try writeXMLTV("""
            <tv><channel id="a"><display-name>Sport One</display-name>
            <display-name>Sport</display-name></channel>
            <channel id="b"><display-name>Sport</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="a"><title>Programm A</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="b"><title>Programm B</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        // „Sport" ist B's Hauptname und bleibt bei B.
        let kurz = try await store.nowNext(
            tvgID: "", channelNames: ["Sport"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(kurz.now?.title == "Programm B")
        // Und A behält seinen eigenen Hauptnamen.
        let lang = try await store.nowNext(
            tvgID: "", channelNames: ["Sport One"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(lang.now?.title == "Programm A")
    }

    /// **Auf demselben Rang bleibt es mehrdeutig.** Tragen zwei Sender denselben HAUPTnamen, sagt
    /// keine Regel, welcher gemeint ist — daran ändern Zweitnamen nichts.
    @Test func twoChannelsSharingAPrimaryNameStayAmbiguous() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let feed = try writeXMLTV("""
            <tv><channel id="a"><display-name>Sport</display-name>
            <display-name>Sport Eins</display-name></channel>
            <channel id="b"><display-name>Sport</display-name>
            <display-name>Sport Zwei</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="a"><title>Programm A</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="b"><title>Programm B</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        let store = ProgrammeStore(modelContainer: container)
        let zeitpunkt = Date(timeIntervalSince1970: 1_782_894_600)
        let mehrdeutig = try await store.nowNext(
            tvgID: "", channelNames: ["Sport"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(mehrdeutig.now == nil)
        // Die eindeutigen Zweitnamen greifen trotzdem — beide sind auf ihrem Rang allein.
        let eindeutig = try await store.nowNext(
            tvgID: "", channelNames: ["Sport Zwei"], sourceID: sourceID, at: zeitpunkt
        )
        #expect(eindeutig.now?.title == "Programm B")
    }

    /// **Die Reihenfolge in der Datei darf nicht entscheiden.**
    ///
    /// Zwei Sender tragen „Sport" als Zweitnamen, ein dritter trägt es als HAUPTnamen — und steht
    /// in der Datei hinter ihnen. Der Hauptname muss trotzdem gewinnen. Stünde er vorn, ginge es
    /// ohnehin; genau diese Abhängigkeit von der Dateireihenfolge ist die Fehlerklasse, die diesen
    /// Punkt schon mehrfach gekostet hat.
    @Test func thePrimaryNameWinsEvenWhenItComesLast() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let feed = try writeXMLTV("""
            <tv><channel id="y1"><display-name>Sport Eins</display-name>
            <display-name>Sport</display-name></channel>
            <channel id="y2"><display-name>Sport Zwei</display-name>
            <display-name>Sport</display-name></channel>
            <channel id="z"><display-name>Sport</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="y1"><title>Programm Y1</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="y2"><title>Programm Y2</title></programme>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="z"><title>Programm Z</title></programme></tv>
            """)
        defer { try? FileManager.default.removeItem(at: feed) }

        _ = try await cache.replaceProgrammes(sourceID: sourceID, streamingFromFeeds: [feed])

        let store = ProgrammeStore(modelContainer: container)
        let ergebnis = try await store.nowNext(
            tvgID: "", channelNames: ["Sport"], sourceID: sourceID,
            at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ergebnis.now?.title == "Programm Z")
    }

    /// **Dieselbe Zusage über mehrere Dateien hinweg.** Der Rang wird dateiübergreifend geführt,
    /// der Besitz dagegen je Datei — dass beides zusammenpasst, ist keine Selbstverständlichkeit.
    @Test func thePrimaryNameWinsAcrossFeedsInEitherOrder() async throws {
        for umgekehrt in [false, true] {
            let (cache, container) = try makeCache()
            let sourceID = UUID()
            try seedSource(sourceID: sourceID, in: container)
            let mitZweitname = try writeXMLTV("""
                <tv><channel id="y"><display-name>Sport Eins</display-name>
                <display-name>Sport</display-name></channel>
                <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
                channel="y"><title>Programm Y</title></programme></tv>
                """)
            let mitHauptname = try writeXMLTV("""
                <tv><channel id="z"><display-name>Sport</display-name></channel>
                <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
                channel="z"><title>Programm Z</title></programme></tv>
                """)
            defer {
                [mitZweitname, mitHauptname].forEach { try? FileManager.default.removeItem(at: $0) }
            }
            let reihenfolge = umgekehrt
                ? [mitHauptname, mitZweitname]
                : [mitZweitname, mitHauptname]

            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFromFeeds: reihenfolge
            )

            let store = ProgrammeStore(modelContainer: container)
            let ergebnis = try await store.nowNext(
                tvgID: "", channelNames: ["Sport"], sourceID: sourceID,
                at: Date(timeIntervalSince1970: 1_782_894_600)
            )
            #expect(ergebnis.now?.title == "Programm Z", "Reihenfolge umgekehrt: \(umgekehrt)")
        }
    }

    /// **Hochstufung über Dateien hinweg.** Datei 1 besitzt eine Kennung und nennt sie nur als
    /// Zweitnamen; Datei 2 nennt denselben Namen als Hauptnamen derselben Kennung, liefert aber
    /// keine Sendungen mehr (die Kennung ist bereits belegt). Der Name muss gültig bleiben — der
    /// Besitz gilt über Ränge hinweg.
    @Test func aLaterPrimaryDefinitionKeepsTheEarlierOwnership() async throws {
        let (cache, container) = try makeCache()
        let sourceID = UUID()
        try seedSource(sourceID: sourceID, in: container)
        let erste = try writeXMLTV("""
            <tv><channel id="k"><display-name>Sport Eins</display-name>
            <display-name>Sport</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="k"><title>Programm K</title></programme></tv>
            """)
        let zweite = try writeXMLTV("""
            <tv><channel id="k"><display-name>Sport</display-name></channel>
            <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
            channel="k"><title>Verworfen</title></programme></tv>
            """)
        defer { [erste, zweite].forEach { try? FileManager.default.removeItem(at: $0) } }

        _ = try await cache.replaceProgrammes(
            sourceID: sourceID, streamingFromFeeds: [erste, zweite]
        )

        let store = ProgrammeStore(modelContainer: container)
        let ergebnis = try await store.nowNext(
            tvgID: "", channelNames: ["Sport"], sourceID: sourceID,
            at: Date(timeIntervalSince1970: 1_782_894_600)
        )
        #expect(ergebnis.now?.title == "Programm K")
    }

    /// **Der Deckel darf den Gewinner nicht verdrängen — auch nicht über eine andere Stufe.**
    ///
    /// Datei 1 nennt `N` den Hauptnamen von `x`, liefert für `x` aber keine Sendung. Datei 2 führt
    /// `N` als Zweitnamen von `a`, `b` und `x` und liefert für alle drei. `x` gewinnt über seinen
    /// Hauptnamen — aber sein BESITZ entsteht auf der Zweitnamen-Stufe, und dort war der Deckel
    /// schon durch `a` und `b` gefüllt. Stand `x` in der Datei vorn, ging es; stand es hinten,
    /// verlor der Sender sein Programm.
    ///
    /// Der Test prüft deshalb **beide Reihenfolgen** — die Unabhängigkeit ist die Zusage, nicht
    /// der Einzelfall.
    @Test func theCapNeverEvictsTheWinningIdentifier() async throws {
        for xZuletzt in [true, false] {
            let (cache, container) = try makeCache()
            let sourceID = UUID()
            try seedSource(sourceID: sourceID, in: container)
            let erste = try writeXMLTV("""
                <tv><channel id="x"><display-name>Sport</display-name></channel>
                <channel id="egal"><display-name>Anderes</display-name></channel>
                <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
                channel="egal"><title>Fremd</title></programme></tv>
                """)
            let kennungen = xZuletzt ? ["a", "b", "x"] : ["x", "a", "b"]
            let sender = kennungen.map { kennung in
                """
                <channel id="\(kennung)"><display-name>Eigen \(kennung)</display-name>
                <display-name>Sport</display-name></channel>
                <programme start="20260701100000 +0200" stop="20260701113000 +0200" \
                channel="\(kennung)"><title>Programm \(kennung)</title></programme>
                """
            }.joined()
            let zweite = try writeXMLTV("<tv>\(sender)</tv>")
            defer { [erste, zweite].forEach { try? FileManager.default.removeItem(at: $0) } }

            _ = try await cache.replaceProgrammes(
                sourceID: sourceID, streamingFromFeeds: [erste, zweite]
            )

            let store = ProgrammeStore(modelContainer: container)
            let ergebnis = try await store.nowNext(
                tvgID: "", channelNames: ["Sport"], sourceID: sourceID,
                at: Date(timeIntervalSince1970: 1_782_894_600)
            )
            #expect(ergebnis.now?.title == "Programm x", "x zuletzt: \(xZuletzt)")
        }
    }
}
