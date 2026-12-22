import Foundation
import Testing
@testable import IPTVModels

/// Die Übersetzung der Katalog-Einteilung in das, was den Player betrifft (B-674).
///
/// **Warum diese kleine Zuordnung einen eigenen Test verdient:** Sie ist die einzige Stelle, an der
/// entschieden wird, ob der Player eine Längenabfrage stellt. Fällt sie für Filme falsch aus,
/// verlieren sie ihren Fortschrittsbalken — genau der Schaden, an dem der erste Versuch zu B-674
/// gescheitert ist (`31bef657`, „`.ts` ist Live" war ein Fehlschluss).
@Suite struct MediaKindTests {

    @Test func liveIsTheOnlyKindWithoutAnEnd() {
        #expect(ChannelKind.live.mediaKind == .live)
    }

    @Test func everythingWithARuntimeIsOnDemand() {
        // Film und Serienfolge sind für den Player dasselbe: Beide haben eine Laufzeit, ein Ende
        // und einen Fortschrittsbalken. Der Player darf sie deshalb gar nicht unterscheiden können.
        #expect(ChannelKind.vod.mediaKind == .onDemand)
        #expect(ChannelKind.series.mediaKind == .onDemand)
    }

    @Test func liveIsTheOnlyContinuousCatalogKind() {
        // **Eine Eigenschaft, keine Kopie der Umsetzung**: Die erste Fassung dieses
        // Tests prüfte `kind == .live ? .live : .onDemand` — also genau den Ausdruck, den sie
        // absichern sollte. Sie versprach im Kommentar, eine vierte Katalog-Art aufzudecken, und
        // konnte das gar nicht: Beide Seiten hätten sie gleich falsch eingeordnet.
        //
        // Hier steht deshalb eine Aussage, die aus der Umsetzung NICHT ableitbar ist: Genau eine
        // Katalog-Art läuft fortlaufend. Ordnete jemand später auch `.vod` als `.live` ein, fiele
        // es hier auf. **Die Vollständigkeit selbst sichert der Compiler** — `mediaKind` ist ein
        // `switch` ohne `default`, eine neue Katalog-Art bricht dort den Bau.
        #expect(ChannelKind.allCases.filter { $0.mediaKind == .live } == [.live])
    }
}
