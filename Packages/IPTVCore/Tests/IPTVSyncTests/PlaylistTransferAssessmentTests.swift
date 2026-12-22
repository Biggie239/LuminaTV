import Testing
import Foundation
@testable import IPTVSync

/// Die entscheidbaren Teile der Playlist-Übertragung (B-744). Sie liegen im Paket, WEIL der
/// Adapter im App-Target kein Test-Ziel hat — was dort läge, wäre nur am Gerät prüfbar.
@Suite("PlaylistTransferAssessment")
struct PlaylistTransferAssessmentTests {
    @Test("Nur 2xx trägt eine Playlist")
    func nurZweihundert() {
        for code in [200, 201, 204, 299] {
            #expect(PlaylistTransferAssessment.verdict(statusCode: code) == nil, "\(code) wurde abgelehnt.")
        }
    }

    /// Eine Fehlerseite mit Rumpf ist keine Playlist. Sie stillschweigend als Katalog einzulesen
    /// wäre schlimmer als ein ehrlicher Fehlschlag — der Nutzer sähe einen leeren oder unsinnigen
    /// Katalog und hätte keinen Anhaltspunkt.
    @Test("Alles außerhalb 2xx ist eine Absage des Anbieters")
    func absageAusserhalb() {
        for code in [199, 300, 301, 401, 403, 404, 429, 500, 503] {
            #expect(
                PlaylistTransferAssessment.verdict(statusCode: code)
                    == PlaylistTransferError(code: .badServerResponse),
                "\(code) wurde nicht als Absage gewertet."
            )
        }
    }

    /// ADR 0002: Aus einem Fehler wird nur der Code gelesen, nie sein Text und nie sein `userInfo`
    /// — dort steht bei M3U die Adresse samt Token.
    @Test("Der sanitierte Code kommt durch, alles andere nicht")
    func sanitierterCode() throws {
        let leakingURL = try #require(
            URL(string: "http://anbieter.example/live/nutzer/geheim123/playlist.m3u")
        )
        let fehler = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: leakingURL])

        #expect(PlaylistTransferAssessment.failureCode(for: fehler) == .timedOut)
    }

    /// Kein `URLError` heißt: keine belastbare Aussage über die Ursache. Bewusst kein Raten —
    /// der Aufrufer bleibt dann bei seinem neutralen Satz.
    @Test("Ein fremder Fehler ergibt keinen Code")
    func fremderFehlerOhneCode() {
        struct Fremd: Error {}
        #expect(PlaylistTransferAssessment.failureCode(for: Fremd()) == nil)
    }

    /// **Die Frist ist tragend, nicht kosmetisch.** Ohne sie versuchte eine Hintergrund-Sitzung bis
    /// zu sieben Tage still weiter, während das Import-Vollbild „läuft" zeigt — und das hat seit
    /// B-710 bewusst keinen Abbrechen-Knopf. Der Test hält fest, dass es überhaupt eine Grenze
    /// gibt und sie in einer Größenordnung liegt, die ein Mensch abwartet.
    @Test("Es gibt eine Obergrenze für die Übertragung, und sie ist menschlich")
    func obergrenzeIstMenschlich() {
        #expect(PlaylistTransferAssessment.resourceTimeout == 30 * 60)
        #expect(PlaylistTransferAssessment.resourceTimeout < 24 * 60 * 60)
    }

    // MARK: - Frische einer abgelegten Playlist

    @Test("Innerhalb der Frist gilt eine Playlist als frisch")
    func innerhalbDerFristFrisch() {
        #expect(PlaylistTransferAssessment.isStagedFileFresh(age: 0))
        #expect(PlaylistTransferAssessment.isStagedFileFresh(age: 60))
        #expect(PlaylistTransferAssessment.isStagedFileFresh(age: PlaylistTransferAssessment.stagedFileMaximumAge))
    }

    @Test("Jenseits der Frist gilt sie als veraltet")
    func jenseitsDerFristVeraltet() {
        #expect(!PlaylistTransferAssessment.isStagedFileFresh(
            age: PlaylistTransferAssessment.stagedFileMaximumAge + 1
        ))
    }

    /// **PR #415:** Ein Alter entsteht als „jetzt minus
    /// Änderungsdatum" und wird negativ, sobald der Zeitstempel in der Zukunft liegt — eine
    /// zurückgestellte Systemuhr genügt. Eine reine Obergrenze hielte das für frisch, und zwar
    /// so lange, bis die Uhr aufgeholt hat: Ausgerechnet der Fall, für den die Frist gedacht ist,
    /// verkehrte sich in unbegrenzte Gültigkeit.
    @Test("Ein Zeitstempel aus der Zukunft gilt nicht als frisch")
    func zukunftIstNichtFrisch() {
        #expect(!PlaylistTransferAssessment.isStagedFileFresh(age: -1))
        #expect(!PlaylistTransferAssessment.isStagedFileFresh(age: -PlaylistTransferAssessment.stagedFileMaximumAge))
        #expect(!PlaylistTransferAssessment.isStagedFileFresh(age: -100_000))
    }

    /// Unbekanntes Alter ist keine Frische-Aussage. Eine Playlist unbekannten Alters einzuspielen
    /// wäre genau die stillschweigende Lüge, gegen die die Frist existiert.
    @Test("Ohne bestimmbares Alter gilt sie als unbrauchbar")
    func ohneAlterUnbrauchbar() {
        #expect(!PlaylistTransferAssessment.isStagedFileFresh(age: nil))
    }
}
